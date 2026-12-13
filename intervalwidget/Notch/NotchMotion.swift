// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
import SwiftUI

enum NotchMotion {
    /// Folding open and shut: damped just under the point where it would stop dead.
    static let unfold = Animation.spring(response: 0.62, dampingFraction: 0.72)
    /// Contents arriving after the shape has started opening.
    static let contents = Animation.spring(response: 0.48, dampingFraction: 0.8)
    static let crossfade = Animation.easeInOut(duration: 0.16)

    static func stagger(index: Int) -> Animation {
        contents.delay(min(Double(index) * 0.045, 0.18))
    }

    static func respectingReduceMotion(_ animation: Animation, _ reduce: Bool) -> Animation? {
        reduce ? nil : animation
    }
}

/// pill: vertical bar + time left while a task runs; bubble: the check-in question; open: the full panel.
enum NotchMode { case pill, bubble, open }

enum NotchLayout {
    static let flare: CGFloat = 16
    static let corner: CGFloat = 22
    static let side: CGFloat = 14
    static let contentSize = CGSize(width: 340, height: 430)
    static let bubbleContent = CGSize(width: 340, height: 140)

    private static func body(_ c: CGSize) -> CGSize {
        CGSize(width: c.width + 2 * side, height: c.height + 2 * (flare + 12))
    }

    /// The unfolded body, including the flares that run out along the bezel.
    static var expanded: CGSize { body(contentSize) }

    static func size(_ mode: NotchMode) -> CGSize {
        switch mode {
        case .pill: CGSize(width: 46, height: 136)
        case .bubble: body(bubbleContent)
        case .open: expanded
        }
    }
}

enum NotchTheme {
    static let accent = Color(red: 0.30, green: 0.88, blue: 0.62)
    static let card = Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255)
    static let warn = Color(red: 1, green: 0.70, blue: 0.48)
    static let dim = Color.white.opacity(0.55)
    static let cardStroke = Color.white.opacity(0.10)
}

extension EnvironmentValues {
    @Entry var notchExpanded = true
}

private struct NotchReveal: ViewModifier {
    let index: Int
    @Environment(\.notchExpanded) private var open
    @Environment(\.accessibilityReduceMotion) private var reduce

    func body(content: Content) -> some View {
        content
            .opacity(open ? 1 : 0)
            .offset(y: open || reduce ? 0 : 8)
            .animation(NotchMotion.respectingReduceMotion(open ? NotchMotion.stagger(index: index) : NotchMotion.crossfade, reduce), value: open)
    }
}

extension View {
    /// Fades the view in on a stagger once the notch unfolds.
    func notchReveal(_ index: Int) -> some View { modifier(NotchReveal(index: index)) }
}
