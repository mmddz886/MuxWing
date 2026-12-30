import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Optional profile parameter. Plain symbol names and single characters are
/// portable. Local images are persisted as small PNGs, without the source path.
enum ProfileIcon {
    static let prefix = "data:image/png;base64,"
    static let symbols = [
        ("book.closed.fill", "小说"), ("hammer.fill", "开发"), ("pencil.line", "写作"), ("sparkles", "灵感"),
        ("bubble.left.and.bubble.right.fill", "聊天"), ("terminal.fill", "终端"), ("doc.text.fill", "文档"), ("globe", "网络"),
        ("paperplane.fill", "发送"), ("bolt.fill", "快速"), ("paintbrush.fill", "创作"), ("star.fill", "收藏"),
    ]
    static let maxFileSize = 12 * 1024 * 1024
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 48
        return cache
    }()
    static func isSymbol(_ s: String) -> Bool {
        guard s.count > 1, s.utf8.count <= 120, s.range(of: "^[a-z0-9.]+$", options: .regularExpression) != nil else {
            return false
        }
        return NSImage(systemSymbolName: s, accessibilityDescription: nil) != nil
    }
    static func normalized(_ raw: String?, allowPath: Bool = true) throws -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix(prefix) {
            guard image(value) != nil else { throw Failure("图标数据无效，请重新选择一张图片。") }
            return value
        }
        if allowPath && value.count > 1 && (value.hasPrefix("/") || value.hasPrefix("~/")) {
            return try local(URL(fileURLWithPath: (value as NSString).expandingTildeInPath))
        }
        if allowPath, value.hasPrefix("file://"), let url = URL(string: value), url.isFileURL { return try local(url) }
        let name = value.hasPrefix("sf:") ? String(value.dropFirst(3)) : value
        guard
            (name.count == 1 && name.utf8.count <= 64 && name.rangeOfCharacter(from: .controlCharacters) == nil)
                || isSymbol(name)
        else { throw Failure("请使用一个字、Emoji、有效的 SF Symbol 名称或本地图片。") }
        return name
    }
    static func local(_ url: URL) throws -> String {
        let failure = Failure("请选择 12 MB 以内的 PNG、JPEG、WebP、HEIC、GIF 或 ICNS 图片。")
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else { throw failure }
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, let size = meta.fileSize, size > 0,
            size <= maxFileSize,
            let source = CGImageSourceCreateWithURL(url as CFURL, nil), let kind = CGImageSourceGetType(source),
            [UTType.png, .jpeg, .webP, .heic, .gif, .icns].contains(where: { $0.identifier == kind as String }),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                ] as CFDictionary),
            let data = NSBitmapImageRep(cgImage: thumbnail).representation(using: .png, properties: [:]),
            data.count < 200_000
        else { throw failure }
        return prefix + data.base64EncodedString()
    }
    static func image(_ value: String) -> NSImage? {
        guard value.hasPrefix(prefix), value.utf8.count < 270_000 else { return nil }
        if let found = cache.object(forKey: value as NSString) { return found }
        guard let data = Data(base64Encoded: String(value.dropFirst(prefix.count))),
            let src = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetType(src) as String? == UTType.png.identifier,
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
            (1...160).contains(w), (1...160).contains(h), let image = NSImage(data: data)
        else { return nil }
        cache.setObject(image, forKey: value as NSString)
        return image
    }
}
