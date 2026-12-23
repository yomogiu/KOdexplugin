import CoreGraphics

// Shared by the Finder icon and the menu bar template. Draw in points, with
// a transparent gap between the mic and page even on a dark menu bar.
enum BookMic {
    static let size = CGSize(width: 24, height: 18)

    static func draw(in c: CGContext, page: CGColor, mic: CGColor,
                     bookOutline: Bool = false, micOutline: Bool = false) {
        c.saveGState()
        c.setLineJoin(.round)
        c.setLineCap(.round)
        c.saveGState()
        c.addRect(CGRect(origin: .zero, size: size))
        c.move(to: CGPoint(x: 18.5, y: 0))
        c.addArc(center: CGPoint(x: 18.5, y: 8), radius: 6, startAngle: -.pi/2, endAngle: -.pi, clockwise: true)
        c.addQuadCurve(to: CGPoint(x: 14.5, y: 10), control: CGPoint(x: 12.5, y: 10))
        c.addLine(to: CGPoint(x: 14.5, y: 11))
        c.addArc(center: CGPoint(x: 18.5, y: 11), radius: 4, startAngle: .pi, endAngle: 0, clockwise: true)
        c.addLine(to: CGPoint(x: 22.5, y: 0))
        c.closePath()
        c.clip(using: .evenOdd)

        c.setFillColor(page)
        c.setStrokeColor(page)
        c.setLineWidth(bookOutline ? 1.4 : 0.85)
        let gutter: CGFloat = bookOutline ? 0 : 0.9
        for side: CGFloat in [-1, 1] {
            c.saveGState()
            c.translateBy(x: 9.5, y: 0)
            c.scaleBy(x: side, y: 1)
            c.move(to: CGPoint(x: gutter, y: 1.9))
            c.addQuadCurve(to: CGPoint(x: 8, y: 3.8), control: CGPoint(x: 3.9, y: 3.9))
            c.addLine(to: CGPoint(x: 8, y: 16.3))
            c.addQuadCurve(to: CGPoint(x: gutter, y: 14.4), control: CGPoint(x: 3.9, y: 16.4))
            c.closePath()
            c.drawPath(using: bookOutline ? .stroke : .fillStroke)
            c.restoreGState()
        }
        c.restoreGState()

        c.setFillColor(mic)
        c.setStrokeColor(mic)
        c.setLineWidth(1.5)
        let inset: CGFloat = micOutline ? 0.65 : 0
        let body = CGRect(x: 16.25, y: 6, width: 4.5, height: 7.5).insetBy(dx: inset, dy: inset)
        c.addPath(CGPath(roundedRect: body, cornerWidth: body.width/2, cornerHeight: body.width/2, transform: nil))
        c.drawPath(using: micOutline ? .stroke : .fill)
        c.move(to: CGPoint(x: 14.5, y: 8))
        c.addArc(center: CGPoint(x: 18.5, y: 8), radius: 4, startAngle: .pi, endAngle: 0, clockwise: false)
        c.move(to: CGPoint(x: 18.5, y: 4))
        c.addLine(to: CGPoint(x: 18.5, y: 1))
        c.move(to: CGPoint(x: 16.5, y: 1))
        c.addLine(to: CGPoint(x: 20.5, y: 1))
        c.strokePath()
        c.restoreGState()
    }
}
