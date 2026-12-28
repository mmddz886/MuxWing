import AppKit

/// A small, single-color version of the two conversations on the app icon.
/// Transparent details let the menu bar show through in both appearances.
enum MenuBarIcon {
    static let size = NSSize(width: 20, height: 18)
    static func image() -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MDCSwitcher"
        return image
    }
    static func draw(in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.setStrokeColor(gray: 0, alpha: 1)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 4, y: 0))
        path.addLine(to: CGPoint(x: 9, y: 0))
        path.addCurve(to: CGPoint(x: 13, y: 4), control1: CGPoint(x: 11.85, y: 0), control2: CGPoint(x: 13, y: 1.25))
        path.addLine(to: CGPoint(x: 13, y: 5))
        path.addCurve(
            to: CGPoint(x: 9, y: 8.75), control1: CGPoint(x: 13, y: 7.65), control2: CGPoint(x: 11.85, y: 8.75))
        path.addLine(to: CGPoint(x: 5.15, y: 8.75))
        path.addCurve(
            to: CGPoint(x: 1.22, y: 10.93), control1: CGPoint(x: 3.85, y: 9.9), control2: CGPoint(x: 2.48, y: 10.81))
        path.addCurve(
            to: CGPoint(x: 0.9, y: 10.40), control1: CGPoint(x: 0.92, y: 10.97), control2: CGPoint(x: 0.69, y: 10.73))
        path.addQuadCurve(to: CGPoint(x: 1.64, y: 8.4), control: CGPoint(x: 1.47, y: 9.5))
        path.addCurve(to: CGPoint(x: 0, y: 5), control1: CGPoint(x: 0.45, y: 7.66), control2: CGPoint(x: 0, y: 6.53))
        path.addLine(to: CGPoint(x: 0, y: 4))
        path.addCurve(to: CGPoint(x: 4, y: 0), control1: CGPoint(x: 0, y: 1.25), control2: CGPoint(x: 1.15, y: 0))
        path.closeSubpath()
        func bubble(_ x: CGFloat, _ y: CGFloat, mirrored: Bool) {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: x, y: y)
            if mirrored { ctx.scaleBy(x: -1, y: 1) }
            if !mirrored {
                ctx.setBlendMode(.clear)
                ctx.setLineWidth(2)
                ctx.addPath(path)
                ctx.strokePath()
            }
            ctx.setBlendMode(.normal)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setBlendMode(.clear)
            ctx.setLineWidth(1.5)
            let center: CGFloat = mirrored ? 5.25 : 4.25
            let tip: CGFloat = mirrored ? 8.45 : 9.5
            ctx.move(to: CGPoint(x: tip - 5.85, y: center))
            ctx.addLine(to: CGPoint(x: tip - 0.12, y: center))
            ctx.move(to: CGPoint(x: tip - 1.85, y: center - 1.85))
            ctx.addLine(to: CGPoint(x: tip, y: center))
            ctx.addLine(to: CGPoint(x: tip - 1.85, y: center + 1.85))
            ctx.strokePath()
        }
        bubble(20, 7, mirrored: true)
        bubble(0, 0, mirrored: false)
        ctx.endTransparencyLayer()
    }
}
