import AppKit
import QuartzCore

/// One non-activating panel follows only the verified, foreground API process.
/// Window geometry requires neither accessibility control nor reading window titles.
@MainActor final class CompactPanel: NSPanel {
  private let viewImage = NSImageView()
  private var watch: Timer?
  private var link: CADisplayLink?
  private var windowID = kCGNullWindowID
  private var nextScan: CFTimeInterval = 0
  private var lastMotion: CFTimeInterval = 0
  private var lastTick: CFTimeInterval = 0
  private var buttonDown = false
  private var target: pid_t = 0
  private var host: NSRect?
  private var anchor: NSPoint?
  private var drag: NSPoint?
  private let positionKey = "compactPanelAnchor"
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    animationBehavior = .none
    hidesOnDeactivate = false
    // The client can raise its own window on mouse-down without changing focus.
    level = .floating
    isReleasedWhenClosed = false
    collectionBehavior = [.transient, .fullScreenAuxiliary, .ignoresCycle]
    contentView = viewImage
    viewImage.imageScaling = .scaleAxesIndependently
    viewImage.toolTip = "拖动调整位置，右击恢复默认位置"
    if let pair = UserDefaults.standard.array(forKey: positionKey) as? [Double], pair.count == 2 {
      anchor = NSPoint(x: pair[0], y: pair[1])
    }
  }

  func clear() {
    watch?.invalidate()
    watch = nil
    target = 0
    detach()
  }
  private func detach() {
    link?.invalidate()
    link = nil
    windowID = kCGNullWindowID
    buttonDown = false
    host = nil
    drag = nil
    if isVisible { orderOut(nil) }
  }
  func show(pid: pid_t, width: Int, rgba: Data) {
    guard (100...672).contains(width), [58, 88].contains(rgba.count / (width * 16)),
      rgba.count % (width * 16) == 0, let provider = CGDataProvider(data: rgba as CFData),
      let cg = CGImage(
        width: width * 2, height: rgba.count / (width * 8), bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 8, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else {
      clear()
      return
    }
    if target != pid {
      detach()
      nextScan = 0
    }
    target = pid
    let size = NSSize(width: width, height: cg.height / 2)
    viewImage.image = NSImage(cgImage: cg, size: size)
    setContentSize(size)
    follow()
    if watch == nil {
      // Also covers sleeping displays and windows that stop receiving display ticks.
      let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.link == nil || CACurrentMediaTime() - self.lastTick > 0.025
          else { return }
          self.follow()
        }
      }
      RunLoop.main.add(t, forMode: .common)
      watch = t
    }
  }
  @objc private func tick(_ display: CADisplayLink) {
    guard display === link else { return }
    lastTick = CACurrentMediaTime()
    follow()
  }
  // Query just the attached window while dragging. Refresh the front window
  // on a new click and periodically to catch keyboard-driven window switches.
  private func bounds(at now: CFTimeInterval) -> CGRect? {
    if windowID == kCGNullWindowID && now < nextScan { return nil }
    let scan = now >= nextScan
    let options: CGWindowListOption =
      scan
      ? [.optionOnScreenOnly, .excludeDesktopElements] : .optionIncludingWindow
    guard
      let list = CGWindowListCopyWindowInfo(
        options, scan ? kCGNullWindowID : windowID) as? [[String: Any]]
    else { return nil }
    if scan { nextScan = now + 0.25 }
    for entry in list {
      guard entry[kCGWindowOwnerPID as String] as? pid_t == target,
        entry[kCGWindowLayer as String] as? Int == 0,
        entry[kCGWindowIsOnscreen as String] as? Bool == true,
        let number = entry[kCGWindowNumber as String] as? CGWindowID,
        let bounds = entry[kCGWindowBounds as String] as? [String: Any],
        let box = CGRect(dictionaryRepresentation: bounds as CFDictionary),
        box.width >= max(380, frame.width + 28), box.height >= 240
      else { continue }
      windowID = number
      return box
    }
    nextScan = now + 0.1
    return nil
  }
  private func follow() {
    let now = CACurrentMediaTime()
    let down = NSEvent.pressedMouseButtons & 1 != 0
    if down && !buttonDown { nextScan = 0 }
    buttonDown = down
    guard target > 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
      let screen = NSScreen.screens.first, let box = bounds(at: now)
    else {
      detach()
      return
    }
    let area = NSRect(
      x: box.minX, y: screen.frame.maxY - box.maxY, width: box.width, height: box.height)
    if down || (host != nil && host != area) {
      lastMotion = now
      if link == nil {
        let display = displayLink(target: self, selector: #selector(tick(_:)))
        link = display
        display.add(to: .main, forMode: .common)
      }
    } else if now - lastMotion > 0.15 {
      link?.invalidate()
      link = nil
    }
    host = area
    if drag != nil && down { return }
    drag = nil
    let dx = area.width - frame.width
    let dy = area.height - frame.height
    let point = NSPoint(
      x: area.minX + (anchor.map { $0.x * dx } ?? 14),
      y: area.minY + (anchor.map { $0.y * dy } ?? 62))
    if frame.origin != point { setFrameOrigin(point) }
    if !isVisible { orderFrontRegardless() }
  }
  override func sendEvent(_ event: NSEvent) {
    guard let host else { return }
    let mouse = NSEvent.mouseLocation
    let dx = max(1, host.width - frame.width)
    let dy = max(1, host.height - frame.height)
    switch event.type {
    case .leftMouseDown: drag = NSPoint(x: mouse.x - frame.minX, y: mouse.y - frame.minY)
    case .leftMouseDragged:
      guard let drag else { return }
      let x = min(dx, max(0, mouse.x - drag.x - host.minX))
      let y = min(dy, max(0, mouse.y - drag.y - host.minY))
      anchor = NSPoint(x: x / dx, y: y / dy)
      setFrameOrigin(NSPoint(x: host.minX + x, y: host.minY + y))
    case .leftMouseUp:
      drag = nil
      if let anchor { UserDefaults.standard.set([anchor.x, anchor.y], forKey: positionKey) }
    case .rightMouseDown:
      anchor = nil
      drag = nil
      UserDefaults.standard.removeObject(forKey: positionKey)
      follow()
    default: super.sendEvent(event)
    }
  }
}
