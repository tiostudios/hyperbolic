// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
// Panel lifecycle, re-anchoring on screen changes and full-screen hiding follow
// Codenotch's NotchWindowController; hover is a mouse-position poll instead of tracking areas.
import AppKit
import SwiftUI
import Observation

@Observable
final class NotchController {
    var isExpanded = false
    var edge: NotchEdge {
        didSet { UserDefaults.standard.set(edge.rawValue, forKey: "notchEdge"); reposition() }
    }
    /// The user's Show/Hide toggle.
    var isShown = true { didSet { applyVisibility() } }
    private var coveredByFullScreen = false { didSet { applyVisibility() } }

    @ObservationIgnored private let timer: IntervalTimerManager
    @ObservationIgnored private var panel: NotchPanel?
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var insideTicks = 0
    @ObservationIgnored private var outsideTicks = 0
    @ObservationIgnored private var ticks = 0

    init(timer: IntervalTimerManager) {
        self.timer = timer
        edge = NotchEdge(rawValue: UserDefaults.standard.string(forKey: "notchEdge") ?? "") ?? .right
        // App.init runs before NSApplication is fully up.
        DispatchQueue.main.async { [self] in start() }
    }

    private func start() {
        let panel = NotchPanel(contentRect: .zero)
        let host = NotchHostingView(rootView: AnyView(NotchRootView(controller: self, timer: timer)))
        host.sizingOptions = [] // the panel's size is ours, not SwiftUI's ideal size
        host.visibleScreenRect = { [unowned self] in rect(expanded: isExpanded) }
        panel.contentView = host
        self.panel = panel
        reposition()
        applyVisibility()

        let poll = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Default mode only: while a Picker's popup menu is tracking the poll pauses, so it cannot fold the panel under the menu.
        RunLoop.main.add(poll, forMode: .default)
        pollTimer = poll

        let nc = NotificationCenter.default
        monitors.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        })
        monitors.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFullScreen() }
        })
        // A click anywhere outside while the panel holds the keyboard folds it.
        if let click = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isExpanded, !self.rect(expanded: true).contains(NSEvent.mouseLocation) else { return }
                self.setExpanded(false)
            }
        }) { monitors.append(click) }
    }

    // MARK: Geometry

    private var pillSize: CGSize { NotchLayout.pill(for: timer.phase) }

    /// The visible body in screen coordinates: flush with the chosen edge, centred on the panel.
    private func rect(expanded: Bool) -> NSRect {
        guard let f = panel?.frame else { return .zero }
        let s = expanded ? NotchLayout.expanded : pillSize
        let x = edge == .right ? f.maxX - s.width : f.minX
        return NSRect(x: x, y: f.midY - s.height / 2, width: s.width, height: s.height)
    }

    private func reposition() {
        guard let panel, let screen = NSScreen.screens.first else { return }
        let s = NotchLayout.expanded
        let x = edge == .right ? screen.frame.maxX - s.width : screen.frame.minX
        // Centre sits ~62% up the screen (user asked for it higher), never under the menu bar.
        let y = min(screen.frame.minY + screen.frame.height * 0.62 - s.height / 2, screen.visibleFrame.maxY - s.height)
        panel.setFrame(NSRect(x: x, y: y, width: s.width, height: s.height), display: true)
    }

    // MARK: Hover

    private func tick() {
        guard let panel, panel.isVisible else { return }
        ticks += 1
        if ticks % 20 == 0 { updateFullScreen() }

        let zone = isExpanded ? rect(expanded: true).insetBy(dx: -6, dy: -6)
                              : rect(expanded: false).insetBy(dx: -10, dy: -30)
        if zone.contains(NSEvent.mouseLocation) {
            outsideTicks = 0
            insideTicks += 1
            if !isExpanded && insideTicks >= 2 { setExpanded(true) }
        } else {
            insideTicks = 0
            outsideTicks += 1
            // Stay open while a text field has the keyboard.
            if isExpanded && outsideTicks >= 6 && !panel.isKeyWindow { setExpanded(false) }
        }
    }

    private func setExpanded(_ open: Bool) {
        guard open != isExpanded else { return }
        panel?.allowsKey = open
        isExpanded = open
        if !open, let panel, panel.isKeyWindow {
            // Cycle the window so it gives the keyboard back to the app underneath.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    // MARK: Visibility

    private func updateFullScreen() {
        coveredByFullScreen = FullScreenDetector.isFullScreenAppFrontmost(on: NSScreen.screens.first)
    }

    private func applyVisibility() {
        guard let panel else { return }
        if isShown && !coveredByFullScreen {
            panel.orderFrontRegardless()
        } else {
            setExpanded(false)
            panel.orderOut(nil)
        }
    }
}
