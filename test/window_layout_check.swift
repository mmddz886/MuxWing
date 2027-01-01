// swiftc -parse-as-library macos/Runner/Core/PanelMotion.swift test/window_layout_check.swift -o /tmp/MuxWingWindowLayoutCheck
import AppKit

enum PaneSize {
  static let titleBar: CGFloat = 28
}

@main struct WindowLayoutCheck {
  @MainActor static func main() {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 913, height: 612),
      styleMask: [.titled, .resizable, .fullSizeContentView],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let clip = NSView(frame: NSRect(x: 0, y: 0, width: 913, height: 612))
    let stage = NSView()
    clip.addSubview(stage)
    window.contentView = clip
    var finished: [Bool] = []
    let layout = PanelMotion(window, stage: stage) { finished.append($0) }
    layout.syncWindowSize()
    assert(layout.fitsWindow && !layout.moving)
    assert(stage.frame == NSRect(x: 0, y: 0, width: 913, height: 584))
    let original = window.frame
    for expanded in [true, false, true, false] {
      layout.setExpanded(expanded)
      assert(window.frame == original)
      assert(stage.frame == NSRect(x: 0, y: 0, width: 913, height: 584))
    }
    assert(finished == [true, false, true, false])
    for size in [NSSize(width: 1440, height: 840), NSSize(width: 640, height: 480)] {
      clip.setFrameSize(size)
      layout.syncWindowSize()
      assert(stage.frame.origin == .zero)
      assert(stage.frame.width == size.width)
      assert(stage.frame.height == size.height - 28)
      let before = window.frame
      layout.setExpanded(true, immediate: true)
      layout.setExpanded(false, immediate: true)
      assert(window.frame == before)
    }
    window.close()
    print("Native workspace sizing passed")
  }
}
