import AppKit

/// Monochrome wings with open feather gaps for the light and dark menu bar.
enum MenuBarIcon {
    static let size = NSSize(width: 20, height: 18)
    static func image() -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "MuxWing"
        return image
    }

    static func draw(in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setFillColor(gray: 0, alpha: 1)

        let wing = CGMutablePath()
        wing.move(to: CGPoint(x: 0.95, y: 2))
        wing.addCurve(to: CGPoint(x: 10, y: 10.9), control1: CGPoint(x: 3.6, y: 5.7), control2: CGPoint(x: 8.1, y: 5.1))
        wing.addLine(to: CGPoint(x: 10, y: 13.4))
        wing.addCurve(to: CGPoint(x: 2, y: 15.9), control1: CGPoint(x: 7.1, y: 10.6), control2: CGPoint(x: 5.9, y: 15.2))
        wing.addQuadCurve(to: CGPoint(x: 6.7, y: 11.9), control: CGPoint(x: 2.5, y: 12))
        wing.addCurve(to: CGPoint(x: 0.3, y: 8), control1: CGPoint(x: 3, y: 11.5), control2: CGPoint(x: 0.8, y: 12.2))
        wing.addQuadCurve(to: CGPoint(x: 7.7, y: 10.8), control: CGPoint(x: 2.1, y: 9.5))
        wing.addCurve(to: CGPoint(x: 0.95, y: 2), control1: CGPoint(x: 5, y: 8.4), control2: CGPoint(x: -1.7, y: 9.5))
        wing.closeSubpath()
        ctx.addPath(wing)
        ctx.translateBy(x: size.width, y: 0)
        ctx.scaleBy(x: -1, y: 1)
        ctx.addPath(wing)
        ctx.fillPath()
    }
}
