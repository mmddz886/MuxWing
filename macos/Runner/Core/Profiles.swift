import Darwin
import CryptoKit
import Foundation
import Security

struct Failure: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

struct CompactOptions: Codable, Equatable {
    let threshold: Int
    let resume: Bool
    var midTask: Bool? = nil
    var midTaskEnabled: Bool { midTask ?? resume }
    var overlay: Bool? = nil
    var mode: String? = "adaptive"
    var percent: Int? = nil
}

struct Profile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var endpoint = ""
    var model = ""
    var responses = true
    var fastMode = false
    var keyID: UUID?
    var revision = UUID()
    var icon: String? = nil
    var compact: CompactOptions? = nil
    static let standardModel = "gpt-6.3-astra"
    var hasCredential: Bool { keyID != nil }
    var needsBridge: Bool { !responses }
    var effectiveModel: String { model.isEmpty ? Self.standardModel : model }
    var host: String { URL(string: endpoint)?.host(percentEncoded: false) ?? endpoint }
    var apiName: String { responses ? "Responses" : "Chat Completions" }
    var target: String { endpoint + (responses ? "/responses" : "/chat/completions") }
    var credentialReference: String? {
        guard let keyID else { return nil }
        let fingerprint = SHA256.hash(data: Data(endpoint.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(id.uuidString).\(keyID.uuidString).\(fingerprint)"
    }
    static func normalizedEndpoint(_ raw: String) throws -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count < 2048,
            value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
            !value.contains("\\"), var c = URLComponents(string: value), let host = c.host?.lowercased(), !host.isEmpty,
            c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
            c.port.map({ (1...65535).contains($0) }) ?? true
        else {
            throw Failure("请填完整的 API 基础地址，不能包含账号、密码、查询参数或片段。")
        }
        let scheme = c.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host))
        else {
            throw Failure("远程 API 端点必须使用 HTTPS。HTTP 仅限本机回环地址。")
        }
        c.scheme = scheme
        c.host = host
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/chat/completions", "/responses", "/models"] where path.lowercased().hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        guard !c.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
            c.path.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Failure("请检查 API 地址中的路径。") }
        c.percentEncodedPath = path
        guard let u = c.url, let name = u.host(), !name.isEmpty else { throw Failure("无法识别 API 地址。") }
        return u.absoluteString
    }
    func validated() throws -> Profile {
        var p = self
        p.name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.name.isEmpty, p.name.count <= 60, p.name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Failure("请输入 1 至 60 个字符的配置名称。")
        }
        p.endpoint = try Self.normalizedEndpoint(p.endpoint)
        p.icon = try ProfileIcon.normalized(p.icon)
        if let compact, !(2...95).contains(compact.threshold) { throw Failure("压缩阈值应为 2 到 95。") }
        p.model = p.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.model.utf8.count < 192,
            p.model.unicodeScalars.allSatisfy({
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./:+-@")
                    .contains($0)
            })
        else { throw Failure("请检查模型 ID，不能包含空格或特殊符号。") }
        return p
    }
    static func maskKey(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return "" }
        let edge = min(4, key.count / 3)
        return String(key.prefix(edge)) + "********" + String(key.suffix(edge))
    }
    static func validKey(_ key: String) throws -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.utf8.count <= 8192, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure("请输入有效的 API Key，密钥中不能含空格或换行。")
        }
        return key
    }
}

extension Profile {
    enum CodingKeys: String, CodingKey {
        case id, name, endpoint, model, responses, fastMode, keyID, revision, icon, compact
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        endpoint = try values.decode(String.self, forKey: .endpoint)
        model = try values.decode(String.self, forKey: .model)
        responses = try values.decode(Bool.self, forKey: .responses)
        fastMode = try values.decodeIfPresent(Bool.self, forKey: .fastMode) ?? false
        keyID = try values.decodeIfPresent(UUID.self, forKey: .keyID)
        revision = try values.decode(UUID.self, forKey: .revision)
        icon = try values.decodeIfPresent(String.self, forKey: .icon)
        compact = try values.decodeIfPresent(CompactOptions.self, forKey: .compact)
    }
}

// Identifiers used only to recognize existing installs and their data.
enum LegacyInstall {
    static let directory = "ChatGPT Switcher"
    static let bundleID = "com.bike.chatgptSwitcher"
    static let originalBundleID = "local.bike.chatgpt-switcher"
}

