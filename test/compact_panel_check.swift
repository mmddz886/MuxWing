// swiftc -parse-as-library macos/Runner/Core/CompactPanel.swift test/compact_panel_check.swift -o /tmp/PanelFollow
// /tmp/PanelFollow  (interactive macOS desktop, no client or credentials required)
import AppKit

@main @MainActor struct PanelFollow {
  static func main() async throws {
    let app = NSApplication.shared
    if CommandLine.arguments.count == 2 {
      app.setActivationPolicy(.accessory)
      app.finishLaunching()
      let panel = CompactPanel()
      let pid = Int32(CommandLine.arguments[1])!
      panel.show(pid: pid, width: 232, rgba: Data(repeating: 170, count: 232 * 88 * 16))
      while getppid() == pid { try await Task.sleep(nanoseconds: 80_000_000) }
      panel.clear()
      return
    }

    app.setActivationPolicy(.regular)
    app.finishLaunching()
    let host = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 600, height: 380),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    host.title = "悬浮窗连续跟随测试"
    host.animationBehavior = .none
    host.center()
    host.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    let child = Process()
    child.executableURL = Bundle.main.executableURL!
    child.arguments = [String(getpid())]
    try child.run()
    let origin = host.frame.origin
    func sample() -> (NSPoint, Bool)? {
      guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]],
        let i = list.firstIndex(where: {
          $0[kCGWindowOwnerPID as String] as? pid_t == child.processIdentifier
        }),
        let j = list.firstIndex(where: {
          $0[kCGWindowNumber as String] as? Int == host.windowNumber
        }),
        let bounds = list[i][kCGWindowBounds as String] as? [String: Any],
        let box = CGRect(dictionaryRepresentation: bounds as CFDictionary)
      else { return nil }
      return (NSPoint(x: box.minX, y: NSScreen.screens[0].frame.maxY - box.maxY), i < j)
    }
    // A cold launch under load can take longer than the entire drag.
    for _ in 0..<100 {
      if sample()?.1 == true { break }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard sample()?.1 == true else {
      print("Panel did not attach before the move")
      exit(1)
    }
    var positions = Set<Int>()
    var hidden = 0
    var behind = 0
    var errors = [Int]()
    for step in 0..<90 {
      let dx = CGFloat(step * 2)
      if step == 30 { host.orderFrontRegardless() }
      host.setFrame(
        NSRect(
          x: origin.x + dx, y: origin.y + dx / 2,
          width: 600 + dx / 2, height: 410 + dx / 2), display: true)
      try await Task.sleep(nanoseconds: 16_666_667)
      guard let (point, above) = sample() else {
        hidden += 1
        continue
      }
      if !above { behind += 1 }
      positions.insert(Int(point.x))
      errors.append(Int(abs(point.x - host.frame.minX - 14) + abs(point.y - host.frame.minY - 62)))
    }
    try await Task.sleep(nanoseconds: 250_000_000)
    let final = sample()?.0
    let correct = final == NSPoint(x: host.frame.minX + 14, y: host.frame.minY + 62)
    let focus = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
    print(
      "moves=90 positions=\(positions.count) hidden=\(hidden) behind=\(behind) maxError=\(errors.max() ?? -1)pt aligned=\(correct) focus=\(focus)"
    )
    host.orderOut(nil)
    try await Task.sleep(nanoseconds: 200_000_000)
    let onScreen = CGWindowListCopyWindowInfo(.optionOnScreenOnly, 0) as? [[String: Any]]
    let hiddenWithHost =
      onScreen?.contains {
        $0[kCGWindowOwnerPID as String] as? pid_t == child.processIdentifier
      } == false
    print("hidden with host: \(hiddenWithHost)")
    host.makeKeyAndOrderFront(nil)
    try await Task.sleep(nanoseconds: 350_000_000)
    let restored = sample()?.0 == final && sample()?.1 == true
    print("restored with host: \(restored)")
    if positions.count < 55 || hidden > 0 || behind > 0 || !correct || !focus || !hiddenWithHost
      || !restored || (errors.max() ?? 100) > 12
    {
      exit(1)
    }
  }
}
