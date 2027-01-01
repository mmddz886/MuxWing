import AppKit
import FlutterMacOS

@MainActor final class Host: NSObject {
  let store: ProfileStore
  let pool: WindowPool
  private var consentPanel: SwitchConsentPanel?
  private var preparing: (run: String, panel: SwitchConsentPanel)?
  private var plans = [HistoryClear.Plan]()
  private var deletion: (token: String, plans: [String: HistoryClear.Plan])?
  private var initialized = false
  private var legacyLaunched = false
  private let legacyIDs = [LegacyInstall.bundleID, LegacyInstall.originalBundleID]
  private let demo = CommandLine.arguments.contains("--preview")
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
    super.init()
    if !demo {
      HandoffPDF.prune()
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(appLaunched(_:)),
        name: NSWorkspace.didLaunchApplicationNotification, object: nil)
    }
  }

  // An old app can start after us and exit before our next write. Its
  // preferences and key file can change even when profiles.json did not.
  @objc private func appLaunched(_ note: Notification) {
    guard initialized,
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      let id = app.bundleIdentifier, legacyIDs.contains(id) else { return }
    legacyLaunched = true
  }

  private func checkWriter() throws {
    guard !demo else { return }
    if legacyIDs.contains(where: {
      !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
    }) {
      throw Failure("请先退出旧版应用，避免同时修改配置。")
    }
    if legacyLaunched {
      throw Failure("旧版应用曾同时运行。请重新打开 MuxWing，载入最新数据。")
    }
    if initialized { try store.requireCurrent() }
  }

  private func profile(_ id: String) throws -> Profile {
    guard let p = store.list.first(where: { $0.id.uuidString == id }) else {
      throw Failure("配置已变化。")
    }
    return p
  }
  private func importSource(_ id: String) throws -> ChatLocation {
    if id == "official" {
      return ChatLocation(
        id: id, name: "官方订阅", home: OfficialClient.home, electron: OfficialClient.dataDirectory)
    }
    return try apiLocation(id)
  }
  private func apiLocation(_ id: String) throws -> ChatLocation {
    let p = try profile(id)
    guard let l = pool.windows[p.id]?.layout else { throw Failure("无法定位该窗口。") }
    return ChatLocation(id: id, name: p.name, home: l.home, electron: l.electron)
  }
  private func checkIdle(_ id: String) throws -> ChatLocation {
    let target = try apiLocation(id)
    guard !target.occupied, pool.poll().keys.allSatisfy({ $0.uuidString != id }) else {
      throw Failure("请先完全退出「\(target.name)」。")
    }
    return target
  }
  private func clearHistory(_ plan: HistoryClear.Plan) async throws -> URL? {
    try checkWriter()
    return try await Task.detached {
      try HistoryClear.clear(plan) {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
      }
    }.value
  }
  private func poll() -> [String: Any] {
    let running = pool.poll()
    var result = [String: Any]()
    func status(_ pid: pid_t?) -> [String: Any] {
      guard let pid else { return [:] }
      return ["pid": Int(pid), "bytes": Int(ClientMemory.measure(pid)?.bytes ?? 0)]
    }
    if !demo { result["official"] = status(OfficialClient.running()?.processIdentifier) }
    if !demo, let record = pool.shared.running()?.1 {
      var s = status(record.pid)
      s["compactRun"] = record.compactRun
      s["home"] = pool.shared.layout.home.path
      result["muxwing"] = s
    }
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
    case "diagnosticsRoot": return store.layout.root.path
    case "panel":
      await window?.expand(
        args["open"] as? Bool == true, immediate: args["immediate"] as? Bool == true)
    case "reveal": window?.reveal()
    case "hide": window?.orderOut(nil)
    case "desktopAvailable": return demo || (try? Launcher.desktopApp()) != nil
    case "officialIcon":
      if let url = try? Launcher.desktopApp() {
        let icon = DockClient.codexIcon(in: url) ?? NSWorkspace.shared.icon(forFile: url.path)
        return png(icon, size: 64)
      }
    case "symbol":
      if let icon = NSImage(systemSymbolName: id, accessibilityDescription: nil) {
        return png(icon, size: 32)
      }
    case "icon": return try ProfileIcon.normalized(id)
    default:
      if method != "poll" { try checkWriter() }
      if method == "load" {
        var warning = ""
        if !initialized {
          let missed = try store.load(readLegacy: demo ? nil : LegacyKeychain().read)
          if !demo {
            if !missed.isEmpty { warning = "请重新填写 API Key：" + missed.joined(separator: "、") }
          } else {
            _ = try store.save(
              Profile(name: "日常开发", endpoint: "https://example.invalid/v1"),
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
        if pool.original.sessionsExist && pool.legacyOwner == nil { extras["legacy"] = "旧版聊天记录" }
        defer { store.cleanupError = nil }
        return [
          "compressionRoot": store.layout.root.path,
          "fitWindow": window?.fitsWindow ?? false,
          "profiles": try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.list)),
          "warning": store.cleanupError ?? warning, "sources": extras, "preview": demo,
          "traceMotion": demo && CommandLine.arguments.contains("--trace-motion"),
          "argument": IconArgument.parse(CommandLine.arguments) ?? "",
        ]
      }
      guard initialized else { throw Failure("配置尚未加载。") }
      if method == "checkWrite" { return nil }
      if demo && !["poll", "resolve", "save", "delete"].contains(method) {
        throw Failure("预览模式不访问真实客户端。")
      }
      switch method {
      case "poll": return poll()
      case "catalogCli": return try Launcher.stockCLI(in: Launcher.desktopApp()).path
      case "turns":
        if id == "muxwing" { return pool.shared.activeTurns() }
        let owner = try profile(id)
        return pool.windows[owner.id]?.activeTurns()
      case "restore":
        let rows = try JSONDecoder().decode([ProfileStore.RestoreRow].self,
          from: JSONSerialization.data(withJSONObject: args["rows"] ?? []))
        try store.restore(rows, settings: args["settings"] as? [String: String] ?? [:])
        pool.sync(store.list)
      case "save", "resolve":
        let draft = try JSONDecoder().decode(
          Profile.self, from: JSONSerialization.data(withJSONObject: args["profile"] ?? [:]))
        if method == "resolve" { return try store.resolve(draft.validated(), entered: key) }
        _ = try store.save(draft, entered: key)
        pool.sync(store.list)
      case "previewDelete":
        deletion = nil
        let ids = args["ids"] as? [String] ?? [id]
        guard !ids.isEmpty, Set(ids).count == ids.count else { throw Failure("配置已变化。") }
        let targets = try ids.map { try checkIdle($0) }
        let token = UUID().uuidString
        deletion = (token, [:])
        let checked = try await Task.detached {
          try targets.map { try HistoryClear.preview($0) }
        }.value
        guard deletion?.token == token else { throw Failure("请重新核对聊天记录。") }
        deletion = (token, Dictionary(uniqueKeysWithValues: checked.map { ($0.target.id, $0) }))
        return ["token": token, "count": checked.reduce(0) { $0 + $1.count }]
      case "delete":
        let token = deletion?.token
        let plan = deletion?.plans.removeValue(forKey: id)
        if plan == nil || deletion?.plans.isEmpty == true || token != (args["chatToken"] as? String) {
          deletion = nil
        }
        let p = try profile(id)
        guard !store.locked else { throw Failure("配置文件只读。") }
        let target = try checkIdle(id)
        guard !pool.poll().values.contains(where: { $0.profile == p.id }) else {
          throw Failure("请先退出使用该配置的客户端。")
        }
        var backup: URL?
        if let requested = args["chatToken"] {
          guard let token, requested as? String == token, let plan,
            plan.target.id == id, plan.target.home == target.home
          else { throw Failure("请重新核对该配置的聊天记录。") }
          backup = try await clearHistory(plan)
        }
        do {
          try checkWriter()
          try store.delete(p)
        } catch {
          guard args["chatToken"] != nil else { throw error }
          let recovery = backup.map { "恢复目录 \($0.path)" } ?? "请检查废纸篓。"
          throw Failure("已清理聊天记录，但配置删除失败。\(recovery)")
        }
        pool.sync(store.list)
        return backup?.path
      case "switchConsent":
        guard consentPanel == nil, let run = args["run"] as? String,
          let (_, record) = pool.shared.running(), record.compactRun == run,
          let panel = SwitchConsentPanel.make(pid: record.pid, fields: args)
        else { return false }
        consentPanel = panel
        defer { consentPanel = nil }
        let accepted = await panel.ask()
        guard accepted, pool.shared.running()?.1 == record else { return false }
        if args["notice"] != nil && args["detail"] != nil && args["purpose"] as? String != "apiOnly" {
          _ = preparing?.panel.endProgress()
          preparing = (run, panel)
          panel.showProgress()
        }
        return true
      case "switchDraft":
        guard let run = args["run"] as? String, let pending = preparing, pending.run == run else { return false }
        preparing = nil
        guard pending.panel.endProgress(), let (_, record) = pool.shared.running(),
              record.compactRun == run, consentPanel == nil else { return false }
        let draft = args["draft"] as? String
        let fields: [String: String]
        if draft == nil {
          fields = ["notice": args["failure"] as? String ?? "未能生成摘要。"]
        } else {
          var notice = "未能打开目标聊天"
          if let id = args["thread"] as? String, UUID(uuidString: id) != nil {
            notice = "未能生成摘要 PDF"
            if let document = args["document"] as? [String: String],
               let message = document["pending"],
               let file = try? HandoffPDF.write(document) {
              notice = "未能把摘要 PDF 添加到新聊天"
              if let prompt = HandoffPDF.prompt(file: file, pending: message),
                 DraftLink.deliver(prompt, thread: id, pid: record.pid) { return true }
            }
          }
          fields = ["notice": notice, "detail": "原聊天已保留，消息未发送。可复制文字版摘要，粘贴到目标聊天。", "action": "复制草稿"]
        }
        guard let panel = SwitchConsentPanel.make(pid: record.pid, fields: fields) else { return false }
        consentPanel = panel
        defer { consentPanel = nil }
        if await panel.ask(), let draft, pool.shared.running()?.1 == record {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(draft, forType: .string)
        }
        return false
      case "shared":
        let client = pool.shared
        let current = client.running()
        guard Int(current?.1.pid ?? 0) == args["pid"] as? Int else { throw Failure("聚合订阅状态已变化，请重试。") }
        if let (app, record) = current {
          if args["quit"] as? Bool == true { try await client.quit(record) }
          else { client.focus(app) }
          return nil
        }
        guard let port = args["port"] as? Int, (1...65535).contains(port),
              let token = args["token"] as? String, token.count == 72,
              let run = args["run"] as? String, UUID(uuidString: run) != nil
        else { throw Failure("聚合订阅启动参数无效。") }
        let p = Profile(name: "MuxWing", endpoint: "http://127.0.0.1:\(port)/v1",
                        compact: CompactOptions(threshold: 90, resume: false))
        try await client.switchTo(p, owner: p, key: "", catalog: Data(), allowedToClose: nil,
                                  shared: (port, token, run))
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
        } else {
          guard args["revision"] as? String == p.revision.uuidString,
            let catalog = args["catalog"] as? String, !catalog.isEmpty,
            let selected = args["selectedModel"] as? String, !selected.isEmpty
          else { throw Failure("配置已变化，请重新打开以获取模型。") }
          var launchProfile = p
          launchProfile.model = selected
          if args["disableCompact"] as? Bool == true {
            launchProfile.compact = nil
          } else if let options = args["compact"] as? [String: Any] {
            launchProfile.compact = try JSONDecoder().decode(
              CompactOptions.self, from: JSONSerialization.data(withJSONObject: options))
          }
          try await c.switchTo(launchProfile.validated(), owner: owner, key: store.resolve(p, entered: ""),
            catalog: Data(catalog.utf8), allowedToClose: old, useV1: args["useV1"] as? Bool == true,
            speedProvider: args["speedProvider"] as? String)
        }
      case "import":
        let dst = try checkIdle(id).home
        let from = args["from"] as? String ?? ""
        let src = try from == "legacy" ? pool.original.layout.home : importSource(from).home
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
            guard try checkIdle(item.target.id).home == item.target.home else {
              throw Failure("窗口目录已变化，请重新核对聊天记录。")
            }
            let backup = try await clearHistory(item)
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
