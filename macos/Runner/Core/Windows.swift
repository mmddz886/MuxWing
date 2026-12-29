import AppKit
import Darwin

/// Physical footprint of one client and its current descendants, without reading
/// their command lines, environment, or conversation data. RSS double counts
/// memory shared by the Electron helpers and makes this estimate misleading.
struct ClientMemory: Equatable {
    let bytes: UInt64
    let processes: Int
    var text: String {
        let mib = Double(bytes) / 1_048_576
        return mib >= 1024 ? String(format: "%.2f GiB", mib / 1024) : String(format: "%.0f MiB", mib)
    }
    static func measure(_ pid: pid_t) -> ClientMemory? {
        guard pid > 1 else { return nil }
        var pending = [pid]
        var visited = Set<pid_t>()
        var total: UInt64 = 0
        var samples = 0
        var ids = [pid_t](repeating: 0, count: 256)
        while let item = pending.popLast() {
            guard visited.insert(item).inserted else { continue }
            var info = rusage_info_v2()
            let rc = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(item, RUSAGE_INFO_V2, $0)
                }
            }
            guard rc == 0 else {
                if item == pid { return nil }
                continue
            }
            samples += 1
            total += info.ri_phys_footprint
            let n = proc_listchildpids(item, &ids, Int32(256 * MemoryLayout<pid_t>.stride))
            if n > 0 { pending += ids.prefix(min(Int(n), 256)).filter { $0 > 1 } }
        }
        return ClientMemory(bytes: total, processes: samples)
    }
}

/// Both native clients retain their existing homes and sign-in state.
enum NativeClient: String, CaseIterable, Identifiable {
    case official, xingchi
    var id: Self { self }
    var canCustomize: Bool { self == .xingchi }
    var name: String { self == .official ? "官方订阅" : "星驰桌面版" }
    var description: String { self == .official ? "使用原版账号和聊天记录" : "沿用星驰配置和聊天记录" }
    var dataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            .appendingPathComponent(self == .official ? "Codex" : "Codex-Xingchi")
    }
    @MainActor func running() -> NSRunningApplication? {
        guard let pid = Launcher.lockOwner(in: dataDirectory), let app = NSRunningApplication(processIdentifier: pid),
            !app.isTerminated, app.bundleIdentifier == Launcher.bundleID
        else { return nil }
        return app
    }
}

extension Layout {
    func window(_ id: UUID) -> Layout {
        Layout(
            root: root.appendingPathComponent("Windows", isDirectory: true).appendingPathComponent(
                id.uuidString, isDirectory: true),
            xingchiUser: id == Profile.xingchiID && root == Layout.user.root
                ? FileManager.default.homeDirectoryForCurrentUser : nil)
    }
    var legacyMarker: URL { root.appendingPathComponent("original-window.json") }
}

/// A workspace is owned by the *row*, even if the user temporarily runs it
/// with a different provider. No two parallel clients write the same home.
@MainActor final class WindowPool {
    let base: Layout
    private(set) var windows: [UUID: Launcher] = [:]
    private(set) var legacyOwner: UUID?
    let original: Launcher
    let shared: Launcher
    init(layout: Layout) {
        base = layout
        original = Launcher(layout)
        shared = Launcher(Layout(root: layout.root.appendingPathComponent("MuxWingShared", isDirectory: true)))
    }
    func restore(_ profiles: [Profile]) throws {
        if FileManager.default.fileExists(atPath: base.legacyMarker.path) {
            legacyOwner = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: base.legacyMarker))
        } else if let record = try? JSONDecoder().decode(LaunchRecord.self, from: Data(contentsOf: base.instance)),
            profiles.contains(where: { $0.id == record.profile }),
            !FileManager.default.fileExists(atPath: base.window(record.profile).root.path)
        {
            try Layout.save(record.profile, to: base.legacyMarker)
            legacyOwner = record.profile
        }
        sync(profiles)
    }
    func sync(_ profiles: [Profile]) {
        let ids = Set(profiles.map(\.id))
        windows = windows.filter { ids.contains($0.key) || $0.value.running() != nil || $0.value.pending }
        for id in ids where windows[id] == nil {
            windows[id] = (id == legacyOwner ? original : Launcher(base.window(id)))
        }
    }
    var servingCount: Int { windows.values.filter(\.isServing).count + (shared.running() == nil ? 0 : 1) }
    func poll() -> [UUID: LaunchRecord] {
        var active: [UUID: LaunchRecord] = [:]
        for (id, client) in windows {
            client.poll()
            if let record = client.running()?.1 { active[id] = record }
        }
        return active
    }
}
