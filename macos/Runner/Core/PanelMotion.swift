import AppKit
import QuartzCore

/// Only the AppKit clip rectangle moves. Both panes are laid out at their final
/// size from the beginning, including while a close is reversed by another open.
@MainActor final class PanelMotion: NSObject {
  private unowned let window: NSWindow
  private unowned let stage: NSView
  private let didFinish: (Bool) -> Void
  private var link: CADisplayLink?
  private var anchor: CGFloat?
  private var start = CGRect.zero, goal = CGRect.zero
  private var startOffset: CGFloat = 0, goalOffset: CGFloat = 0
  private var lastTick: CFTimeInterval = 0, elapsed: CFTimeInterval = 0,
    duration: CFTimeInterval = 0
  private var lastDisplayEvent: CFTimeInterval = 0
  private var expanding = false
  private var applyingFrame = false
  private(set) var fitsWindow = false
  var onFitChanged: ((Bool) -> Void)?
  private var generation = 0
  var moving: Bool { link != nil }
  private let trace =
    CommandLine.arguments.contains("--preview") && CommandLine.arguments.contains("--trace-motion")
  private var samples: [(CFTimeInterval, CGFloat, CGFloat)] = []
  init(_ window: NSWindow, stage: NSView, didFinish: @escaping (Bool) -> Void) {
    self.window = window
    self.stage = stage
    self.didFinish = didFinish
  }
  // AppKit owns the frame during user resizing, tiling and full screen. Only
  // the original compact window needs the extra, clipped drawer surface.
  func syncWindowSize() {
    guard !applyingFrame, let bounds = stage.superview?.bounds else { return }
    let interrupted = moving
    if interrupted {
      link?.invalidate()
      link = nil
      generation += 1
    }
    let automaticWidth = expanding ? goal.width : PaneSize.list
    let fit = window.styleMask.contains(.fullScreen) || bounds.width != automaticWidth
      || (expanding && anchor == nil)
    // Keep the compact-window anchor across zoom/full screen if the same
    // drawer is still open when AppKit restores its original frame.
    if !expanding { anchor = nil }
    if fitsWindow != fit {
      fitsWindow = fit
      onFitChanged?(fit)
    }
    let width = fit ? bounds.width : PaneSize.fullWidth
    let x = fit || !expanding ? 0 : bounds.width - width
    let top = window.styleMask.contains(.fullScreen) ? 0 : PaneSize.titleBar
    stage.frame = NSRect(x: x, y: 0, width: width, height: max(0, bounds.height - top))
    if interrupted { didFinish(expanding) }
  }
  func setExpanded(_ expanded: Bool, immediate: Bool = false) {
    if fitsWindow || window.styleMask.contains(.fullScreen) {
      expanding = expanded
      syncWindowSize()
      didFinish(expanded)
      return
    }
    if !moving && expanded == expanding {
      didFinish(expanded)
      return
    }
    if moving && expanded == expanding && !immediate { return }
    let interrupted = moving
    link?.invalidate()
    link = nil
    generation += 1
    let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    start = window.frame
    goal = start
    startOffset = stage.frame.origin.x
    if expanded && !interrupted && start.width <= PaneSize.list { anchor = start.minX }
    if !expanded && !interrupted, let x = anchor {
      // Respect any user drag made while the drawer was open.
      let expected = max(screen.minX, min(x, screen.maxX - start.width))
      if abs(expected - start.minX) > 1 { anchor = start.minX }
    }
    expanding = expanded
    goal.size.width =
      expanded ? min(PaneSize.fullWidth, max(PaneSize.list, screen.width)) : PaneSize.list
    goal.origin.x = max(screen.minX, min(anchor ?? start.minX, screen.maxX - goal.width))
    goalOffset = expanded ? goal.width - PaneSize.fullWidth : 0
    if trace { samples = [(CACurrentMediaTime(), start.width, stage.frame.width)] }
    if immediate || !window.isVisible || window.isMiniaturized
      || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || start == goal
    {
      finish()
      return
    }
    let distance = abs(goal.width - start.width) / PaneSize.panel
    duration = max(0.085, (expanded ? 0.255 : 0.205) * sqrt(distance))
    lastTick = 0
    elapsed = 0
    let display = window.displayLink(target: self, selector: #selector(tick(_:)))
    link = display
    display.add(to: .main, forMode: .common)
    lastDisplayEvent = CACurrentMediaTime()
    watchDisplay(generation)
  }
  // A fully covered window or a sleeping screen may have no display ticks.
  // If they stop, advance the same animation on the main queue. A late
  // callback from an older direction must never resize the current window.
  private func watchDisplay(_ token: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
      guard let self, self.generation == token, self.moving else { return }
      if CACurrentMediaTime() - self.lastDisplayEvent > 0.040 {
        self.link?.isPaused = true
        self.fallback(token)
      } else {
        self.watchDisplay(token)
      }
    }
  }
  private func fallback(_ token: Int) {
    guard generation == token, moving else { return }
    advance(1.0 / 60)
    if moving {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
        self?.fallback(token)
      }
    }
  }
  @objc private func tick(_ display: CADisplayLink) {
    guard display === link, !display.isPaused else { return }
    lastDisplayEvent = CACurrentMediaTime()
    if lastTick == 0 { lastTick = display.timestamp }
    let step = max(0, display.targetTimestamp - lastTick)
    lastTick = display.targetTimestamp
    advance(min(step, max(1.0 / 60.0, display.duration * 1.25)))
  }
  private func advance(_ step: CFTimeInterval) {
    elapsed += step
    let t = min(1, elapsed / duration)
    if t >= 1 {
      finish()
      return
    }
    let u = 1 - t
    let progress = 1 - u * u * u * (1 + 3 * t)
    // Interpolate both edges directly so a pinned right edge never wobbles
    // by a pixel from rounding the origin and width separately.
    func position(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
    let left = position(start.minX, goal.minX)
    let right = position(start.maxX, goal.maxX)
    var rect = start
    rect.origin.x = left
    rect.size.width = right - left
    convey(rect, offset: position(startOffset, goalOffset))
  }
  private func convey(_ rect: CGRect, offset: CGFloat) {
    if stage.frame.origin.x != offset { stage.setFrameOrigin(NSPoint(x: offset, y: 0)) }
    if window.frame != rect {
      applyingFrame = true
      window.setFrame(rect, display: true, animate: false)
      applyingFrame = false
    }
    if trace { samples.append((CACurrentMediaTime(), window.frame.width, stage.frame.width)) }
  }
  private func finish() {
    link?.invalidate()
    link = nil
    convey(goal, offset: goalOffset)
    if !expanding { anchor = nil }
    if trace {
      let steps = zip(samples, samples.dropFirst()).map { $1.0 - $0.0 }
      NSLog(
        "motion ms=%d maxGap=%d stage=%@ widths=%@", Int(steps.reduce(0, +) * 1000),
        Int((steps.max() ?? 0) * 1000), String(describing: Set(samples.map { Int($0.2) })),
        String(describing: samples.map { Int($0.1) }))
    }
    didFinish(expanding)
  }
  func settle() { if moving { finish() } }
}
