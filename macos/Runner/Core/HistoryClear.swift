import Foundation
import Darwin
import SQLite3

/// A fixed local client location, never a directory typed into the UI.
struct ChatLocation: Identifiable {
    let id: String
    let name: String
    let home: URL
    let electron: URL
    var occupied: Bool {
        let lock = electron.appendingPathComponent("SingletonLock")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path) else {
            var info = stat()
            return lstat(lock.path, &info) == 0 || errno != ENOENT
        }
        guard let last = target.split(separator: "-").last, let pid = Int32(last), pid > 1 else { return true }
        return Darwin.kill(pid, 0) == 0 || errno != ESRCH
    }
}

enum HistoryClear {
    private static let fm = FileManager.default
    private static let changed = Failure("聊天记录发生变化，请重新检查后再删除。")
    private static let blocked = Failure("客户端或会话仍在使用中，请完全退出相关客户端和命令行会话后重试。")
    private static let unsafe = Failure("目录包含链接、异常文件或不支持的数据库版本，已停止操作。")
    private static let dbError = Failure("无法安全更新聊天索引。请检查数据库是否被占用、磁盘空间及客户端版本。")

    // No account, project, preferences, log or memory tables. Never follow
    // rollout_path from a database. Only move files physically under this home.
    private static let databases: [(String, [String])] = [
        ("state_5", ["thread_dynamic_tools", "thread_attachments", "guardian_review_feedback",
            "thread_spawn_edges", "thread_read_receipts", "session_model_ids",
            "rollout_migration_skipped_rollouts", "threads"]),
        ("thread_history_1", ["thread_realtime_items", "thread_items", "thread_turns", "thread_history_projection_state"]),
        ("turn_metadata_1", ["facts", "turns"]),
        ("goals_1", ["thread_goal_continuation_deferrals", "thread_goals"]),
        ("queue_1", ["queued_thread_revisions"])
    ]

