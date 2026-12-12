import CoreGraphics
import ScreenCaptureKit

/// What the workspace slide and the overview ask of ScreenCaptureKit: stills, without the cursor, of a display's
/// desktop and of single windows wherever their Space is. Both need Screen Recording.
enum ScreenCapture {
    /// The settings of a still `width` by `height` pixels, of `sourceRect` of a display (in its own points, top-left
    /// origin) or, without one, of all that the filter takes.
    static func configuration(width: Int, height: Int, sourceRect: CGRect? = nil) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        if let sourceRect { configuration.sourceRect = sourceRect }
        configuration.width = width
        configuration.height = height
        configuration.showsCursor = false
        return configuration
    }

    /// Every display and window ScreenCaptureKit lists, those of Spaces not on screen included. Nil if it fails.
    static func content() async -> SCShareableContent? {
        try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    }

    /// A display's desktop alone, below every window: the wallpaper, desktop icons and widgets.
    static func desktop(of display: SCDisplay, in content: SCShareableContent,
                        configuration: SCStreamConfiguration) async -> CGImage? {
        let below = content.windows.filter { $0.isOnScreen && $0.windowLayer < 0 }
        return try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, including: below), configuration: configuration)
    }

    /// One window by itself, whatever Space it is on and whatever covers it.
    static func window(_ window: SCWindow, width: Int, height: Int) async -> CGImage? {
        try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window),
            configuration: configuration(width: width, height: height))
    }
}