struct Layout {
    let root: URL
    static var user: Layout {
        user(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support", isDirectory: true))
    }
    // Keep upgraded installations in place so absolute paths in session indexes stay valid.
    static func user(in support: URL) -> Layout {
        let current = support.appendingPathComponent("MuxWing", isDirectory: true)
        let legacy = support.appendingPathComponent(LegacyInstall.directory, isDirectory: true)
        let fm = FileManager.default
        let roots = [current, legacy]
        func hasFile(_ dir: URL, _ name: String) -> Bool {
            let file = dir.appendingPathComponent(name)
            return (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        // An explicitly emptied registry is authoritative too.
        for dir in roots where hasFile(dir, "profiles.json") { return Layout(root: dir) }
        // Look through the empty shells created by window.prepare(), but
        // never walk through chat history or the entire desktop data tree.
        func populated(_ folder: URL, depth: Int) -> Bool {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey]
            guard (try? folder.resourceValues(forKeys: keys))?.isDirectory == true,
                  let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
            else { return false }
            return files.contains { file in
                guard file.lastPathComponent != ".DS_Store",
                      let info = try? file.resourceValues(forKeys: keys) else { return false }
                if info.isRegularFile == true { return true }
                return info.isDirectory == true && (depth == 0 || populated(file, depth: depth - 1))
            }
        }
        for dir in roots {
            if hasFile(dir, "original-window.json")
                || populated(dir.appendingPathComponent("Windows"), depth: 2)
                || populated(dir.appendingPathComponent("MuxWingShared"), depth: 1)
                || populated(dir.appendingPathComponent("CodexHome"), depth: 0)
                || populated(dir.appendingPathComponent("DesktopData"), depth: 0)
            { return Layout(root: dir) }
        }
        for dir in roots where hasFile(dir, "compression.json") || hasFile(dir, "profile-order.json") {
            return Layout(root: dir)
        }
        return Layout(root: current)
    }
    var home: URL { root.appendingPathComponent("CodexHome", isDirectory: true) }
    var electron: URL { root.appendingPathComponent("DesktopData", isDirectory: true) }
    var registry: URL { root.appendingPathComponent("profiles.json") }
    var instance: URL { root.appendingPathComponent("instance.json") }
    var last: URL { root.appendingPathComponent("last.json") }
    var config: URL { home.appendingPathComponent("config.toml") }
    func prepare() throws {
        for dir in [root, home, electron] {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
                throw Failure("MuxWing 的数据目录不能是符号链接。")
            }
        }
    }
    static func save<T: Encodable>(_ value: T, to file: URL) throws {
        try write(encoded(value), to: file)
    }
    static func encoded<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value)
    }
    static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        _ = chmod(file.path, 0o600)
    }
}

protocol SecretVault {
    func read(_ profile: Profile) throws -> String
    func add(_ key: String, for profile: Profile) throws
    func remove(_ profile: Profile, includingLegacy: Bool) throws
}

// Read-only compatibility for the first local import.
struct LegacyKeychain {
    let service = LegacyInstall.originalBundleID + ".apikey.v1"
    private func query(_ p: Profile) throws -> [String: Any] {
        guard let ref = p.credentialReference else { throw Failure("请先填写并保存 API Key。") }
        return [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: ref,
        ]
    }
    private func check(_ status: OSStatus) throws {
        if status == errSecItemNotFound { throw Failure("钥匙串中找不到此配置的密钥，请在编辑面板重新填写。") }
        if status == errSecUserCanceled { throw Failure("已取消访问钥匙串。") }
        if status != errSecSuccess { throw Failure("无法访问 macOS 钥匙串（\(status)）。请解锁并允许本应用访问。") }
    }
    func read(_ p: Profile) throws -> String {
        var q = try query(p)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        try check(SecItemCopyMatching(q as CFDictionary, &result))
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw Failure("请重新输入 API Key。")
        }
        return try Profile.validKey(key)
    }
}

