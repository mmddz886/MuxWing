import AppKit
import Darwin
import Foundation
import SQLite3

struct RuntimeConfig {
    static let variable = "SWITCHER_PROVIDER_API_KEY"
    static func render(_ profile: Profile, base: URL, existing: String, catalogPath: String) throws -> String {
        let p = try profile.validated()
        let url = try Profile.normalizedEndpoint(base.absoluteString)
        guard
            !p.needsBridge
                ? url == p.endpoint
                : (base.host() == "127.0.0.1" && base.port != nil && base.scheme == "http" && base.path == "/v1")
        else { throw Failure("无法核实启动端点，请重新选择配置。") }
        let provider = "[model_providers.OpenAI]"
        var extras: [String] = []
        var header: [String] = []
        var inTarget = false
        var root = true
        let ownKeys = ["model", "model_provider", "model_reasoning_effort", "model_catalog_json"]
        for raw in existing.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") {
                root = false
                inTarget = trimmed == provider || trimmed.hasPrefix("[model_providers.OpenAI.")
            }
            if inTarget || trimmed.isEmpty || trimmed == "# ChatGPT Switcher" { continue }
            if root {
                let k =
                    trimmed.split(separator: "=", maxSplits: 1).first.map {
                        String($0).trimmingCharacters(in: .whitespaces)
                    } ?? ""
                if !ownKeys.contains(k) { header.append(raw) }
            } else {
                extras.append(raw)
            }
        }
        let settings =
            ["# ChatGPT Switcher", "model_provider = \"OpenAI\"", "model = \"\(p.effectiveModel)\"",
             try catalogSetting(catalogPath)] + header
        let providerLines = [
            provider, "name = \"OpenAI\"", "base_url = \"\(url)\"", "wire_api = \"responses\"",
            "requires_openai_auth = false", "env_key = \"\(variable)\"", "supports_websockets = false",
        ]
        return (settings + [""] + extras + [""] + providerLines + [""]).joined(separator: "\n")
    }
    static func catalogSetting(_ path: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let literal = String(decoding: try encoder.encode(path), as: UTF8.self)
        return "model_catalog_json = " + literal
    }
    static func apply(_ p: Profile, base: URL, to layout: Layout, catalog: Data) throws {
        try layout.prepare()
        let file = layout.home.appendingPathComponent("switcher-models.json")
        try Layout.write(catalog, to: file)
        let old =
            FileManager.default.fileExists(atPath: layout.config.path)
            ? try String(contentsOf: layout.config, encoding: .utf8) : ""
        if layout.xingchiUser != nil {
            let original = try XingchiConfig(old)
            let next = try original.updated(profile: p, base: base, catalogPath: file.path)
            guard next != old else { return }
            let backup = layout.root.appendingPathComponent("original-xingchi.toml")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try Layout.write(Data(old.utf8), to: backup)
            }
            try Layout.write(Data(next.utf8), to: layout.config)
            return
        }
        let text = try render(p, base: base, existing: old, catalogPath: file.path)
        if !old.isEmpty && old != text {
            try Layout.write(Data(old.utf8), to: layout.root.appendingPathComponent("previous-config.toml"))
        }
        try Layout.write(Data(text.utf8), to: layout.config)
    }
    static func environment(layout: Layout, value: String) -> [String: String] {
        if layout.xingchiUser != nil {
            return ["CODEX_HOME": layout.home.path, "CODEX_ELECTRON_USER_DATA_PATH": layout.electron.path,
                "XINGCHI_API_KEY": value, variable: "", "OPENAI_API_KEY": "", "OPENAI_BASE_URL": "", "CODEX_API_KEY": ""]
        }
        return [
            "CODEX_HOME": layout.home.path, "CODEX_ELECTRON_USER_DATA_PATH": layout.electron.path,
            variable: value, "XINGCHI_API_KEY": "", "OPENAI_API_KEY": "", "OPENAI_BASE_URL": "", "CODEX_API_KEY": "",
            "CODEX_APP_SERVER_FORCE_CLI": "1", "CODEX_APP_SERVER_USE_LOCAL_DAEMON": "0",
        ]
    }
}

