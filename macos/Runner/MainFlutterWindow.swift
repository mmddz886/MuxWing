import Cocoa
import FlutterMacOS

enum PaneSize {
  static let list: CGFloat = 516
  static let panel: CGFloat = 397
  static let fullWidth = list + panel
  static let titleBar: CGFloat = 28
}

class MainFlutterWindow: NSWindow {
  private var channel: FlutterMethodChannel!
  private var tray: NSStatusItem!
  private var port: CFMessagePort?
  private var host: Host!
  private var motion: PanelMotion!
  private var pending: CheckedContinuation<Void, Never>?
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
    styleMask.remove(.resizable)
    styleMask.insert(.fullSizeContentView)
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
      name: "switcher", binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      Task { @MainActor in
        do {
          result(try await self?.host.call(call.method, call.arguments as? [String: Any] ?? [:]))
        } catch {
          result(FlutterError(code: "switcher", message: error.localizedDescription, details: nil))
        }
      }
    }
    tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    tray.button?.image = MenuBarIcon.image()
    tray.button?.toolTip = "MuxWing"
    tray.button?.target = self
    tray.button?.action = #selector(reveal)
    port = IconArgument.receive { [weak self] icon in
      MainActor.assumeIsolated {
        self?.reveal()
        self?.channel.invokeMethod("icon", arguments: icon)
      }
    }
  }
  override func performClose(_ sender: Any?) { channel.invokeMethod("close", arguments: nil) }
  @objc func reveal() {
    if isMiniaturized { deminiaturize(nil) }
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }
  override func miniaturize(_ sender: Any?) {
    motion?.settle()
    super.miniaturize(sender)
  }
  func expand(_ open: Bool, immediate: Bool) async {
    if open && !motion.moving && frame.width == PaneSize.fullWidth { return }
    await withCheckedContinuation { continuation in
      pending?.resume()
      pending = continuation
      motion.setExpanded(open, immediate: immediate)
    }
  }
  func requestQuit() -> NSApplication.TerminateReply {
    guard channel != nil else { return .terminateNow }
    channel.invokeMethod("canQuit", arguments: nil) { [weak self] result in
      let allowed = (result as? Bool == true) && (self?.shouldQuit() ?? true)
      NSApp.reply(toApplicationShouldTerminate: allowed)
    }
    return .terminateLater
  }
  private func shouldQuit() -> Bool {
    guard host != nil, host.pool.servingCount > 0 else { return true }
    let a = NSAlert()
    a.messageText = "退出兼容服务？"
    a.informativeText = "转接中的窗口将停止响应。仅关闭窗口可保留连接。"
    a.addButton(withTitle: "取消")
    a.addButton(withTitle: "退出")
    return a.runModal() == .alertSecondButtonReturn
  }
}
