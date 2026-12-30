import AppKit

// Finder draws the two real file icons at (150, 186) and (450, 186).
let width = 600, height = 360
for scale in [1, 2] {
    let image = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    image.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)!
    let bounds = NSRect(x: 0, y: 0, width: width, height: height)
    let blue = NSColor(srgbRed: 0.17, green: 0.35, blue: 0.95, alpha: 1)
    let violet = NSColor(srgbRed: 0.59, green: 0.26, blue: 0.98, alpha: 1)
    NSGradient(colors: [blue.blended(withFraction: 0.92, of: .white)!, .white,
                        violet.blended(withFraction: 0.91, of: .white)!])!
        .draw(in: bounds, angle: -22)

    func centered(_ text: String, y: CGFloat, font: NSFont, color: NSColor) {
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        line.draw(at: NSPoint(x: (bounds.width - line.size().width) / 2, y: y))
    }
    centered("MuxWing", y: 283, font: .systemFont(ofSize: 29, weight: .bold),
             color: NSColor(srgbRed: 0.09, green: 0.12, blue: 0.23, alpha: 1))
    centered("将 MuxWing 拖到右侧的「应用程序」文件夹", y: 253,
             font: .systemFont(ofSize: 14, weight: .medium),
             color: NSColor(srgbRed: 0.31, green: 0.35, blue: 0.46, alpha: 1))

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 265, y: 174))
    arrow.line(to: NSPoint(x: 335, y: 174))
    arrow.move(to: NSPoint(x: 320, y: 189))
    arrow.line(to: NSPoint(x: 335, y: 174))
    arrow.line(to: NSPoint(x: 320, y: 159))
    arrow.lineWidth = 4
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    blue.setStroke()
    arrow.stroke()

    for i in 0..<12 {
        let offset = CGFloat(i) * 5
        let curve = NSBezierPath()
        curve.move(to: NSPoint(x: -5, y: 19 + offset))
        curve.curve(to: NSPoint(x: 605, y: 70 - offset),
                    controlPoint1: NSPoint(x: 214, y: 94 - offset),
                    controlPoint2: NSPoint(x: 400, y: -36 + offset))
        blue.blended(withFraction: CGFloat(i) / 11, of: violet)!.withAlphaComponent(0.13).setStroke()
        curve.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    let name = scale == 1 ? "background.png" : "background@2x.png"
    try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "build/" + name))
}
