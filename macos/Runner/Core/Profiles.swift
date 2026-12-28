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
    let overlay: Bool
    let resume: Bool
}

struct Profile: Identifiable, Codable, Equatable {
    var id = UUID()
    var name = ""
    var endpoint = ""
    var model = ""
    var responses = true
    var keyID: UUID?
    var revision = UUID()
    var icon: String? = nil
    var compact: CompactOptions? = nil
    static let standardModel = "gpt-6.3-astra"
    static let example = Profile(name: "星驰 API", endpoint: "https://api.xingchiapi.com/v1")
    static let xingchiID = UUID(uuidString: "020DA528-B522-467B-9087-271B408A0068")!
    var isXingchi: Bool { id == Self.xingchiID }
    var usesOriginalKey: Bool { isXingchi && keyID == nil && endpoint == Self.example.endpoint }
    var hasCredential: Bool { keyID != nil || usesOriginalKey }
    var needsBridge: Bool { !responses || !model.isEmpty }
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

struct Layout {
    let root: URL
    var xingchiUser: URL? = nil
    static var user: Layout {
        Layout(
            root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/ChatGPT Switcher", isDirectory: true))
    }
    var home: URL { xingchiUser?.appendingPathComponent(".codex-xingchi", isDirectory: true) ?? root.appendingPathComponent("CodexHome", isDirectory: true) }
    var electron: URL { xingchiUser?.appendingPathComponent("Library/Application Support/Codex-Xingchi", isDirectory: true) ?? root.appendingPathComponent("DesktopData", isDirectory: true) }
    var registry: URL { root.appendingPathComponent("profiles.json") }
    var instance: URL { root.appendingPathComponent("instance.json") }
    var last: URL { root.appendingPathComponent("last.json") }
    var config: URL { home.appendingPathComponent("config.toml") }
    func prepare() throws {
        for dir in [root, home, electron] {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
                throw Failure("切换器的数据目录不能是符号链接。")
            }
        }
    }
    static func save<T: Encodable>(_ value: T, to file: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try write(e.encode(value), to: file)
    }
    static func write(_ data: Data, to file: URL) throws {
        try data.write(to: file, options: .atomic)
        _ = chmod(file.path, 0o600)
    }
}

protocol SecretVault {
    func read(_ profile: Profile) throws -> String
    func add(_ key: String, for profile: Profile) throws
    func remove(_ profile: Profile) throws
}

// Read-only compatibility for the first local import.
struct LegacyKeychain {
    let service = "local.bike.chatgpt-switcher.apikey.v1"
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
        if p.usesOriginalKey { return try XingchiConfig.originalKey() }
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
    private(set) var locked = false
    var cleanupError: String?
    init(layout: Layout, vault: SecretVault? = nil) {
        self.layout = layout
        self.vault = vault ?? LocalKeys(layout: layout)
    }
    func load(seedExample: Bool = true) throws {
        try layout.prepare()
        if !FileManager.default.fileExists(atPath: layout.registry.path) {
            list = seedExample ? [.example] : []
            return
        }
        do {
            let items = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: layout.registry))
            guard Set(items.map(\.id)).count == items.count else { throw Failure("重复配置") }
            list = try items.map { try $0.validated() }
            locked = false
        } catch {
            locked = true
            throw Failure("配置列表无法读取。已保留原文件并暂停写入，请检查 profiles.json。")
        }
    }
    func importXingchi(user: URL) throws {
        let marker = layout.root.appendingPathComponent("xingchi-imported.json")
        guard !locked, !FileManager.default.fileExists(atPath: marker.path) else { return }
        if !list.contains(where: { $0.isXingchi }) {
            guard var profile = try XingchiConfig.initialProfile(user: user, settings: layout.root) else { return }
            let name = profile.name
            var n = 2
            while list.contains(where: { $0.name.caseInsensitiveCompare(profile.name) == .orderedSame }) {
                profile.name = name + " " + String(n)
                n += 1
            }
            let next = [try profile.validated()] + list
            try Layout.save(next, to: layout.registry)
            list = next
        }
        try Layout.save(true, to: marker)
    }
    func resolve(_ p: Profile, entered: String) throws -> String {
        if !entered.isEmpty { return try Profile.validKey(entered) }
        guard let old = list.first(where: { $0.id == p.id }), old.hasCredential else { throw Failure("请填写 API Key。") }
        guard p.endpoint == old.endpoint else { throw Failure("端点已变化，请为新地址重新输入 API Key。") }
        return try vault.read(old)
    }
    func save(_ draft: Profile, entered: String) throws -> Profile {
        guard !locked else { throw Failure("配置文件只读。") }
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
            || old?.model != p.model || old?.compact != p.compact
        {
            p.revision = UUID()
        }
        var next = list
        if let i = next.firstIndex(where: { $0.id == p.id }) { next[i] = p } else { next.append(p) }
        do { try Layout.save(next, to: layout.registry) } catch {
            if !entered.isEmpty { try? vault.remove(p) }
            throw error
        }
        list = next
        if let old, old.keyID != p.keyID { cleanup(old) }
        return p
    }
    func delete(_ p: Profile) throws {
        guard !locked else { throw Failure("配置文件只读。") }
        let next = list.filter { $0.id != p.id }
        try Layout.save(next, to: layout.registry)
        list = next
        cleanup(p)
    }
    private func cleanup(_ p: Profile) {
        do { try vault.remove(p) } catch { cleanupError = "配置列表已更新。旧密钥未能从本地密钥文件删除，请检查 api-keys.json。" }
    }
}
