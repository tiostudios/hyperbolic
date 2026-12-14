import AppKit
import CoreGraphics

enum FullScreenDetector {
    static func isFullScreen(
        screenBounds: CGRect,
        frontmostPID: pid_t,
        windows: [(pid: pid_t, layer: Int, bounds: CGRect)],
        safeAreaTopInset: CGFloat = 0,
        menuBarVisible: Bool = false
    ) -> Bool {
        guard !menuBarVisible else { return false }
        for window in windows {
            guard window.pid == frontmostPID, window.layer == 0 else { continue }
            let b = window.bounds
            guard abs(b.origin.x - screenBounds.origin.x) <= 4,
                  abs(b.width - screenBounds.width) <= 4 else { continue }

            if abs(b.origin.y - screenBounds.origin.y) <= 4 && abs(b.height - screenBounds.height) <= 4 {
                return true
            }

            let maxTopInset = max(safeAreaTopInset, 40.0) + 4.0
            let reachesBottom = abs(b.maxY - screenBounds.maxY) <= 4
            let startsNearTop = b.origin.y >= screenBounds.origin.y - 4
                && b.origin.y <= screenBounds.origin.y + maxTopInset
            let occupiesMainArea = b.height >= screenBounds.height - (maxTopInset + 10)
            if reachesBottom && startsNearTop && occupiesMainArea { return true }
        }
        return false
    }

    static func isFullScreenAppFrontmost(on screen: NSScreen?) -> Bool {
        guard let screen = screen ?? NSScreen.main,
              let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.bundleIdentifier != Bundle.main.bundleIdentifier else { return false }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let cgBounds = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                              width: screen.frame.width, height: screen.frame.height)
        return isFullScreen(screenBounds: cgBounds, frontmostPID: frontApp.processIdentifier,
                            windows: extractWindows(), safeAreaTopInset: screen.safeAreaInsets.top,
                            menuBarVisible: isMenuBarVisible(on: cgBounds))
    }

    static func isMenuBarVisible(on screenBounds: CGRect) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let topEdge = CGRect(x: screenBounds.minX, y: screenBounds.minY, width: screenBounds.width, height: 1)
        return list.contains { info in
            guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.mainMenuWindow)),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return false }
            return bounds.intersects(topEdge)
        }
    }

    static func extractWindows() -> [(pid: pid_t, layer: Int, bounds: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary) else { return nil }
            return (pid, layer, bounds)
        }
    }
}