struct LaunchRecord: Codable, Equatable {
    var pid: Int32
    var timestamp: TimeInterval
    var profile: UUID
    var revision: UUID
    var responses: Bool
    var endpoint: String
    var name: String
    var dockIconID: String? = nil
    var compactRun: String? = nil
    func matches(_ p: Profile, owner: Profile) -> Bool {
        profile == p.id && p.revision == revision && endpoint == p.endpoint && dockIconID == owner.dockIconID
    }
}
struct LastEndpoint: Codable {
    let endpoint: String
    let name: String
}

@MainActor final class Launcher {
    let layout: Layout
    private var bridge: ChatBridge?
    private var bridgePID: pid_t?
    private(set) var pending = false
    init(_ layout: Layout) { self.layout = layout }
    var last: LastEndpoint? { try? JSONDecoder().decode(LastEndpoint.self, from: Data(contentsOf: layout.last)) }
    var sessionsExist: Bool {
        FileManager.default.fileExists(atPath: layout.home.appendingPathComponent("sessions").path)
    }
    var isServing: Bool { bridge != nil && running() != nil }
    static let bundleID = "com.openai.codex"
    static func desktopApp() throws -> URL {
        let fm = FileManager.default
        for root in [
            URL(fileURLWithPath: "/Applications"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ] {
            for n in ["ChatGPT.app", "Codex.app"] {
                let url = root.appendingPathComponent(n)
                if Bundle(url: url)?.bundleIdentifier == bundleID { return url }
            }
        }
        throw Failure("找不到官方 ChatGPT / Codex 客户端。请先安装到「应用程序」。")
    }
    // NSRunningApplication may lag behind a process exit by an event-loop turn.
    // Signal zero queries existence only. Never send a stop signal to a PID.
    static func processExists(_ pid: pid_t) -> Bool {
        guard pid > 1 else { return false }
        return Darwin.kill(pid, 0) == 0 || errno != ESRCH
    }
    static func exited(_ app: NSRunningApplication, pid: pid_t) -> Bool {
        app.isTerminated || !processExists(pid)
    }
    var lockOwner: pid_t? { Self.lockOwner(in: layout.electron) }
    static func lockOwner(in directory: URL) -> pid_t? {
        let lock = directory.appendingPathComponent("SingletonLock")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: lock.path),
            let num = target.split(separator: "-").last, let pid = Int32(num), Self.processExists(pid)
        else { return nil }
        return pid
    }
    func running() -> (NSRunningApplication, LaunchRecord)? {
        guard let r = try? JSONDecoder().decode(LaunchRecord.self, from: Data(contentsOf: layout.instance)),
            Self.processExists(r.pid),
            let a = NSRunningApplication(processIdentifier: r.pid), let date = a.launchDate,
            abs(date.timeIntervalSince1970 - r.timestamp) < 0.01, !a.isTerminated, a.bundleIdentifier == Self.bundleID
        else { return nil }
        return (a, r)
    }
    func hasUntrackedClient() -> Bool {
        guard let pid = lockOwner else { return false }
        if let app = NSRunningApplication(processIdentifier: pid), let id = app.bundleIdentifier, id != Self.bundleID {
            return false
        }
        return running()?.1.pid != pid
    }
    func poll() {
        guard !pending, bridge != nil, running()?.1.pid != bridgePID else { return }
        bridge?.stop()
        bridge = nil
        bridgePID = nil
    }
    func canFocus(_ p: Profile, owner: Profile) -> Bool {
        guard let (_, r) = running() else { return false }
        return r.matches(p, owner: owner) && (!p.needsBridge || r.pid == bridgePID)
    }
    func focus(_ app: NSRunningApplication) {
        app.unhide()
        app.activate(options: [.activateAllWindows])
    }
    func activeTurns() -> Int? {
        let dbURL = layout.home.appendingPathComponent("thread_history_1.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        var db: OpaquePointer?
        defer { if let db { sqlite3_close(db) } }
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            return nil
        }
        var q: OpaquePointer?
        defer { sqlite3_finalize(q) }
        let query =
            "SELECT count(*) FROM thread_turns WHERE completed_at IS NULL AND lower(status) IN ('inprogress','in_progress','running','started','pending') AND NOT EXISTS (SELECT 1 FROM thread_turns x WHERE x.thread_id=thread_turns.thread_id AND x.rollout_ordinal>thread_turns.rollout_ordinal)"
        guard sqlite3_prepare_v2(db, query, -1, &q, nil) == SQLITE_OK, sqlite3_step(q) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int(q, 0))
    }
    private func open(_ url: URL, _ config: NSWorkspace.OpenConfiguration) async throws -> NSRunningApplication {
        try await withCheckedThrowingContinuation { c in
            NSWorkspace.shared.openApplication(at: url, configuration: config) { app, err in
                if let app { c.resume(returning: app) } else { c.resume(throwing: err ?? Failure("未能打开应用。")) }
            }
        }
    }
    func openOfficial() async throws {
        let kind = NativeClient.official
        if let app = kind.running() { focus(app); return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        c.addsToRecentItems = false
        c.createsNewApplicationInstance = true
        c.arguments = ["--user-data-dir=\(kind.dataDirectory.path)"]
        c.environment = [
            "CODEX_HOME": FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path,
            "CODEX_ELECTRON_USER_DATA_PATH": kind.dataDirectory.path, RuntimeConfig.variable: "", "XINGCHI_API_KEY": "",
            "OPENAI_API_KEY": "", "OPENAI_BASE_URL": "", "CODEX_API_KEY": "",
        ]
        _ = try await open(Self.desktopApp(), c)
    }
    func quit(_ record: LaunchRecord) async throws {
        guard !pending, !hasUntrackedClient() else { throw Failure("无法确认当前客户端，请手动退出。") }
        pending = true
        defer { pending = false }
        try await stopVerified(record)
        bridge?.stop()
        bridge = nil
        bridgePID = nil
    }
    private func stopVerified(_ expected: LaunchRecord) async throws {
        guard let (app, rec) = running(), expected == rec, lockOwner == rec.pid else {
            throw Failure("客户端状态已变化，请重新选择窗口。")
        }
        guard app.terminate() || Self.exited(app, pid: rec.pid) else { throw Failure("未能正常退出，请手动退出该客户端。") }
        for _ in 0..<160 {
            if Self.exited(app, pid: rec.pid) { break }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        guard Self.exited(app, pid: rec.pid) else { throw Failure("客户端仍在运行。请检查未完成的任务或退出确认窗口。") }
        try await Task.sleep(nanoseconds: 350_000_000)
    }
    static func stockCLI(in installed: URL) throws -> URL {
        let resources = installed.appendingPathComponent("Contents/Resources")
        guard let stock = ["codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex-cli/bin/codex", "codex"]
            .map({ resources.appendingPathComponent($0) }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else { throw Failure("找不到内置 Codex CLI，请更新客户端。") }
        return stock
    }
    func switchTo(_ p: Profile, owner: Profile, key: String, catalog: Data, allowedToClose: LaunchRecord?,
                  shared: (port: Int, token: String, run: String)? = nil, useV1: Bool = false) async throws {
        let installed = try Self.desktopApp()
        let compactRun = shared?.run ?? p.compact.map { _ in UUID().uuidString }
        var overrides = [String:String]()
        if let options = p.compact, let compactRun {
            let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SwitcherCompact")
            let stock = try Self.stockCLI(in: installed)
            let fm = FileManager.default
            guard layout.home.standardizedFileURL.path != fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex").standardizedFileURL.path,
                fm.isExecutableFile(atPath: helper.path)
            else { throw Failure("找不到自动压缩组件或内置 Codex CLI。请更新切换器，或关闭该配置的自动压缩。") }
            overrides = [
                "CODEX_CLI_PATH": helper.path, "CODEX_APP_RUNTIME_CLI_PATH": helper.path,
                "CODEX_APP_SERVER_FORCE_CLI":"1", "CODEX_APP_SERVER_USE_LOCAL_DAEMON":"0",
                "SWITCHER_STOCK_CLI": stock.path, "SWITCHER_COMPACT_RUN":compactRun,
                "SWITCHER_COMPACT_LIMIT":String(options.threshold), "SWITCHER_COMPACT_RESUME":options.resume ? "1":"0"
            ]
        }
        if let shared {
            overrides["MUXWING_PORT"] = String(shared.port)
            overrides["MUXWING_TOKEN"] = shared.token
        }
        guard !pending, !hasUntrackedClient() else { throw Failure("已有其他客户端占用切换器目录，请先手动退出那个客户端。") }
        pending = true
        defer { pending = false }
        guard let base = URL(string: p.endpoint) else { throw Failure("端点无效。") }
        var sendKey = key
        let upstream = useV1 && base.path.isEmpty ? base.appendingPathComponent("v1") : base
        var target = upstream
        var newBridge: ChatBridge?
        if p.needsBridge {
            sendKey = UUID().uuidString + UUID().uuidString
            struct Catalog: Decodable {
                struct Model: Decodable { let slug: String }
                let models: [Model]
            }
            let allowed = try JSONDecoder().decode(Catalog.self, from: catalog).models.map(\.slug)
            guard allowed.contains(p.model) else { throw Failure("请先选择要使用的模型。") }
            let b = ChatBridge(
                baseURL: upstream, apiKey: key, token: sendKey,
                responses: p.responses, allowed: allowed)
            target = try b.start()
            newBridge = b
        }
        defer { newBridge?.stop() }
        let client = await DockClient.shared.prepare(installed, owner: owner)
        var opened = false
        defer {
            if !opened && client != installed { DockClient.shared.discard(client.deletingLastPathComponent()) }
        }
        if running() != nil {
            guard let allowedToClose else { throw Failure("客户端状态已变化，请重新选择配置。") }
            try await stopVerified(allowedToClose)
        }
        bridge?.stop()
        bridge = nil
        bridgePID = nil
        guard !hasUntrackedClient() else { throw Failure("旧客户端尚未退出，请稍后再试。") }
        if shared != nil {
            try layout.prepare()
            // Offline default if a future desktop build bypasses our helper.
            let offline = """
            cli_auth_credentials_store = "file"
            model_provider = "muxwing_offline"
            [model_providers.muxwing_offline]
            name = "MuxWing offline"
            base_url = "http://127.0.0.1:1/v1"
            wire_api = "responses"
            requires_openai_auth = false
            supports_websockets = false
            """
            if !FileManager.default.fileExists(atPath: layout.config.path) {
                try Layout.write(Data(offline.utf8), to: layout.config)
            }
        } else {
            var runtimeProfile = p
            runtimeProfile.endpoint = upstream.absoluteString
            try RuntimeConfig.apply(runtimeProfile, base: target, to: layout, catalog: catalog)
        }
        let existing = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).map(\.processIdentifier))
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        config.addsToRecentItems = false
        config.arguments = ["--user-data-dir=\(layout.electron.path)"]
        config.environment = RuntimeConfig.environment(layout: layout, value: sendKey).merging(overrides) { _, new in new }
        let app = try await open(client, config)
        opened = true
        // Check the actual Electron lock immediately, including on a warm launch.
        let pid = app.processIdentifier
        let deadline = ProcessInfo.processInfo.systemUptime + 9.35
        while ProcessInfo.processInfo.systemUptime < deadline {
            if lockOwner == pid || Self.exited(app, pid: pid) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard !Self.exited(app, pid: pid), lockOwner == pid, let date = app.launchDate,
            app.bundleIdentifier == Self.bundleID, !existing.contains(pid)
        else { throw Failure("未能确认独立客户端已启动。原版和星驰版不会被关闭。") }
        let r = LaunchRecord(
            pid: app.processIdentifier, timestamp: date.timeIntervalSince1970, profile: p.id, revision: p.revision,
            responses: p.responses, endpoint: p.endpoint, name: p.name, dockIconID: owner.dockIconID, compactRun: compactRun)
        try Layout.save(r, to: layout.instance)
        bridge = newBridge
        newBridge = nil
        bridgePID = bridge == nil ? nil : r.pid
        try Layout.save(LastEndpoint(endpoint: p.endpoint, name: p.name), to: layout.last)
        focus(app)
    }
}
