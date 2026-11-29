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
}
