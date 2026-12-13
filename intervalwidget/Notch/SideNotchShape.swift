// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
// Same idea as Codenotch's SideNotchShape (a body welded to the bezel with inverse
// rounded flares at both ends), rewritten as a compact path without its hardware-notch cases.
import SwiftUI

enum NotchEdge: String { case left, right }

/// Drawn for the right edge (bezel at `maxX`) and mirrored for the left.
/// Its size is animated by the frame it is drawn into, so the spring reshapes the curves too.
struct SideNotchShape: Shape {
    var edge: NotchEdge
    var flare: CGFloat = NotchLayout.flare
    var corner: CGFloat = NotchLayout.corner

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let f = max(0, min(flare, w / 2, h / 2))
        let r = max(0, min(corner, w - f, (h - 2 * f) / 2))
        let k: CGFloat = 0.5523 // cubic handle that traces a circular arc
        var p = Path()
        p.move(to: CGPoint(x: w, y: 0))
        p.addCurve(to: CGPoint(x: w - f, y: f),
                   control1: CGPoint(x: w, y: f * k), control2: CGPoint(x: w - f + f * k, y: f))
        p.addLine(to: CGPoint(x: r, y: f))
        p.addCurve(to: CGPoint(x: 0, y: f + r),
                   control1: CGPoint(x: r - r * k, y: f), control2: CGPoint(x: 0, y: f + r - r * k))
        p.addLine(to: CGPoint(x: 0, y: h - f - r))
        p.addCurve(to: CGPoint(x: r, y: h - f),
                   control1: CGPoint(x: 0, y: h - f - r + r * k), control2: CGPoint(x: r - r * k, y: h - f))
        p.addLine(to: CGPoint(x: w - f, y: h - f))
        p.addCurve(to: CGPoint(x: w, y: h),
                   control1: CGPoint(x: w - f + f * k, y: h - f), control2: CGPoint(x: w, y: h - f * k))
        p.closeSubpath()
        if edge == .left { p = p.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)) }
        return p.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }
}
