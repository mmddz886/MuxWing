import AppKit
import FlutterMacOS

@MainActor final class Host {
  let store: ProfileStore
  let pool: WindowPool
  private var plans = [HistoryClear.Plan]()
  private var initialized = false
  private let demo = CommandLine.arguments.contains("--preview")
  private lazy var strip = CompactPanel()
  weak var window: MainFlutterWindow?

  init(_ window: MainFlutterWindow) {
    self.window = window
    let layout =
      demo
      ? Layout(
        root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
      : Layout.user
    store = ProfileStore(layout: layout)
    pool = WindowPool(layout: layout)
  }

  private func profile(_ id: String) throws -> Profile {
    guard let p = store.list.first(where: { $0.id.uuidString == id }) else {
      throw Failure("配置已变化。")
    }
    return p
  }
  private func location(_ id: String) throws -> ChatLocation {
    let user = FileManager.default.homeDirectoryForCurrentUser
    if id == "official" || id == "xingchi" {
      let kind: NativeClient = id == "official" ? .official : .xingchi
      return ChatLocation(
        id: id, name: kind.name,
        home: user.appendingPathComponent(id == "official" ? ".codex" : ".codex-xingchi"),
        electron: kind.dataDirectory)
    }
    let p = try profile(id)
    guard let l = pool.windows[p.id]?.layout else { throw Failure("无法定位该窗口。") }
    return ChatLocation(id: id, name: p.name, home: l.home, electron: l.electron)
  }
  private func checkIdle(_ id: String) throws -> ChatLocation {
    let target = try location(id)
    guard !target.occupied, pool.poll().keys.allSatisfy({ $0.uuidString != id }) else {
      throw Failure("请先完全退出「\(target.name)」。")
    }
    return target
  }
  private func poll() -> [String: Any] {
    let running = pool.poll()
    var result = [String: Any]()
    func status(_ pid: pid_t?) -> [String: Any] {
      guard let pid else { return [:] }
      return ["pid": Int(pid), "bytes": Int(ClientMemory.measure(pid)?.bytes ?? 0)]
    }
    if !demo { result["official"] = status(NativeClient.official.running()?.processIdentifier) }
    for p in store.list {
      guard let client = pool.windows[p.id] else { continue }
      var s = status(running[p.id]?.pid)
      if let record = running[p.id] {
        s["active"] = record.profile.uuidString
        if let run = record.compactRun {
          s["compactRun"] = run
          s["home"] = client.layout.home.path
        }
        s["stale"] =
          !(store.list.first(where: { $0.id == record.profile }).map { client.canFocus($0, owner: p) }
          ?? false)
      }
      s["last"] = client.last?.endpoint
      s["occupied"] = client.hasUntrackedClient()
      result[p.id.uuidString] = s
    }
    return result
  }
  private func png(_ image: NSImage, size: CGFloat) -> FlutterStandardTypedData? {
    let view = NSImage(size: NSSize(width: size, height: size))
    view.lockFocus()
    image.draw(in: NSRect(origin: .zero, size: view.size))
    view.unlockFocus()
    guard let data = view.tiffRepresentation,
      let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
    else { return nil }
    return FlutterStandardTypedData(bytes: png)
  }
  func call(_ method: String, _ args: [String: Any]) async throws -> Any? {
    let id = args["id"] as? String ?? ""
    let key = args["key"] as? String ?? ""
    switch method {
    case "compactFront":
      return NSWorkspace.shared.frontmostApplication.map { Int($0.processIdentifier) }
    case "compactStrip":
      if let pid = args["pid"] as? Int32, let width = args["width"] as? Int,
         let pixels = args["pixels"] as? FlutterStandardTypedData,
         pool.windows.values.contains(where: { client in
           guard let record = client.running()?.1 else {return false}
           return record.pid == pid && record.compactRun != nil
         }) {
        strip.show(pid:pid,width:width,rgba:pixels.data)
      } else { strip.clear() }
    case "panel":
      await window?.expand(
        args["open"] as? Bool == true, immediate: args["immediate"] as? Bool == true)
    case "hide": window?.orderOut(nil)
    case "officialIcon":
      if let url = try? Launcher.desktopApp() {
        return png(NSWorkspace.shared.icon(forFile: url.path), size: 64)
      }
    case "symbol":
      if let icon = NSImage(systemSymbolName: id, accessibilityDescription: nil) {
        return png(icon, size: 32)
      }
    case "icon": return try ProfileIcon.normalized(id)
    default:
      if !demo && method != "poll"
        && !NSRunningApplication.runningApplications(
          withBundleIdentifier: "local.bike.chatgpt-switcher"
        ).isEmpty
      {
        throw Failure("请先退出原版切换器，避免同时修改配置。")
      }
      if method == "load" {
        var warning = ""
        if !initialized {
          try store.load(seedExample: false)
          if !demo {
            do {
              try store.importXingchi(user: FileManager.default.homeDirectoryForCurrentUser)
            } catch { warning = error.localizedDescription }
            let missed = try LocalKeys(layout: store.layout).migrate(
              store.list, readLegacy: LegacyKeychain().read)
            if !missed.isEmpty { warning = "请重新填写 API Key：" + missed.joined(separator: "、") }
          } else {
            _ = try store.save(
              Profile(id: Profile.xingchiID, name: "星驰桌面版", endpoint: Profile.example.endpoint),
              entered: "demo-0123456789")
            if CommandLine.arguments.contains("--trace-motion") {
              // Two equal PNGs and a different one reproduce the list repaint case.
              for (index, symbol) in ["star.fill", "star.fill", "heart.fill"].enumerated() {
                if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil),
                  let bytes = png(image, size: 36)
                {
                  let icon = ProfileIcon.prefix + bytes.data.base64EncodedString()
                  _ = try store.save(
                    Profile(
                      name: "图标预览 \(index + 1)", endpoint: "https://example.invalid/v1", icon: icon),
                    entered: "demo-0123456789")
                }
              }
            }
          }
          try pool.restore(store.list)
          if !demo { DockClient.shared.restore() }
          initialized = true
        }
        var extras = [String: String]()
        if !demo && !store.list.contains(where: { $0.isXingchi }) { extras["xingchi"] = "星驰桌面版" }
        if pool.original.sessionsExist && pool.legacyOwner == nil { extras["legacy"] = "旧版切换器" }
        defer { store.cleanupError = nil }
        return [
          "profiles": try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.list)),
          "warning": store.cleanupError ?? warning, "sources": extras, "preview": demo,
          "traceMotion": demo && CommandLine.arguments.contains("--trace-motion"),
          "argument": IconArgument.parse(CommandLine.arguments) ?? "",
        ]
      }
      guard initialized else { throw Failure("配置尚未加载。") }
      if demo && !["poll", "resolve", "save", "delete"].contains(method) {
        throw Failure("预览模式不访问真实客户端。")
      }
      switch method {
      case "poll": return poll()
      case "turns":
        let owner = try profile(id)
        return pool.windows[owner.id]?.activeTurns()
      case "save", "resolve":
        let draft = try JSONDecoder().decode(
          Profile.self, from: JSONSerialization.data(withJSONObject: args["profile"] ?? [:]))
        if method == "resolve" { return try store.resolve(draft.validated(), entered: key) }
        _ = try store.save(draft, entered: key)
        pool.sync(store.list)
      case "delete":
        let p = try profile(id)
        _ = try checkIdle(id)
        guard !pool.poll().values.contains(where: { $0.profile == p.id }) else {
          throw Failure("请先退出使用该配置的客户端。")
        }
        try store.delete(p)
        pool.sync(store.list)
      case "launch", "quit":
        if id == "official" {
          try await pool.original.openOfficial()
          return nil
        }
        let owner = try profile(id)
        guard let c = pool.windows[owner.id] else { throw Failure("无法定位此窗口。") }
        let old = c.running()?.1
        guard Int(old?.pid ?? 0) == args["pid"] as? Int else { throw Failure("客户端状态已变化，请重试。") }
        if method == "quit" {
          if let old { try await c.quit(old) }
          return nil
        }
        let p = try profile(args["active"] as? String ?? id)
        if c.canFocus(p, owner: owner), let app = c.running()?.0 {
          c.focus(app)
        } else if owner.isXingchi && p.id == owner.id && old == nil,
          let app = NativeClient.xingchi.running()
        {
          c.focus(app)
        } else {
          try await c.switchTo(p, owner: owner, key: store.resolve(p, entered: ""), allowedToClose: old)
        }
      case "import":
        let dst = try checkIdle(id).home
        let from = args["from"] as? String ?? ""
        let src = try from == "legacy" ? pool.original.layout.home : location(from).home
        return try await Task.detached { try HistoryImport.run(source: src, destination: dst) }
          .value
      case "preview":
        plans = []
        let targets = try (args["ids"] as? [String] ?? []).map { try checkIdle($0) }
        plans = try await Task.detached { try targets.map { try HistoryClear.preview($0) } }.value
        return plans.map { "\($0.target.name) · \($0.count) 条会话" }.joined(separator: "\n")
      case "clear":
        let approved = plans
        plans = []
        var report = [String]()
        for item in approved {
          do {
            _ = try checkIdle(item.target.id)
            let backup = try await Task.detached {
              try HistoryClear.clear(item) {
                try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
              }
            }.value
            report.append(
              item.target.name + "：" + (backup.map { "恢复目录 " + $0.path } ?? "已清理 \(item.count) 条会话")
            )
          } catch { report.append(item.target.name + "：" + error.localizedDescription) }
        }
        return report.joined(separator: "\n")
      default: throw Failure("不支持的操作。")
      }
    }
    return nil
  }
}
