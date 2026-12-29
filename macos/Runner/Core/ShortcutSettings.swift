import Foundation

/// Import only the former launcher's endpoint, model and presentation.
/// The local key file is initialized separately after importing the profile.
struct XingchiConfig {
    private var lines: [String]
    private var fields: [String: Int] = [:]
    let endpoint: String
    let model: String

    init(_ text: String) throws {
        lines = text.components(separatedBy: "\n")
        let issue = Failure("无法安全识别原有星驰配置，已保留原文件。")
        var section = ""
        var values = [String: String]()
        for (index, raw) in lines.enumerated() {
            let line = raw.components(separatedBy: "#")[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("[") { section = line; continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let name = parts[0]
            guard (section.isEmpty && ["model", "model_provider", "model_catalog_json"].contains(name)) ||
                (section == "[model_providers.OpenAI]" &&
                    ["base_url", "model_catalog_url", "env_key", "supports_websockets"].contains(name))
            else { continue }
            guard fields[name] == nil else { throw issue }
            fields[name] = index
            values[name] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        guard values["model_provider"] == "OpenAI", values["env_key"] == "XINGCHI_API_KEY",
            let base = values["base_url"], let current = values["model"] else { throw issue }
        endpoint = try Profile.normalizedEndpoint(base)
        model = current
    }

    func updated(profile: Profile, base: URL, catalogPath: String) throws -> String {
        let profile = try profile.validated()
        let url = try Profile.normalizedEndpoint(base.absoluteString)
        guard profile.needsBridge ? (base.scheme == "http" && base.host == "127.0.0.1" && base.port != nil && base.path == "/v1")
                : url == profile.endpoint else { throw Failure("无法核实星驰启动端点。") }
        var next = lines
        func set(_ name: String, _ value: String) {
            guard let i = fields[name] else { return }
            let comment = lines[i].firstIndex(of: "#").map { " " + lines[i][$0...] } ?? ""
            next[i] = name + " = " + value + comment
        }
        if profile.effectiveModel != model { set("model", "\"\(profile.effectiveModel)\"") }
        if endpoint != url {
            set("base_url", "\"\(url)\"")
            set("supports_websockets", url == Profile.example.endpoint ? "true" : "false")
        }
        if let index = fields["model_catalog_url"] { next[index] = "" }
        let setting = try RuntimeConfig.catalogSetting(catalogPath)
        if let index = fields["model_catalog_json"] { next[index] = setting }
        else { next.insert(setting, at: 0) }
        return next.joined(separator: "\n")
    }

    static func initialProfile(user: URL, settings: URL) throws -> Profile? {
        struct Appearance: Decodable { let name: String; let icon: String?; let removed: Bool? }
        let file = user.appendingPathComponent(".codex-xingchi/config.toml")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let config = try XingchiConfig(String(contentsOf: file, encoding: .utf8))
        let old = settings.appendingPathComponent("shortcuts.json")
        let appearance = try? JSONDecoder().decode([String: Appearance].self, from: Data(contentsOf: old))["xingchi"]
        guard appearance?.removed != true else { return nil }
        return Profile(id: Profile.xingchiID, name: appearance?.name ?? "星驰桌面版", endpoint: config.endpoint,
            model: config.model == Profile.standardModel ? "" : config.model, icon: appearance?.icon)
    }

    // Match the previous launcher's trusted reader. Only the original HTTPS
    // endpoint and original row may request this key, never an edited URL or copy.
    static func originalKey() throws -> String {
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        reader.arguments = ["find-generic-password", "-a", NSUserName(), "-s", "com.xishu.codex.xingchi-api", "-w"]
        let pipe = Pipe()
        reader.standardOutput = pipe
        reader.standardError = FileHandle.nullDevice
        try reader.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        reader.waitUntilExit()
        guard reader.terminationStatus == 0, let value = String(data: bytes, encoding: .utf8) else {
            throw Failure("未能读取星驰原密钥。请在此填写 API Key 并保存。")
        }
        return try Profile.validKey(value)
    }
}
