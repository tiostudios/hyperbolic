import AppKit
import SwiftUI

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
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowsKey }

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

final class NotchHostingView: NSHostingView<AnyView> {
    var visibleScreenRect: (() -> NSRect)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let window, let rect = visibleScreenRect?() else { return nil }
        let inWindow = convert(convert(point, from: superview), to: nil)
        guard rect.contains(window.convertPoint(toScreen: inWindow)) else { return nil }
        return super.hitTest(point)
    }
}
