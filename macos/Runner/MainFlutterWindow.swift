import Cocoa
import FlutterMacOS

enum PaneSize {
  static let list: CGFloat = 516
  static let panel: CGFloat = 397
  static let fullWidth = list + panel
  static let titleBar: CGFloat = 28
}

class MainFlutterWindow: NSWindow, NSMenuDelegate {
  private var channel: FlutterMethodChannel!
  private var tray: NSStatusItem!
  private var trayItems: [[String: Any]] = [
    ["title": "显示主窗口", "action": "show"],
    ["title": "退出 MuxWing", "action": "quit"],
  ]
  private var port: CFMessagePort?
  private var host: Host!
  private var motion: PanelMotion!
  private var pending: CheckedContinuation<Void, Never>?
  private enum QuitState: Equatable { case idle, checking(UUID), confirming }
  private var quitState = QuitState.idle
  override func awakeFromNib() {
    let controller = FlutterViewController()
    // FlutterView has its own black backing color, independent of NSWindow.
    // Match the drawer surface while the first expanded frame is in flight.
    controller.backgroundColor = NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 37.0 / 255, green: 38.0 / 255, blue: 42.0 / 255, alpha: 1)
        : .white
    }
    let container = NSViewController()
    let clip = NSView(frame: contentView!.bounds)
    clip.clipsToBounds = true
    clip.autoresizesSubviews = false
    container.view = clip
    container.addChild(controller)
    contentViewController = container
    super.awakeFromNib()
    titleVisibility = .hidden
    titlebarAppearsTransparent = true
    isReleasedWhenClosed = false
    isMovableByWindowBackground = true
    styleMask.insert([.resizable, .fullSizeContentView])
    collectionBehavior.insert(.fullScreenPrimary)
    contentMinSize = NSSize(width: PaneSize.list, height: 480)
    setContentSize(
      NSSize(width: PaneSize.list, height: min(612, (screen?.visibleFrame.height ?? 800) - 12)))
    // Keep the backing surface stationary while AppKit reveals the second pane.
    let stage = controller.view
    stage.autoresizingMask = []
    stage.frame = NSRect(x: 0, y: 0, width: PaneSize.fullWidth, height: clip.bounds.height - PaneSize.titleBar)
    clip.addSubview(stage)
    RegisterGeneratedPlugins(registry: controller)
    motion = PanelMotion(self, stage: stage) { [weak self] _ in
      let completed = self?.pending
      self?.pending = nil
      completed?.resume()
    }
    backgroundColor = NSColor(name: nil) { a in
      a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(red: 0.115, green: 0.119, blue: 0.132, alpha: 1)
        : NSColor(red: 0.965, green: 0.969, blue: 0.979, alpha: 1)
    }
    center()
    host = Host(self)
    channel = FlutterMethodChannel(
      name: "muxwing", binaryMessenger: controller.engine.binaryMessenger)
    motion.onFitChanged = { [weak self] fit in
      self?.channel.invokeMethod("fitWindow", arguments: fit)
    }
    let notifications = NotificationCenter.default
    for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                 NSWindow.didExitFullScreenNotification] {
      notifications.addObserver(self, selector: #selector(syncWindowSize(_:)), name: name, object: self)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      Task { @MainActor in
        do {
          if call.method == "tray",
            let args = call.arguments as? [String: Any], let items = args["items"] as? [[String: Any]]
          {
            self?.trayItems = items
            result(nil)
            return
          }
          result(try await self?.host.call(call.method, call.arguments as? [String: Any] ?? [:]))
        } catch {
          result(FlutterError(code: "muxwing", message: error.localizedDescription, details: nil))
        }
      }
    }
    tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    tray.button?.image = MenuBarIcon.image()
    tray.button?.toolTip = "MuxWing"
    let menu = NSMenu(title: "MuxWing")
    menu.delegate = self
    tray.menu = menu
    port = IconArgument.receive { [weak self] icon in
      MainActor.assumeIsolated {
        self?.reveal()
        self?.channel.invokeMethod("icon", arguments: icon)
      }
    }
  }
  // Rebuild at open time so polling never changes a menu under the pointer.
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    populate(menu, with: trayItems)
  }

  private func populate(_ menu: NSMenu, with items: [[String: Any]]) {
    menu.autoenablesItems = false
    for entry in items {
      guard let title = entry["title"] as? String else {
        menu.addItem(.separator())
        continue
      }
      let command = entry["action"] as? String
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: command == "quit" ? "q" : "")
      if let children = entry["children"] as? [[String: Any]] {
        let submenu = NSMenu(title: title)
        populate(submenu, with: children)
        item.submenu = submenu
      } else if let command {
        item.representedObject = command
        item.target = self
        item.action = #selector(trayAction(_:))
        item.state = entry["checked"] as? Bool == true ? .on : .off
      } else {
        item.isEnabled = false
      }
      menu.addItem(item)
    }
  }

  @objc private func trayAction(_ item: NSMenuItem) {
    guard let command = item.representedObject as? String else { return }
    switch command {
    case "show": reveal()
    case "quit": NSApp.terminate(nil)
    default: channel.invokeMethod("trayAction", arguments: command)
    }
  }

  override func performClose(_ sender: Any?) { channel.invokeMethod("close", arguments: nil) }
  @objc func reveal() {
    if NSApp.isHidden { NSApp.unhide(nil) }
    if isMiniaturized { deminiaturize(nil) }
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }
  override func miniaturize(_ sender: Any?) {
    motion?.settle()
    super.miniaturize(sender)
  }
  @objc private func syncWindowSize(_ notification: Notification) { motion.syncWindowSize() }
  var fitsWindow: Bool { motion.fitsWindow }
  func expand(_ open: Bool, immediate: Bool) async {
    await withCheckedContinuation { continuation in
      pending?.resume()
      pending = continuation
      motion.setExpanded(open, immediate: immediate)
    }
  }
  func requestQuit() -> NSApplication.TerminateReply {
    guard channel != nil else { return .terminateNow }
    guard quitState == .idle else { return .terminateLater }
    let request = UUID()
    quitState = .checking(request)
    channel.invokeMethod("quitStatus", arguments: nil) { [weak self] result in
      self?.finishQuit(request, status: result as? [String: Any])
    }
    // A missing engine reply must not leave AppKit waiting indefinitely.
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      self?.finishQuit(request, status: nil)
    }
    return .terminateLater
  }

  private func finishQuit(_ request: UUID, status: [String: Any]?) {
    guard quitState == .checking(request) else { return }
    // Ignore late replies and timeouts while the user is deciding.
    quitState = .confirming
    let allowed = shouldQuit(status)
    quitState = .idle
    NSApp.reply(toApplicationShouldTerminate: allowed)
  }

  private func shouldQuit(_ status: [String: Any]?) -> Bool {
    guard let busy = status?["busy"] as? String, let dirty = status?["dirty"] as? Bool,
      let dialog = status?["dialog"] as? Bool else {
      return deferQuit("未能确认当前编辑状态。请检查未保存的内容后重试。")
    }
    if !busy.isEmpty {
      return deferQuit(busy + "\n请先完成或取消当前操作，再退出 MuxWing。")
    }
    var warnings: [String] = []
    if dirty { warnings.append("未保存的配置修改将丢失。") }
    if dialog { warnings.append("当前对话框会关闭，未提交的内容将丢失。") }
    if host.pool.servingCount > 0 {
      warnings.append("转接中的窗口将停止响应。仅关闭主窗口可保留连接。")
    }
    if warnings.isEmpty { return true }
    reveal()
    let alert = NSAlert()
    alert.messageText = "退出 MuxWing？"
    alert.informativeText = warnings.joined(separator: "\n")
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "退出").hasDestructiveAction = true
    return alert.runModal() == .alertSecondButtonReturn
  }

  private func deferQuit(_ reason: String) -> Bool {
    reveal()
    let alert = NSAlert()
    alert.messageText = "暂时无法退出 MuxWing"
    alert.informativeText = reason
    alert.addButton(withTitle: "知道了")
    alert.runModal()
    return false
  }
}
