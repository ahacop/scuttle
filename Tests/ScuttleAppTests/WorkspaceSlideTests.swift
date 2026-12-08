import CoreGraphics
import Testing
@testable import scuttle

struct WorkspaceSlideTests {
    @Test func theCaptureIsOfTheVisibleAreaInTheDisplaysOwnPoints() {
        // A second display to the right of a 3840-wide one, with a 25-point menu bar and a Dock below.
        let frame = CGRect(x: 3840, y: 0, width: 1920, height: 1080)
        let visible = CGRect(x: 3840, y: 25, width: 1920, height: 985)
        #expect(WorkspaceSlide.sourceRect(visible, in: frame) == CGRect(x: 0, y: 25, width: 1920, height: 985))
    }

    @Test func thePanelIsPlacedInAppKitsFlippedCoordinates() {
        // Below the menu bar of a 1600-high primary display: AppKit counts up from the bottom.
        let visible = CGRect(x: 0, y: 25, width: 3840, height: 1575)
        #expect(WorkspaceSlide.appKitFrame(visible, primaryHeight: 1600) == CGRect(x: 0, y: 0, width: 3840, height: 1575))
        // A display above the primary one has a negative top in CG coordinates.
        let above = CGRect(x: 0, y: -1080, width: 1920, height: 1080)
        #expect(WorkspaceSlide.appKitFrame(above, primaryHeight: 1600) == CGRect(x: 0, y: 1600, width: 1920, height: 1080))
    }

    /// An image of one colour, with a pixel of another in the middle, in the layout a screen capture has.
    private func image(_ fill: (UInt8, UInt8, UInt8), middle: (UInt8, UInt8, UInt8)? = nil) -> CGImage {
        let width = 320, height = 160
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        func colour(_ c: (UInt8, UInt8, UInt8)) -> CGColor {
            CGColor(red: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: 1)
        }
        context.setFillColor(colour(fill))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let middle {
            context.setFillColor(colour(middle))
            context.fill(CGRect(x: 100, y: 40, width: 120, height: 80))
        }
        return context.makeImage()!
    }

    @Test func aBlackCaptureIsBlank() {
        #expect(WorkspaceSlide.isBlank(image((0, 0, 0))))
    }

    @Test func aScreenWithAnythingOnItIsNotBlank() {
        #expect(!WorkspaceSlide.isBlank(image((0, 0, 0), middle: (0, 0, 200))))
        #expect(!WorkspaceSlide.isBlank(image((0, 0, 0), middle: (40, 0, 0))))
        #expect(!WorkspaceSlide.isBlank(image((12, 28, 54))))
    }
}
