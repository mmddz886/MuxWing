import Darwin
import Foundation
import SQLite3

/// A local snapshot. Only active rollout files are imported. The source database,
/// account files, global preferences, logs, and plugins are never opened.
enum HistoryImport {
    private static let files = FileManager.default
    private static let provider = "OpenAI"
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    private enum Skip: Error { case invalid }
    private struct Rollout {
        var id: String
        var url: URL
        var relativePath: String
    }

    // Enumerate only standard year/month/day rollout paths. Never follow links,
    // and deduplicate by UUID even when the same thread was moved or archived.
    private static func scan(_ folder: URL, archived: Bool = false) throws -> [Rollout] {
        guard files.fileExists(atPath: folder.path) else { return [] }
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw Failure("会话目录是符号链接，无法安全导入。")
        }
        var result = [Rollout]()
        let pattern = #"^rollout-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}.*-[0-9a-fA-F-]{36}\.jsonl$"#
        func walk(_ dir: URL, _ prefix: String, _ depth: Int) throws {
            let contents = try files.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles])
            for url in contents {
                let name = url.lastPathComponent
                let meta = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
                if meta.isSymbolicLink == true { continue }
                if meta.isDirectory == true && depth < 3 && name.utf8.count == (depth == 0 ? 4 : 2)
                    && name.utf8.allSatisfy({ (48...57).contains($0) })
                {
                    try walk(url, prefix + name + "/", depth + 1)
                } else if meta.isRegularFile == true && (depth == 3 || archived),
                    name.range(of: pattern, options: .regularExpression) != nil
                {
                    let id = String(name.dropLast(6).suffix(36)).lowercased()
                    if UUID(uuidString: id) != nil {
                        result.append(Rollout(id: id, url: url, relativePath: prefix + name))
                    }
                }
            }
        }
        try walk(folder, "", 0)
        return result.sorted { $0.relativePath < $1.relativePath }
    }

    // Stream one JSONL record at a time. User messages and tool payloads are
    // written byte-for-byte. Map provider metadata and mark copied usage.
    private static func stage(_ item: Rollout, to out: URL) throws -> Bool {
        let fd = open(item.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Skip.invalid }
        guard let input = fdopen(fd, "r") else {
            Darwin.close(fd)
            throw Skip.invalid
        }
        defer { fclose(input) }
        var before = stat()
        var after = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1 else {
            throw Skip.invalid
        }
        guard files.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw Failure("无法创建导入副本，请检查磁盘空间。")
        }
        let output = try FileHandle(forWritingTo: out)
        defer { try? output.close() }
        var buffer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(buffer) }
        var metadata = false
        var mapped = false
        var hasMessages = false
        while true {
            let length = getline(&buffer, &capacity, input)
            if length < 0 { break }
            guard let buffer, length > 1, buffer[length - 1] == 10 else { throw Skip.invalid }
            let bytes = Data(bytesNoCopy: buffer, count: length, deallocator: .none)
            try autoreleasepool {
                guard var record = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
                    let kind = record["type"] as? String, var payload = record["payload"] as? [String: Any]
                else { throw Skip.invalid }
                var changed = false
                if kind == "session_meta" {
                    guard (payload["id"] as? String)?.lowercased() == item.id else { throw Skip.invalid }
                    metadata = true
                    if payload["model_provider"] as? String != provider {
                        payload["model_provider"] = provider
                        mapped = true
                        changed = true
                    }
                } else if !metadata {
                    throw Skip.invalid
                } else if kind == "event_msg", payload["type"] as? String == "thread_settings_applied",
                    var settings = payload["thread_settings"] as? [String: Any]
                {
                    for key in ["model_provider_id", "model_provider"]
                    where settings[key] != nil && settings[key] as? String != provider {
                        settings[key] = provider
                        mapped = true
                        changed = true
                    }
                    payload["thread_settings"] = settings
                }
                if kind == "token_usage_record" || (kind == "event_msg" && payload["type"] as? String == "token_count") {
                    record["muxwing_imported"] = true
                    changed = true
                }
                if kind == "response_item" || (kind == "event_msg" && payload["type"] as? String == "user_message") {
                    hasMessages = true
                }
                if changed {
                    record["payload"] = payload
                    var data = try JSONSerialization.data(withJSONObject: record, options: [.withoutEscapingSlashes])
                    data.append(10)
                    try output.write(contentsOf: data)
                } else {
                    try output.write(contentsOf: bytes)
                }
            }
        }
        guard feof(input) != 0, ferror(input) == 0, metadata, hasMessages,
            fstat(fd, &after) == 0, before.st_size == after.st_size,
            before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
            before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
        else { throw Skip.invalid }
        try output.synchronize()
        try output.close()
        try files.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: TimeInterval(before.st_mtimespec.tv_sec))],
            ofItemAtPath: out.path)
        return mapped
    }

    // Codex builds its own index from rollouts on startup. If the destination
    // already has a completed scan, invalidate only its scan watermark inside
    // a transaction. Never edit a thread row or read the source database.
    private static func install(_ items: [(URL, URL)], into destination: URL, seen: Set<String>) throws -> Int {
        let database = destination.appendingPathComponent("state_5.sqlite")
        var db: OpaquePointer?
        var moved: [URL] = []
        var success = false
        let problem = Failure("无法更新 MuxWing 的索引。请先退出由 MuxWing 启动的客户端，再尝试导入。")
        defer {
            if !success {
                for url in moved.reversed() { try? files.removeItem(at: url) }
                if let db { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
            }
            if let db { sqlite3_close(db) }
        }
        var ids = seen
        if files.fileExists(atPath: database.path) {
            for suffix in ["", "-wal", "-shm", "-journal"]
            where (try? files.destinationOfSymbolicLink(atPath: database.path + suffix)) != nil { throw problem }
            let info = try files.attributesOfItem(atPath: database.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                (info[.referenceCount] as? NSNumber)?.intValue == 1,
                sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                sqlite3_exec(db, "PRAGMA trusted_schema=OFF; BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK
            else { throw problem }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT id FROM threads", -1, &stmt, nil) == SQLITE_OK else { throw problem }
            defer { sqlite3_finalize(stmt) }
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW, let s = sqlite3_column_text(stmt, 0) else { throw problem }
                ids.insert(String(cString: s).lowercased())
            }
        }
        for (tmp, url) in items where !ids.contains(tmp.lastPathComponent) {
            let dir = url.deletingLastPathComponent()
            guard dir.resolvingSymlinksInPath().standardizedFileURL.path == dir.standardizedFileURL.path else {
                throw Failure("目标目录含符号链接，已取消。")
            }
            try files.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.moveItem(at: tmp, to: url)
            moved.append(url)
        }
        if let db {
            if !moved.isEmpty && sqlite3_exec(db, "DELETE FROM backfill_state WHERE id=1", nil, nil, nil) != SQLITE_OK {
                throw problem
            }
            guard sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw problem }
        }
        success = true
        return moved.count
    }

    static func run(source: URL, destination: URL) throws -> String {
        let src = source.standardizedFileURL.resolvingSymlinksInPath()
        let dst = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !(dst.path + "/").hasPrefix(src.path + "/"), !(src.path + "/").hasPrefix(dst.path + "/") else {
            throw Failure("导入来源与目标不能重叠。")
        }
        try HistoryClear.checkVersions(src)
        try HistoryClear.checkVersions(dst)
        let incoming = try scan(src.appendingPathComponent("sessions"))
        guard !incoming.isEmpty else { throw Failure("此来源没有可导入的本地会话。仅支持未归档的 Codex 本地聊天。") }
        let sessions = dst.appendingPathComponent("sessions")
        var existing = Set(try scan(sessions).map(\.id))
        existing.formUnion(try scan(dst.appendingPathComponent("archived_sessions"), archived: true).map(\.id))
        let workspace = dst.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(
            at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: workspace) }
        var staged: [(URL, URL)] = []
        var stagedIDs = Set<String>()
        var invalid = 0
        var mapped = 0
        for item in incoming where !existing.contains(item.id) && !stagedIDs.contains(item.id) {
            let tmp = workspace.appendingPathComponent(item.id)
            do {
                if try stage(item, to: tmp) { mapped += 1 }
                staged.append((tmp, sessions.appendingPathComponent(item.relativePath)))
                stagedIDs.insert(item.id)
            } catch Skip.invalid {
                invalid += 1
                try? files.removeItem(at: tmp)
            }
        }
        let count = staged.isEmpty ? 0 : try install(staged, into: dst, seen: existing)
        var summary = "新增 \(count) 条会话，跳过 \(incoming.count - invalid - count) 条已有会话。"
        if invalid > 0 { summary += "另有 \(invalid) 条正在写入、为空或格式不支持，已跳过。" }
        if count > 0 {
            if mapped > 0 { summary += "仅在副本中适配服务商标识。" }
            summary += "下次启动 API 配置后，Codex 会重建索引。保留原工作目录，项目分组和置顶可能需要重新设置。"
        }
        return summary
    }
}
