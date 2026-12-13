// Adapted from Codenotch (MIT, (c) 2026 Vinz), github.com/vinzdg/codenotch
import AppKit
import CoreGraphics

/// Whether the frontmost app has a window covering the whole screen.
enum FullScreenDetector {
    static func isFullScreen(
        screenBounds: CGRect,
        frontmostPID: pid_t,
        windows: [(pid: pid_t, layer: Int, bounds: CGRect)],
        safeAreaTopInset: CGFloat = 0
    ) -> Bool {
        for window in windows {
            guard window.pid == frontmostPID, window.layer == 0 else { continue }
            let b = window.bounds
            guard abs(b.origin.x - screenBounds.origin.x) <= 4,
                  abs(b.width - screenBounds.width) <= 4 else { continue }

            if abs(b.origin.y - screenBounds.origin.y) <= 4 && abs(b.height - screenBounds.height) <= 4 {
                return true
            }

            // Full-screen window starting below the menu bar or camera notch.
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

        // AppKit's origin is bottom-left of the primary screen, CoreGraphics' is top-left.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let cgBounds = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                              width: screen.frame.width, height: screen.frame.height)
        return isFullScreen(screenBounds: cgBounds, frontmostPID: frontApp.processIdentifier,
                            windows: extractWindows(), safeAreaTopInset: screen.safeAreaInsets.top)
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
