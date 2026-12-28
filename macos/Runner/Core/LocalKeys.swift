import Darwin
import Foundation

/// Plaintext keys belong to the user's local data, never the app bundle or project sources.
struct LocalKeys: SecretVault {
    let file: URL

    init(layout: Layout) {
        file = layout.root.appendingPathComponent("api-keys.json")
    }

    private func reference(_ p: Profile) throws -> String {
        // The original Xingchi profile predates keyID. Its identity is valid
        // only for the original profile UUID and exact original endpoint.
        if p.usesOriginalKey { return p.id.uuidString + ".original" }
        guard let ref = p.credentialReference else { throw Failure("请先填写并保存 API Key。") }
        return ref
    }

    private func load() throws -> [String: String]? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure("无法读取 api-keys.json，请检查文件和权限。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & 0o077 == 0 || fchmod(fd, 0o600) == 0
        else { throw Failure("本地密钥文件权限异常，已停止读取。") }
        guard let data = try handle.readToEnd(),
              let entries = try? JSONDecoder().decode([String: String].self, from: data)
        else { throw Failure("api-keys.json 格式无效，已保留原文件。") }
        return entries
    }

    private func save(_ entries: [String: String]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(entries)
        let temp = file.deletingLastPathComponent().appendingPathComponent(".keys-" + UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        let failure = Failure("无法保存本地密钥，请检查磁盘空间和目录权限。")
        guard fd >= 0 else { throw failure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); unlink(temp.path) }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        guard rename(temp.path, file.path) == 0 else { throw failure }
    }

    /// First launch only. An existing file, including an empty dictionary, is
    /// authoritative. A missing or removed key never triggers a Keychain lookup.
    func migrate(_ profiles: [Profile], readLegacy: (Profile) throws -> String) throws -> [String] {
        let saved = try load()
        var entries = saved ?? [:]
        var missing: [String] = []
        for p in profiles where p.hasCredential {
            let ref = try reference(p)
            if saved == nil {
                do { entries[ref] = try Profile.validKey(readLegacy(p)) }
                catch { missing.append(p.name) }
            } else if entries[ref] == nil {
                missing.append(p.name)
            }
        }
        if saved == nil {
            try save(entries)
            guard try load() == entries else { throw Failure("密钥迁移校验失败，原钥匙串条目已保留。") }
        }
        return missing
    }

    func read(_ p: Profile) throws -> String {
        let ref = try reference(p)
        guard let key = try load()?[ref] else { throw Failure("找不到此配置的本地密钥，请在编辑配置中重新填写。") }
        return try Profile.validKey(key)
    }

    func add(_ key: String, for p: Profile) throws {
        var entries = try load() ?? [:]
        entries[try reference(p)] = try Profile.validKey(key)
        try save(entries)
    }

    func remove(_ p: Profile) throws {
        guard p.hasCredential, var entries = try load() else { return }
        if entries.removeValue(forKey: try reference(p)) != nil { try save(entries) }
    }
}
