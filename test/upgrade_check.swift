// swiftc -parse-as-library $(find macos/Runner/Core -name '*.swift' ! -name PanelMotion.swift) test/upgrade_check.swift -o /tmp/MuxWingUpgradeCheck
import Foundation

private struct InterleavingVault: SecretVault {
    let local: LocalKeys
    let afterAdd: () throws -> Void
    func read(_ profile: Profile) throws -> String { try local.read(profile) }
    func add(_ key: String, for profile: Profile) throws {
        try local.add(key, for: profile)
        try afterAdd()
    }
    func remove(_ profile: Profile, includingLegacy: Bool) throws {
        try local.remove(profile, includingLegacy: includingLegacy)
    }
}

@main struct UpgradeCheck {
    static func main() throws {
        for resume in [false, true] {
            let data = Data("{\"threshold\":90,\"resume\":\(resume)}".utf8)
            let legacyOptions = try JSONDecoder().decode(CompactOptions.self, from: data)
            precondition(legacyOptions.midTask == nil && legacyOptions.midTaskEnabled == resume)
            precondition(legacyOptions.mode == nil)
        }
        let pauseOptions = CompactOptions(threshold: 80, resume: false, midTask: true)
        let roundTrip = try JSONDecoder().decode(CompactOptions.self, from: JSONEncoder().encode(pauseOptions))
        precondition(roundTrip.midTaskEnabled && !roundTrip.resume)
        precondition(pauseOptions.mode == "adaptive" && roundTrip.mode == "adaptive")
        let explicitOff = CompactOptions(threshold: 80, resume: true, midTask: false)
        precondition(!explicitOff.midTaskEnabled)
        let fm = FileManager.default
        let support = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: support) }
        let current = support.appendingPathComponent("MuxWing", isDirectory: true)
        let legacy = support.appendingPathComponent(LegacyInstall.directory, isDirectory: true)
        precondition(Layout.user(in: support).root == current)
        try Layout(root: current).prepare()
        try Layout(root: current).window(UUID()).prepare()
        try fm.createDirectory(at: current.appendingPathComponent("model-cache"), withIntermediateDirectories: true)
        try Layout.save([String: String](), to: current.appendingPathComponent("api-keys.json"))
        try Layout.save(["enabled": true], to: current.appendingPathComponent("compression.json"))
        let original = Layout(root: legacy)
        try original.prepare()
        let chat = original.home.appendingPathComponent("history.jsonl")
        try Layout.write(Data("preserved".utf8), to: chat)
        precondition(Layout.user(in: support).home == original.home)

        let p = Profile(name: "日常", endpoint: "https://example.invalid/v1", keyID: UUID())
        // Registries saved before the switch default to standard speed.
        let encoded = try JSONEncoder().encode(p)
        var oldProfile = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        oldProfile.removeValue(forKey: "fastMode")
        let migrated = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: oldProfile))
        precondition(!migrated.fastMode)
        var fastProfile = migrated
        fastProfile.fastMode = true
        let restoredFast = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(fastProfile))
        precondition(restoredFast.fastMode && restoredFast.id == migrated.id)
        try Layout.save([p], to: original.registry)
        try Layout.write(Data("partial".utf8), to: Layout(root: current).home.appendingPathComponent("config.toml"))
        let store = ProfileStore(layout: Layout.user(in: support))
        let missing = try store.load(readLegacy: { _ in "demo-key" })
        precondition(store.list == [p])
        precondition(missing.isEmpty)
        let reopened = ProfileStore(layout: Layout.user(in: support))
        try reopened.load()
        let key = try reopened.resolve(p, entered: "")
        precondition(key == "demo-key")
        let window = reopened.layout.window(p.id)
        precondition(window.home == original.window(p.id).home)
        try window.prepare()
        let old = "# \(LegacyInstall.directory)\n[projects.local]\ntrust_level = \"trusted\"\n"
        try Layout.write(Data(old.utf8), to: window.config)
        for _ in 0..<2 {
            try RuntimeConfig.apply(p, base: URL(string: p.endpoint)!, to: window, catalog: Data())
        }
        let config = try String(contentsOf: window.config, encoding: .utf8)
        precondition(config.hasPrefix("# MuxWing\n") && config.components(separatedBy: "# MuxWing").count == 2)
        precondition(!config.contains("# \(LegacyInstall.directory)") && config.contains("[projects.local]"))
        let backup = try String(contentsOf: window.root.appendingPathComponent("previous-config.toml"), encoding: .utf8)
        precondition(backup == old)

        try Layout.save([Profile](), to: Layout(root: current).registry)
        precondition(Layout.user(in: support).root == current)
        let untouched = try Data(contentsOf: LocalKeys(layout: Layout(root: current)).file)
        let currentKeys = try JSONDecoder().decode([String: String].self, from: untouched)
        precondition(currentKeys.isEmpty)
        let history = try String(contentsOf: chat, encoding: .utf8)
        precondition(history == "preserved")
        let importLayout = Layout(root: support.appendingPathComponent("import"))
        try importLayout.prepare()
        try Layout.save([p], to: importLayout.registry)
        let imported = LocalKeys(layout: importLayout)
        let importer = ProfileStore(layout: importLayout)
        expectFailure {
            try importer.load(readLegacy: { profile in
                try imported.add("newer", for: profile)
                return "older"
            })
        }
        let newer = try imported.read(p)
        precondition(newer == "newer" && importer.locked)
        let appended = Profile(name: "恢复的配置", endpoint: p.endpoint, icon: "/",
            compact: CompactOptions(threshold: 42, resume: true, overlay: false))
        let empty = Profile(name: "待补密钥", endpoint: p.endpoint)
        let fresh = ProfileStore(layout: original)
        try fresh.load()
        expectFailure {
            try fresh.restore([.init(profile: appended, key: "backup-demo"), .init(profile: p, key: nil)])
        }
        precondition(fresh.list == [p])
        let groups = original.root.appendingPathComponent("profile-groups.json")
        try Layout.write(Data("{}".utf8), to: groups)
        expectFailure {
            try fresh.restore([.init(profile: appended, key: "backup-demo")],
                settings: ["profile-groups.json": "changed"])
        }
        try fresh.load()
        precondition(fresh.list == [p])
        try fresh.restore([.init(profile: appended, key: "backup-demo"), .init(profile: empty, key: nil)])
        try fresh.load()
        precondition(fresh.list.count == 3 && !fresh.list[2].hasCredential)
        precondition(fresh.list[1].icon == "/" && fresh.list[1].compact == nil)
        let first = try fresh.resolve(p, entered: "")
        let second = try fresh.resolve(appended, entered: "")
        precondition(first == "demo-key" && second == "backup-demo")
        let id = UUID().uuidString.lowercased()
        let log = "sessions/2026/01/01/rollout-2026-01-01T12-00-00-\(id).jsonl"
        let input = window.home.appendingPathComponent(log)
        try fm.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = """
        {"type":"session_meta","payload":{"id":"\(id)"}}
        {"type":"response_item","payload":{"text":"test"}}
        {"type":"token_usage_record","payload":{"response_id":"one"}}
        {"type":"event_msg","payload":{"type":"token_count"}}

        """
        try Data(lines.utf8).write(to: input)
        _ = try HistoryImport.run(source: window.home, destination: importLayout.home)
        let source = try String(contentsOf: input, encoding: .utf8)
        let copy = try String(contentsOf: importLayout.home.appendingPathComponent(log), encoding: .utf8)
        precondition(source == lines && copy.components(separatedBy: "muxwing_imported").count == 3)
        try checkKeysAndWriters(Layout(root: support.appendingPathComponent("isolated")))
        print("PASS: fresh install, legacy data, keys, history, config rewrite and directory precedence, legacy keys and concurrent writers")
    }

    static func expectFailure(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("expected a rejected operation") } catch {}
    }

    static func checkKeysAndWriters(_ layout: Layout) throws {
        let a = ProfileStore(layout: layout), b = ProfileStore(layout: layout)
        try a.load()
        let old = Profile(name: "旧配置", endpoint: "https://example.invalid/v1")
        let other = Profile(name: "保留", endpoint: old.endpoint)
        let keyFile = LocalKeys(layout: layout).file
        func keys() throws -> [String: String] {
            try JSONDecoder().decode([String: String].self, from: Data(contentsOf: keyFile))
        }
        let legacy = old.id.uuidString + ".original", keep = other.id.uuidString + ".original"
        let original = [legacy: "old-demo", keep: "other-demo"]
        try Layout.save([old, other], to: layout.registry)
        try Layout.save(original, to: keyFile)
        expectFailure { _ = try a.save(Profile(name: "新增", endpoint: old.endpoint), entered: "demo") }
        try a.load()
        try b.load()
        expectFailure { _ = try a.resolve(old, entered: "") }
        expectFailure { _ = try a.save(old, entered: "") }
        // Simulate an old process writing between key staging and registry commit.
        let interfering = InterleavingVault(local: LocalKeys(layout: layout)) {
            expectFailure { try b.delete(other) } // A cooperating writer is locked out.
            try Layout.save([other, old], to: layout.registry)
        }
        let racing = ProfileStore(layout: layout, vault: interfering)
        try racing.load()
        expectFailure { _ = try racing.save(old, entered: "rolled-back") }
        let onDisk = try JSONDecoder().decode([Profile].self, from: Data(contentsOf: layout.registry))
        precondition(onDisk == [other, old])
        try Layout.save([old, other], to: layout.registry)
        let before = try keys()
        precondition(before == original)
        let updated = try b.save(old, entered: "replacement")
        let after = try keys()
        precondition(after == [updated.credentialReference!: "replacement", keep: "other-demo"])
        expectFailure { try a.delete(other) }
        expectFailure { _ = try a.save(old, entered: "stale") }
        let unchanged = try keys()
        precondition(unchanged == after)
        try a.load()
        precondition(a.list == [updated, other])
        try a.delete(other)
        let remaining = try keys()
        precondition(remaining == [updated.credentialReference!: "replacement"])
        try FileManager.default.removeItem(at: layout.registry)
        expectFailure { try a.delete(updated) }
        precondition(!FileManager.default.fileExists(atPath: layout.registry.path))
    }
}
