// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
import AppKit
import SwiftUI

/// Borderless, non-activating panel floating over everything, including full-screen Spaces.
/// Unlike Codenotch's, it may become key while unfolded: a panel that can never be key cannot
/// take text input. `.nonactivatingPanel` keeps the app that was in front frontmost anyway.
final class NotchPanel: NSPanel {
    var allowsKey = false

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true // only a click into a text field makes it key
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// The panel is much bigger than the collapsed pill; everything outside the visible
/// body must pass clicks through to whatever is underneath.
final class NotchHostingView: NSHostingView<AnyView> {
    /// The visible body, in screen coordinates.
    var visibleScreenRect: (() -> NSRect)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let window, let rect = visibleScreenRect?() else { return nil }
        let inWindow = convert(convert(point, from: superview), to: nil)
        guard rect.contains(window.convertPoint(toScreen: inWindow)) else { return nil }
        return super.hitTest(point)
    }
}
