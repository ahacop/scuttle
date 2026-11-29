import CoreGraphics
import ScuttleIDs
import Testing
@testable import scuttle

struct DisplaySpacesTests {
    private let display = Display(uuid: "main", id: 0, frame: .zero, visibleArea: .zero, isMain: true,
                                  spaces: [.desktop(10), .fullscreen(30), .desktop(20)], currentSpaceID: 30)

    @Test func `A display's Spaces keep their order, and its desktops are the ones that are not full screen`() {
        #expect(display.spaceIDs == [10, 30, 20])
        #expect(display.desktops == [10, 20])
    }

    @Test func `A Space is a desktop, a full-screen Space, or not this display's`() {
        #expect(display.isDesktop(10))
        #expect(!display.isDesktop(30))
        #expect(display.kind(of: 30) == .fullscreen)
        #expect(display.has(30))
        #expect(!display.has(99))
        #expect(!display.isDesktop(99))
        #expect(!display.has(nil), "a window on no Space is on no display's")
    }

    @Test func `The model finds a Space's display and tells full-screen Spaces from desktops`() {
        let other = Display(uuid: "side", id: 0, frame: .zero, visibleArea: .zero, isMain: false,
                            spaces: [.desktop(40)], currentSpaceID: 40)
        let model = DisplayModel(readSnapshot: { [display, other] })
        model.reconcile()
        #expect(model.display(containingSpace: 20)?.uuid == "main")
        #expect(model.display(containingSpace: 40)?.uuid == "side")
        #expect(model.display(containingSpace: nil) == nil)
        #expect(model.isFullscreenSpace(30))
        #expect(!model.isFullscreenSpace(10))
        #expect(!model.isFullscreenSpace(99), "a Space no display has is not a full-screen one")
        #expect(!model.isFullscreenSpace(nil))
    }
}
