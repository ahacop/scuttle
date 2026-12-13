import CoreGraphics
import Foundation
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

    /// `scuttle debug screen-recording`: takes one still of the main display, as the slide and the overview do, and
    /// says whether macOS let it. Run without the app, opened as the bundle (`open -n -W scuttle.app --args debug
    /// screen-recording`) so that macOS counts it as scuttle and not as the terminal. It is there to have macOS ask
    /// now for whatever it would ask at the next slide: the first request, or its periodic "allow again?". Waits up
    /// to two minutes for an answer. Exit 0 with a picture, 1 without.
    static func check() -> Int32 {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            print("screen-recording: scuttle has no Screen Recording grant. macOS has asked, or lists scuttle under "
                + "System Settings > Privacy & Security > Screen & System Audio Recording.")
            return 1
        }
        final class Outcome: @unchecked Sendable { var done = false, image: CGImage? }
        let outcome = Outcome()
        Task.detached {
            if let content = await content(), let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) {
                outcome.image = await desktop(of: display, in: content,
                                              configuration: configuration(width: display.width, height: display.height))
            }
            outcome.done = true
        }
        let deadline = Date().addingTimeInterval(120)
        while !outcome.done, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        guard let image = outcome.image else {
            print(outcome.done ? "screen-recording: macOS gave scuttle no picture of the screen"
                               : "screen-recording: no answer from macOS in two minutes; is a prompt waiting?")
            return 1
        }
        print("screen-recording: ok, \(image.width) by \(image.height)")
        return 0
    }
}