final class ProfileStore {
    let layout: Layout
    let vault: SecretVault
    private(set) var list: [Profile] = []
    private(set) var locked = true
    private var snapshot: Data?
    var cleanupError: String?
    init(layout: Layout, vault: SecretVault? = nil) {
        self.layout = layout
        self.vault = vault ?? LocalKeys(layout: layout)
    }
    // Atomic replacement changes the registry inode. Lock the stable parent
    // directory and also detect changes from older clients that don't lock it.
    private func lockDirectory() throws -> Int32 {
        let fd = open(layout.root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("无法打开配置目录。") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Failure("另一个窗口正在更新配置，请稍后重试。")
        }
        return fd
    }
    private func registryData() throws -> Data? {
        do { return try Data(contentsOf: layout.registry) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }
    func requireCurrent() throws {
        guard !locked else { throw Failure("配置文件只读。") }
        guard try registryData() == snapshot else {
            throw Failure("其他应用已修改配置。为保留这些更改，请退出旧版并重新打开 MuxWing。")
        }
    }
    private func commit(_ items: [Profile]) throws {
        let data = try Layout.encoded(items)
        try requireCurrent()
        try Layout.write(data, to: layout.registry)
        snapshot = data
        list = items
    }
    @discardableResult
    func load(readLegacy: ((Profile) throws -> String)? = nil) throws -> [String] {
        locked = true
        try layout.prepare()
        let fd = try lockDirectory()
        defer { close(fd) }
        do {
            let data = try registryData()
            let items = try data.map { try JSONDecoder().decode([Profile].self, from: $0) } ?? []
            guard Set(items.map(\.id)).count == items.count else { throw Failure("重复配置") }
            list = try items.map { try $0.validated() }
            snapshot = data
        } catch {
            throw Failure("配置列表无法读取。已保留原文件并暂停写入，请检查 profiles.json。")
        }
        var missing = [String]()
        if let readLegacy {
            missing = try LocalKeys(layout: layout).migrate(list, readLegacy: readLegacy)
        }
        locked = false
        return missing
    }
    func resolve(_ p: Profile, entered: String) throws -> String {
        if !entered.isEmpty { return try Profile.validKey(entered) }
        guard let old = list.first(where: { $0.id == p.id }), old.hasCredential else { throw Failure("请填写 API Key。") }
        guard p.endpoint == old.endpoint else { throw Failure("端点已变化，请为新地址重新输入 API Key。") }
        return try vault.read(old)
    }
    func save(_ draft: Profile, entered: String) throws -> Profile {
        let fd = try lockDirectory()
        defer { close(fd) }
        try requireCurrent()
        var p = try draft.validated()
        guard !list.contains(where: { $0.id != p.id && $0.name.caseInsensitiveCompare(p.name) == .orderedSame }) else {
            throw Failure("这个名称已被使用，请换一个名称。")
        }
        let old = list.first { $0.id == p.id }
        if entered.isEmpty {
            guard let old, old.hasCredential else { throw Failure("请填写 API Key。") }
            guard old.endpoint == p.endpoint else { throw Failure("端点已变化，必须重新输入密钥。") }
            p.keyID = old.keyID
        } else {
            p.keyID = UUID()
            try vault.add(Profile.validKey(entered), for: p)
        }
        if old?.endpoint != p.endpoint || old?.keyID != p.keyID || old?.responses != p.responses
            || old?.model != p.model || old?.compact != p.compact || old?.fastMode != p.fastMode
        {
            p.revision = UUID()
        }
        var next = list
        if let i = next.firstIndex(where: { $0.id == p.id }) { next[i] = p } else { next.append(p) }
        do { try commit(next) } catch {
            if !entered.isEmpty { try? vault.remove(p, includingLegacy: false) }
            throw error
        }
        if let old, old.keyID != p.keyID { cleanup(old) }
        return p
    }
    struct RestoreRow: Decodable {
        let profile: Profile
        let key: String?
    }

    func restore(_ rows: [RestoreRow], settings: [String: String] = [:]) throws {
        let fd = try lockDirectory()
        defer { close(fd) }
        try requireCurrent()
        guard (1...500).contains(rows.count) else { throw Failure("备份配置数无效。") }
        var next = list
        var staged = [Profile]()
        do {
            for row in rows {
                var p = row.profile
                p.compact = nil
                p.icon = try ProfileIcon.normalized(p.icon, allowPath: false)
                p = try p.validated()
                guard !next.contains(where: { $0.id == p.id || $0.name.caseInsensitiveCompare(p.name) == .orderedSame }),
                    !FileManager.default.fileExists(atPath: layout.window(p.id).root.path)
                else { throw Failure("配置已存在，请重新选择。") }
                p.revision = UUID()
                p.keyID = nil
                if let key = row.key {
                    guard p.endpoint == row.profile.endpoint else {
                        throw Failure("端点已变化，无法导入密钥。请在原设备核对地址后重新导出。")
                    }
                    p.keyID = UUID()
                    try vault.add(Profile.validKey(key), for: p)
                    staged.append(p)
                }
                next.append(p)
            }
            for (name, content) in settings {
                guard name == "profile-groups.json",
                      try Data(contentsOf: layout.root.appendingPathComponent(name)) == Data(content.utf8)
                else { throw Failure("导入设置已变化，已停止导入。") }
            }
            try commit(next)
        } catch {
            for p in staged { try? vault.remove(p, includingLegacy: false) }
            throw error
        }
    }

    func delete(_ p: Profile) throws {
        let fd = try lockDirectory()
        defer { close(fd) }
        try requireCurrent()
        guard list.contains(p) else { throw Failure("配置已变化。") }
        try commit(list.filter { $0.id != p.id })
        cleanup(p)
    }
    private func cleanup(_ p: Profile) {
        do { try vault.remove(p, includingLegacy: true) } catch { cleanupError = "配置列表已更新。旧密钥未能从本地密钥文件删除，请检查 api-keys.json。" }
    }
}
