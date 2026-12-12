import ScuttleIDs
import Testing
@testable import scuttle

/// The decision alone: no coordinator, windows or workspaces.
struct PlacementTests {
    private typealias Facts = Placement.Facts

    @Test func `A window not classified yet, or on its way to the focused display, is left alone`() {
        #expect(Placement.step(Facts(stage: .unclassified(), home: 10)) == .nothing)
        #expect(Placement.step(Facts(stage: .adopting(floating: false), home: 10)) == .nothing)
        #expect(!Placement.notesFullscreen(Facts(stage: .adopting(floating: false), onFullscreenSpace: true)))
    }

    @Test func `A floating window never gets a column`() {
        #expect(Placement.step(Facts(stage: .floating, home: 10)) == .nothing)
    }

    @Test func `A tiling window joins the workspace of the Space it shows on and leaves it when it stops showing`() {
        #expect(Placement.step(Facts(stage: .untiled, home: 10)) == .move(from: nil, to: 10, asTab: false))
        #expect(Placement.step(Facts(stage: .tiled(10), home: 10)) == .nothing)
        #expect(Placement.step(Facts(stage: .tiled(10), home: 20)) == .move(from: 10, to: 20, asTab: false))
        #expect(Placement.step(Facts(stage: .tiled(10), isNormal: false, home: 10)) == .move(from: 10, to: nil, asTab: false))
        #expect(Placement.step(Facts(stage: .untiled, isNormal: false, home: 10)) == .nothing)
        #expect(Placement.step(Facts(stage: .tiled(10), home: nil)) == .move(from: 10, to: nil, asTab: false),
                "a Space with no workspace, such as a full-screen one")
    }

    @Test func `A window keeps its column while no display shows its Space`() {
        #expect(Placement.step(Facts(stage: .tiled(10), home: nil, offEveryDisplay: true)) == .nothing)
        #expect(Placement.step(Facts(stage: .tiled(10), isNormal: false, home: nil, offEveryDisplay: true))
                == .move(from: 10, to: nil, asTab: false), "minimized meanwhile, it gives the column up")
    }

    @Test func `A new window at a tile's frame is held as a tab only when it has no column yet`() {
        #expect(Placement.step(Facts(stage: .untiled, home: 10, mayBeTab: true)) == .move(from: nil, to: 10, asTab: true))
        #expect(Placement.step(Facts(stage: .tiled(20), home: 10, mayBeTab: true)) == .move(from: 20, to: 10, asTab: false))
        #expect(Placement.step(Facts(stage: .heldAsTab(of: 7), home: 10, mayBeTab: true)) == .nothing)
    }

    @Test func `A tile whose window goes away with a tab waiting hands the tile over`() {
        let gone = Facts(stage: .tiled(10), isNormal: false, isOrderedIn: false, home: 10, tileIsClaimedByTab: true)
        #expect(Placement.step(gone) == .giveTileToTab(in: 10))
        var shown = gone
        (shown.isNormal, shown.isOrderedIn) = (true, true)
        #expect(Placement.step(shown) == .nothing, "the tile's window is still there")
    }

    @Test func `Native full screen is left alone, or blocked and come back from`() {
        let entered = Facts(stage: .tiled(10), onFullscreenSpace: true, home: nil)
        #expect(Placement.step(entered) == .move(from: 10, to: nil, asTab: false))
        #expect(Placement.notesFullscreen(entered))

        var blocked = entered
        blocked.blocksNativeFullscreen = true
        #expect(Placement.step(blocked) == .askOutOfFullscreen)
        #expect(!Placement.notesFullscreen(blocked))

        let back = Facts(stage: .tiled(10), blocksNativeFullscreen: true, leavingFullscreen: true, home: 10)
        #expect(Placement.step(back) == .backFromFullscreen(home: 10, rejoining: false))
        let taken = Facts(stage: .untiled, blocksNativeFullscreen: true, leavingFullscreen: true, home: 10)
        #expect(Placement.step(taken) == .backFromFullscreen(home: 10, rejoining: true))
        let floating = Facts(stage: .floating, leavingFullscreen: true, home: 10)
        #expect(Placement.step(floating) == .backFromFullscreen(home: 10, rejoining: false))
        var onItsWay = back
        onItsWay.isNormal = false
        #expect(Placement.step(onItsWay) == .move(from: 10, to: nil, asTab: false), "not ordered in yet")
    }
}