    struct Plan {
        let target: ChatLocation
        fileprivate var files: [String: Stamp] = [:]
        fileprivate var ids = Set<String>()
        fileprivate var stores = [String]()
        fileprivate var rows: [String: Int] = [:]
        var count: Int { ids.count }
        var empty: Bool { files.isEmpty && rows.values.allSatisfy { $0 == 0 } }
    }
    fileprivate struct Stamp: Equatable {
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanos: Int
    }
    @discardableResult private static func check(_ url: URL, directory: Bool = false) throws -> Stamp? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw unsafe
        }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
            directory || info.st_nlink == 1,
            url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
        else { throw unsafe }
        return Stamp(inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                     nanos: info.st_mtimespec.tv_nsec)
    }

    static func checkVersions(_ home: URL) throws {
        guard try check(home, directory: true) != nil else { return }
        for file in try fm.contentsOfDirectory(atPath: home.path) {
            if file.range(of: #"^(state|thread_history|turn_metadata|goals|queue)_[0-9]+\.sqlite$"#,
                          options: .regularExpression) != nil,
                !databases.contains(where: { $0.0 + ".sqlite" == file }) { throw unsafe }
        }
    }
    private static func inventory(_ target: ChatLocation) throws -> Plan {
        guard !target.occupied else { throw blocked }
        let home = target.home
        var plan = Plan(target: target)
        guard try check(home, directory: true) != nil else { return plan }
        try checkVersions(home)
        for (name, _) in databases {
            let base = home.appendingPathComponent(name + ".sqlite")
            if try check(base) != nil { plan.stores.append(name) }
            for ext in ["-wal", "-shm", "-journal"] {
                if try check(URL(fileURLWithPath: base.path + ext)) != nil, !plan.stores.contains(name) { throw unsafe }
            }
        }
        for name in ["session_index.jsonl", "history.jsonl"] {
            if let stamp = try check(home.appendingPathComponent(name)), stamp.size > 0 { plan.files[name] = stamp }
        }
        func walk(_ relative: String, depth: Int) throws {
            let dir = home.appendingPathComponent(relative)
            guard try check(dir, directory: true) != nil else { return }
            for name in try fm.contentsOfDirectory(atPath: dir.path) {
                if depth < 3, name.count == (depth == 0 ? 4 : 2), name.utf8.allSatisfy({ (48...57).contains($0) }) {
                    try walk(relative + "/" + name, depth: depth + 1)
                    continue
                }
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") else { continue }
                let stem = name.dropLast(name.hasSuffix(".zst") ? 10 : 6)
                guard let id = UUID(uuidString: String(stem.suffix(36))) else { throw unsafe }
                let path = relative + "/" + name
                guard let stamp = try check(home.appendingPathComponent(path)) else { throw changed }
                plan.files[path] = stamp
                plan.ids.insert(id.uuidString.lowercased())
            }
        }
        try walk("sessions", depth: 0)
        try walk("archived_sessions", depth: 0)
        return plan
    }

    private final class Connection {
        private var db: OpaquePointer?
        init() throws {
            guard sqlite3_open(":memory:", &db) == SQLITE_OK else { throw dbError }
            try execute("PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON")
            // Refuse writes outside the approved tables, including cascades and triggers.
            sqlite3_set_authorizer(db, { _, action, table, _, database, _ in
                guard action == SQLITE_DELETE || action == SQLITE_UPDATE || action == SQLITE_INSERT,
                    let database, let table else { return SQLITE_OK }
                let alias = String(cString: database)
                if alias == "recovery" { return SQLITE_OK }
                guard action == SQLITE_DELETE, HistoryClear.databases.contains(where: {
                    $0.0 == alias && $0.1.contains(String(cString: table))
                }) else { return SQLITE_DENY }
                return SQLITE_OK
            }, nil)
        }
        deinit { sqlite3_close(db) }
        func attach(_ url: URL, alias: String) throws {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "ATTACH DATABASE ? AS " + alias, -1, &stmt, nil) == SQLITE_OK,
                sqlite3_bind_text(stmt, 1, url.path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                sqlite3_step(stmt) == SQLITE_DONE else { throw dbError }
        }
        func execute(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw dbError }
        }
        func read(_ sql: String) throws -> [String] {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw dbError }
            var data = [String]()
            while true {
                let result = sqlite3_step(stmt)
                if result == SQLITE_DONE { return data }
                guard result == SQLITE_ROW, let value = sqlite3_column_text(stmt, 0) else { throw dbError }
                data.append(String(cString: value))
            }
        }
        func inspect(_ plan: inout Plan, backup: URL? = nil) throws {
            for name in plan.stores {
                let file = plan.target.home.appendingPathComponent(name + ".sqlite")
                guard try check(file) != nil else { throw changed }
                try attach(file, alias: name)
            }
            if let backup { try attach(backup, alias: "recovery") }
            try execute(backup == nil ? "PRAGMA query_only=ON; BEGIN" : "BEGIN IMMEDIATE")
            for (name, tables) in databases where plan.stores.contains(name) {
                let present = Set(try read("SELECT name FROM \(name).sqlite_schema WHERE type='table'"))
                if name == "state_5" {
                    guard present.contains("threads") else { throw unsafe }
                    plan.ids.formUnion(try read("SELECT lower(id) FROM state_5.threads"))
                }
                if name == "queue_1", present.contains("queued_items"),
                    try !read("SELECT 1 FROM queue_1.queued_items LIMIT 1").isEmpty {
                    throw Failure("仍有排队中的消息。请先发送或移除这些消息。")
                }
                for table in tables where present.contains(table) {
                    let sql = "SELECT count(*) FROM \(name).\(table)"
                    guard let first = try read(sql).first, let count = Int(first) else { throw dbError }
                    plan.rows[name + "." + table] = count
                }
            }
        }
    }

    static func preview(_ target: ChatLocation) throws -> Plan {
        var plan = try inventory(target)
        let connection = try Connection()
        try connection.inspect(&plan)
        try connection.execute("ROLLBACK")
        return plan
    }

    // One transaction per client. An interrupted operation leaves its private
    // recovery folder in the client's home, outside the active session trees.
    static func clear(_ approved: Plan, recycle: (URL) throws -> Void) throws -> URL? {
        if approved.empty {
            guard try preview(approved.target).empty else { throw changed }
            return nil
        }
        let target = approved.target
        let home = target.home
        var fresh = try inventory(target)
        guard fresh.files == approved.files, fresh.stores == approved.stores else { throw changed }
        let locks = home.appendingPathComponent("thread-writer-locks")
        var held = [Int32]()
        defer { for fd in held { Darwin.close(fd) } }
        if try check(locks, directory: true) != nil {
            for name in try fm.contentsOfDirectory(atPath: locks.path) where name.hasSuffix(".lock") {
                let url = locks.appendingPathComponent(name)
                guard try check(url) != nil else { throw changed }
                let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { throw blocked }
                held.append(fd)
                guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw blocked }
            }
        }
        let folder = home.appendingPathComponent("ChatGPT 聊天记录-" + UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var moved = [String]()
        do {
            let db = try Connection()
            try db.inspect(&fresh, backup: folder.appendingPathComponent("聊天索引.sqlite"))
            guard fresh.ids == approved.ids, fresh.rows == approved.rows else { throw changed }
            for (name, tables) in databases {
                for table in tables where (fresh.rows[name + "." + table] ?? 0) > 0 {
                    try db.execute("CREATE TABLE recovery.\(name)_\(table) AS SELECT * FROM \(name).\(table)")
                }
            }
            for (name, tables) in databases {
                for table in tables where (fresh.rows[name + "." + table] ?? 0) > 0 {
                    try db.execute("DELETE FROM \(name).\(table)")
                }
            }
            // A trigger that leaves any selected records behind invalidates the whole operation.
            for (table, count) in fresh.rows where count > 0 {
                guard try db.read("SELECT 1 FROM " + table + " LIMIT 1").isEmpty else { throw dbError }
            }
            guard !target.occupied else { throw blocked }
            for (path, stamp) in fresh.files {
                let source = home.appendingPathComponent(path)
                let dest = folder.appendingPathComponent(path)
                guard try check(source) == stamp else { throw changed }
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                try fm.moveItem(at: source, to: dest)
                moved.append(path)
            }
            guard try inventory(target).files.isEmpty else { throw changed }
            try db.execute("COMMIT")
        } catch {
            var incomplete = false
            for path in moved.reversed() {
                do { try fm.moveItem(at: folder.appendingPathComponent(path), to: home.appendingPathComponent(path)) }
                catch { incomplete = true }
            }
            if incomplete { throw Failure("部分文件无法移回，请保留恢复目录：\(folder.path)") }
            try? fm.removeItem(at: folder)
            throw error
        }
        do { try recycle(folder); return nil }
        catch { return folder }
    }
}
