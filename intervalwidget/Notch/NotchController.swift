// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
// Panel lifecycle, re-anchoring on screen changes and full-screen hiding follow
// Codenotch's NotchWindowController; hover is a mouse-position poll instead of tracking areas.
import AppKit
import SwiftUI
import Observation

@Observable
final class NotchController {
    /// Hover-open while a task runs; every other phase is open by itself.
    var hoverOpen = false
    var mode: NotchMode {
        if timer.phase != .running { return .open }
        return hoverOpen ? .open : .pill
    }
    var edge: NotchEdge {
        didSet { UserDefaults.standard.set(edge.rawValue, forKey: "notchEdge"); reposition() }
    }
    /// "follow" (default), "main" or a CGDirectDisplayID.
    var screenPref: String {
        didSet { UserDefaults.standard.set(screenPref, forKey: "notch.screen"); reposition(); updateFullScreen() }
    }
    /// The user's Show/Hide toggle.
    var isShown = true { didSet { applyVisibility() } }
    private var coveredByFullScreen = false { didSet { applyVisibility() } }

    @ObservationIgnored private let timer: IntervalTimerManager
    @ObservationIgnored private let sync: SyncClient
    @ObservationIgnored private var panel: NotchPanel?
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var insideTicks = 0
    @ObservationIgnored private var outsideTicks = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var followID: UInt32?
    @ObservationIgnored private var dwell = ScreenDwell()
    @ObservationIgnored private var lastMode: NotchMode = .open

    init(timer: IntervalTimerManager, sync: SyncClient) {
        self.timer = timer
        self.sync = sync
        edge = NotchEdge(rawValue: UserDefaults.standard.string(forKey: "notchEdge") ?? "") ?? .right
        screenPref = UserDefaults.standard.string(forKey: "notch.screen") ?? ScreenChoice.builtin
        // App.init runs before NSApplication is fully up.
        DispatchQueue.main.async { [self] in start() }
    }

    private func start() {
        let panel = NotchPanel(contentRect: .zero)
        let host = NotchHostingView(rootView: AnyView(NotchRootView(controller: self, timer: timer, sync: sync)))
        host.sizingOptions = [] // the panel's size is ours, not SwiftUI's ideal size
        host.visibleScreenRect = { [unowned self] in rect(mode) }
        panel.contentView = host
        self.panel = panel
        reposition()
        applyVisibility()
        // Opening the app again (Spotlight, Finder, Dock) has no window to show: pop the notch open instead.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reveal() }
        }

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
                guard let self, self.mode != .pill, !self.rect(self.mode).contains(NSEvent.mouseLocation) else { return }
                self.hoverOpen = false
                self.releaseKey()
            }
        }) { monitors.append(click) }
    }

    // MARK: Geometry

    /// The visible body in screen coordinates: flush with the chosen edge, pinned to the panel's top.
    private func rect(_ mode: NotchMode) -> NSRect {
        guard let f = panel?.frame else { return .zero }
        let s = NotchLayout.size(mode)
        let x = edge == .right ? f.maxX - s.width : f.minX
        return NSRect(x: x, y: f.maxY - s.height, width: s.width, height: s.height)
    }

    private static func displayID(_ s: NSScreen) -> UInt32? { (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }

    private func currentScreen() -> NSScreen? {
        let screens = NSScreen.screens
        let builtin = screens.compactMap(Self.displayID).first { CGDisplayIsBuiltin($0) != 0 }
        guard let id = ScreenChoice.pick(pref: screenPref, followID: followID, ids: screens.compactMap(Self.displayID), builtinID: builtin) else { return nil }
        return screens.first { Self.displayID($0) == id }
    }

    /// Follow mode: move once the pointer has stayed on another display. Not while a text field has the keyboard or a mouse button is down (drag, resize).
    private func followMouse(_ panel: NotchPanel) {
        guard screenPref == ScreenChoice.follow else { return }
        let over = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }.flatMap(Self.displayID)
        guard let id = dwell.update(over, now: ProcessInfo.processInfo.systemUptime), id != followID,
              !panel.isKeyWindow, NSEvent.pressedMouseButtons == 0 else { return }
        followID = id
        reposition()
        updateFullScreen()
    }

    private func reposition() {
        guard let panel, let screen = currentScreen() else { return }
        let s = NotchLayout.expanded
        let x = edge == .right ? screen.frame.maxX - s.width : screen.frame.minX
        // Top of the notch sits 80pt under the menu bar (user: near top right, a bit lower).
        let y = screen.visibleFrame.maxY - 80 - s.height
        panel.setFrame(NSRect(x: x, y: y, width: s.width, height: s.height), display: true)
    }

    // MARK: Hover

    private func tick() {
        guard let panel, panel.isVisible else { return }
        ticks += 1
        if ticks % 20 == 0 { updateFullScreen() }
        followMouse(panel)

        let m = mode
        if m != lastMode {
            lastMode = m
            panel.allowsKey = m == .open
            if m != .open { releaseKey() } else { sync.syncIfStale() }
        }
        if timer.phase != .running { hoverOpen = false }

        let zone = m == .pill ? rect(.pill).insetBy(dx: -10, dy: -30) : rect(m).insetBy(dx: -6, dy: -6)
        if zone.contains(NSEvent.mouseLocation) {
            outsideTicks = 0
            insideTicks += 1
            if m == .pill && insideTicks >= 2 { hoverOpen = true }
        } else {
            insideTicks = 0
            outsideTicks += 1
            // Only the running hover-open folds on its own; Start and Review stay put.
            if timer.phase == .running && hoverOpen && outsideTicks >= 6 { hoverOpen = false }
        }
    }

    /// Show and unfold the notch for a few seconds (folds again once the pointer stays away ~4 s).
    func reveal() {
        isShown = true
        coveredByFullScreen = false
        applyVisibility()
        hoverOpen = true
        outsideTicks = -80 // 0.05 s poll: ~4 s grace before the running hover-open folds
    }

    /// Cycle the window so it gives the keyboard back to the app underneath.
    private func releaseKey() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    // MARK: Visibility

    private func updateFullScreen() {
        coveredByFullScreen = FullScreenDetector.isFullScreenAppFrontmost(on: currentScreen())
    }

    private func applyVisibility() {
        guard let panel else { return }
        if isShown && !coveredByFullScreen {
            panel.orderFrontRegardless()
        } else {
            hoverOpen = false
            panel.orderOut(nil)
        }
    }
}
