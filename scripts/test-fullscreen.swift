import CoreGraphics

@main struct Main {
    static func main() {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        let maximized = [(pid: pid_t(42), layer: 0, bounds: CGRect(x: 0, y: 33, width: 1470, height: 923))]
        let fullSize = [(pid: pid_t(42), layer: 0, bounds: screen)]
        assert(!FullScreenDetector.isFullScreen(screenBounds: screen, frontmostPID: 42, windows: maximized, safeAreaTopInset: 33, menuBarVisible: true), "maximized with menu bar")
        assert(FullScreenDetector.isFullScreen(screenBounds: screen, frontmostPID: 42, windows: maximized, safeAreaTopInset: 33, menuBarVisible: false), "below notch without menu bar")
        assert(FullScreenDetector.isFullScreen(screenBounds: screen, frontmostPID: 42, windows: fullSize), "full size")
        assert(!FullScreenDetector.isFullScreen(screenBounds: screen, frontmostPID: 7, windows: fullSize), "other app")
        print("fullscreen ok")
    }
}
