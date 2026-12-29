import AppKit
import CryptoKit
import Darwin

extension Profile {
  // Keep the window's identity even when another provider is used for this conversation.
  var dockIconID: String? {
    guard let icon else { return isXingchi ? "xingchi" : nil }
    return Data(SHA256.hash(data: Data(icon.utf8))).base64EncodedString()
  }
}

@MainActor struct DockClient {
  static let shared = DockClient(
    cache: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("com.bike.chatgptSwitcher/DockClients.noindex", isDirectory: true))
  let cache: URL

  // The combined desktop app may declare the ChatGPT knot as its bundle
  // icon. Read the Codex artwork from the exact installation we launch.
  static func codexIcon(in source: URL) -> NSImage? {
    let file = source.appendingPathComponent("Contents/Resources/icon-codex-light.png")
    guard let icon = NSImage(contentsOf: file), icon.isValid else { return nil }
    return icon
  }

  static func image(for owner: Profile) -> NSImage? {
    guard let value = owner.icon else {
      guard owner.isXingchi, let frameworks = Bundle.main.privateFrameworksURL else { return nil }
      return NSImage(
        contentsOf: frameworks.appendingPathComponent(
          "App.framework/Resources/flutter_assets/assets/xingchi.png"))
    }
    let size = NSSize(width: 512, height: 512)
    let result = NSImage(size: size)
    let rect = NSRect(x: 50, y: 50, width: 412, height: 412)
    let path = NSBezierPath(roundedRect: rect, xRadius: 94, yRadius: 94)
    result.lockFocus()
    defer { result.unlockFocus() }
    path.addClip()
    if let photo = ProfileIcon.image(value) {
      let side = min(photo.size.width, photo.size.height)
      let crop = NSRect(
        x: (photo.size.width - side) / 2, y: (photo.size.height - side) / 2, width: side,
        height: side)
      NSGraphicsContext.current?.imageInterpolation = .high
      photo.draw(in: rect, from: crop, operation: .sourceOver, fraction: 1)
    } else {
      let palette: [UInt32] = [0x5856d6, 0x27a8ad, 0xaf52de, 0xff9500, 0xff2d55, 0x32ade6]
      let rgb = palette[Int(owner.id.uuid.0) % palette.count]
      let tint = NSColor(
        srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
        blue: CGFloat(rgb & 255) / 255, alpha: 1)
      NSColor.white.setFill()
      path.fill()
      tint.withAlphaComponent(0.13).setFill()
      path.fill()
      if let symbol = NSImage(systemSymbolName: value, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(paletteColors: [tint]))
      {
        let factor: CGFloat = 218 / max(symbol.size.width, symbol.size.height)
        let w = symbol.size.width * factor
        let h = symbol.size.height * factor
        symbol.draw(in: NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
      } else if value.count == 1 {
        let text = NSAttributedString(
          string: value,
          attributes: [
            .font: NSFont.systemFont(ofSize: 200, weight: .semibold), .foregroundColor: tint,
          ])
        text.draw(
          at: NSPoint(x: rect.midX - text.size().width / 2, y: rect.midY - text.size().height / 2))
      } else {
        return nil
      }
    }
    return result
  }

  // Finder custom icons are per bundle path. Never write to the installed app or
  // reuse a cached executable with a key. clonefile fails instead of copying GBs.
  func prepare(_ source: URL, owner: Profile) async -> URL {
    let custom = owner.icon != nil || owner.isXingchi
    guard let icon = custom ? Self.image(for: owner) : Self.codexIcon(in: source) else {
      return source
    }
    let root = cache
    let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let copy = directory.appendingPathComponent(source.lastPathComponent, isDirectory: true)
    let cloned = await Task.detached(priority: .userInitiated) {
      let fm = FileManager.default
      do {
        try fm.createDirectory(
          at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
          return false
        }
        try fm.createDirectory(
          at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      } catch { return false }
      guard clonefile(source.path, copy.path, 0) == 0 else {
        try? fm.removeItem(at: directory)
        return false
      }
      return true
    }.value
    guard cloned else { return source }
    guard NSWorkspace.shared.setIcon(icon, forFile: copy.path, options: []) else {
      discard(directory)
      return source
    }
    return copy
  }

  // Only remove our own UUID staging directories after the last instance exits.
  func discard(_ dir: URL) {
    guard
      dir.deletingLastPathComponent().standardizedFileURL.path == cache.standardizedFileURL.path,
      UUID(uuidString: dir.lastPathComponent) != nil,
      (try? cache.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
      (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
      !NSWorkspace.shared.runningApplications.contains(where: {
        !$0.isTerminated
          && $0.bundleURL?.deletingLastPathComponent().standardizedFileURL.path
            == dir.standardizedFileURL.path
      })
    else { return }
    Task.detached(priority: .utility) {
      let fm = FileManager.default
      guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
        items.count == 1, let app = items.first, app.pathExtension == "app"
      else { return }
      try? fm.removeItem(at: app)
      _ = rmdir(dir.path)
    }
  }

  // On relaunch the switcher may have outlived a previous client, or vice versa.
  func restore() {
    if let dirs = try? FileManager.default.contentsOfDirectory(
      at: cache, includingPropertiesForKeys: nil)
    {
      for dir in dirs { discard(dir) }
    }
    _ = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
    ) { note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
        let url = app.bundleURL
      else { return }
      Task { @MainActor in discard(url.deletingLastPathComponent()) }
    }
  }
}
