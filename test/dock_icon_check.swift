// From muxwing on macOS, compile with the non-UI core files.
// swiftc -parse-as-library $(find macos/Runner/Core -name '*.swift' ! -name PanelMotion.swift) test/dock_icon_check.swift -o /tmp/DockCheck
// /tmp/DockCheck
import AppKit

@main @MainActor struct DockCheck {
  static func pixels(_ image: NSImage?) -> Data {
    let size = NSSize(width: 64, height: 64)
    let sample = NSImage(size: size)
    sample.lockFocus()
    image!.draw(in: NSRect(origin: .zero, size: size))
    sample.unlockFocus()
    return NSBitmapImageRep(data: sample.tiffRepresentation!)!.representation(
      using: .png, properties: [:])!
  }
  static func start(_ url: URL) async throws -> NSRunningApplication {
    let c = NSWorkspace.OpenConfiguration()
    c.activates = false
    c.addsToRecentItems = false
    c.createsNewApplicationInstance = true
    return try await NSWorkspace.shared.openApplication(at: url, configuration: c)
  }
  static func main() async throws {
    let app = NSApplication.shared
    if Bundle.main.bundleIdentifier == "com.bike.switcher.dockfixture" {
      app.setActivationPolicy(.regular)
      app.finishLaunching()
      app.applicationIconImage = nil
      try await Task.sleep(nanoseconds: 4_000_000_000)
      return
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
      "dock-test-" + UUID().uuidString)
    let source = root.appendingPathComponent("Fixture.app")
    let binaries = source.appendingPathComponent("Contents/MacOS")
    try fm.createDirectory(at: binaries, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try fm.copyItem(at: Bundle.main.executableURL!, to: binaries.appendingPathComponent("Fixture"))
    let info = [
      "CFBundleName": "Fixture", "CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture",
      "CFBundleVersion": "1", "CFBundleIdentifier": "com.bike.switcher.dockfixture",
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: source.appendingPathComponent("Contents/Info.plist"))
    let client = DockClient(cache: root.appendingPathComponent("cache", isDirectory: true))
    client.restore()
    let original = pixels(NSWorkspace.shared.icon(forFile: source.path))
    let provider = Profile(name: "测试", endpoint: "https://example.invalid/v1")
    var owner = Profile(name: "日常")
    let plain = await client.prepare(source, owner: owner)
    precondition(plain == source)
    // A shared window has no profile icon. Prefer the Codex artwork inside
    // the client, even when the bundle declares a different default icon.
    let resources = source.appendingPathComponent("Contents/Resources")
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    let artwork = resources.appendingPathComponent("icon-codex-light.png")
    try fm.copyItem(at: URL(fileURLWithPath: "assets/switcher.png"), to: artwork)
    let shared = await client.prepare(source, owner: Profile(name: "MuxWing"))
    guard shared != source else {
      print("FAIL: shared window ignored the client's Codex artwork")
      exit(1)
    }
    let sharedIcon = pixels(NSWorkspace.shared.icon(forFile: shared.path))
    precondition(sharedIcon != original)
    client.discard(shared.deletingLastPathComponent())
    let record = LaunchRecord(
      pid: 1, timestamp: 0, profile: provider.id, revision: provider.revision, responses: true,
      endpoint: provider.endpoint, name: provider.name)
    let legacy = try JSONDecoder().decode(LaunchRecord.self, from: JSONEncoder().encode(record))
    precondition(legacy.matches(provider, owner: owner))
    var variants = Set<Data>()
    for value in ["星", "🌟", "star.fill"] {
      owner.icon = value
      variants.insert(pixels(DockClient.image(for: owner)))
    }
    precondition(variants.count == 3)
    let first = await client.prepare(source, owner: owner)
    var launched = record
    launched.dockIconID = owner.dockIconID
    precondition(launched.matches(provider, owner: owner))
    owner.icon = try ProfileIcon.local(artwork)
    precondition(
      !legacy.matches(provider, owner: owner) && !launched.matches(provider, owner: owner))
    let second = await client.prepare(source, owner: owner)
    precondition(first != source && second != source && second != first)
    let a = try await start(first)
    let b = try await start(second)
    try await Task.sleep(nanoseconds: 650_000_000)
    precondition(a.processIdentifier != b.processIdentifier && !a.isTerminated && !b.isTerminated)
    precondition(
      a.bundleURL?.standardizedFileURL.path == first.standardizedFileURL.path
        && b.bundleURL?.standardizedFileURL.path == second.standardizedFileURL.path,
      "expected \(first.path), got \(String(describing: a.bundleURL?.path))")
    let x = pixels(a.icon)
    let y = pixels(b.icon)
    precondition(x != y && x != original && y != original && x != sharedIcon && y != sharedIcon)
    precondition(x == pixels(NSWorkspace.shared.icon(forFile: first.path)))
    precondition(y == pixels(NSWorkspace.shared.icon(forFile: second.path)))
    precondition(original == pixels(NSWorkspace.shared.icon(forFile: source.path)))
    client.discard(first.deletingLastPathComponent())
    try await Task.sleep(nanoseconds: 200_000_000)
    precondition(fm.fileExists(atPath: first.path))
    print("PASS: same bundle ID, two live app icons, original unchanged, stale and old records")
    for _ in 0..<90 where fm.fileExists(atPath: first.path) || fm.fileExists(atPath: second.path) {
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    precondition(!fm.fileExists(atPath: first.path) && !fm.fileExists(atPath: second.path))
    print("PASS: temporary copies removed on exit")
  }
}
