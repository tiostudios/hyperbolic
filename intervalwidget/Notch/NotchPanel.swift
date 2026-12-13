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
        // Any click while unfolded makes it key, so D / N / Enter work in review.
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowsKey }

    /// No Edit menu in a menu-bar-only app, so route the standard shortcuts to the field editor ourselves.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers,
           let action = ["v": #selector(NSText.paste(_:)), "c": #selector(NSText.copy(_:)),
                         "x": #selector(NSText.cut(_:)), "a": #selector(NSText.selectAll(_:))][key],
           NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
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
