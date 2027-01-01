import AppKit

/// Keeps the Flutter surface fitted to the native window. The panel method is
/// retained for older callers, but switching workspaces never resizes a window.
@MainActor final class PanelMotion: NSObject {
  private unowned let window: NSWindow
  private unowned let stage: NSView
  private let didFinish: (Bool) -> Void
  let fitsWindow = true
  var onFitChanged: ((Bool) -> Void)?
  var moving: Bool { false }

  init(_ window: NSWindow, stage: NSView, didFinish: @escaping (Bool) -> Void) {
    self.window = window
    self.stage = stage
    self.didFinish = didFinish
  }

  func syncWindowSize() {
    guard let bounds = stage.superview?.bounds else { return }
    let titleBar = window.styleMask.contains(.fullScreen) ? 0 : PaneSize.titleBar
    stage.frame = NSRect(
      x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - titleBar))
  }

  func setExpanded(_ expanded: Bool, immediate: Bool = false) {
    syncWindowSize()
    didFinish(expanded)
  }

  func settle() { syncWindowSize() }
}
