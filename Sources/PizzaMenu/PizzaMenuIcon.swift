// SPDX-License-Identifier: MPL-2.0
import AppKit

@MainActor enum PizzaMenuIcon {
    static let normal = make(warning: false)
    static let warning = make(warning: true)

    private static func make(warning: Bool) -> NSImage {
        // Draw in points so a Retina menu bar keeps the thin edge of the crust.
        let image = NSImage(size: NSSize(width: 19, height: 16), flipped: true) { _ in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            c.saveGState()
            defer { c.restoreGState() }
            let ink = warning
                ? CGColor(srgbRed: 1, green: 214.0/255, blue: 10.0/255, alpha: 1)
                : CGColor(gray: 0, alpha: 1)
            c.setStrokeColor(ink)
            c.setFillColor(ink)
            c.setLineJoin(.round)
            c.setLineCap(.round)
            c.setLineWidth(1.15)
            let tip = CGPoint(x: 0.95, y: 14.95)
            let left = CGPoint(x: 8.65, y: 3.55)
            let right = CGPoint(x: 16.65, y: 9.25)
            c.move(to: tip)
            c.addLine(to: left)
            c.addCurve(to: right, control1: CGPoint(x: 11.65, y: 3.68),
                       control2: CGPoint(x: 15.52, y: 6.3))
            c.closePath()
            c.strokePath()

            c.move(to: left)
            c.addCurve(to: CGPoint(x: 11.1, y: 1.15), control1: CGPoint(x: 7.98, y: 1.72),
                       control2: CGPoint(x: 9.04, y: 0.82))
            c.addCurve(to: CGPoint(x: 18.05, y: 7.2), control1: CGPoint(x: 14.32, y: 1.68),
                       control2: CGPoint(x: 17.77, y: 4.7))
            c.addQuadCurve(to: right, control: CGPoint(x: 18.25, y: 8.95))
            c.strokePath()

            // Both edges meet at the same straight, southwest-facing point.
            c.setLineWidth(0.68)
            c.move(to: tip)
            c.addLine(to: CGPoint(x: 15.6, y: 10.9))
            c.addQuadCurve(to: right, control: CGPoint(x: 16.55, y: 10.62))
            c.strokePath()
            for (x, y) in [(9.5, 6.54), (12.75, 8.42), (7.45, 9.8)] {
                c.fillEllipse(in: CGRect(x: x - 1.05, y: y - 1.05, width: 2.1, height: 2.1))
            }
            return true
        }
        image.isTemplate = !warning
        return image
    }
}
