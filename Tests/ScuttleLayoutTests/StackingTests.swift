import CoreGraphics
import Testing
@testable import ScuttleLayout

struct StackingTests {
    @Test func `Each disjoint foreground window must be above its own background`() {
        let layout = Layout(frames: [1: rect(0, 0, 100, 100), 2: rect(200, 0, 100, 100),
                                     3: rect(0, 0, 100, 100), 4: rect(200, 0, 100, 100)],
                            order: [1, 2, 3, 4])
        #expect(layout.raises(current: [1, 4, 3, 2]) == [2, 1])
        #expect(layout.raises(current: [2, 1, 4, 3]).isEmpty,
                "disjoint foreground windows need not match each other's order")
    }

    @Test func `A background overlap does not become a separate foreground window`() {
        let layout = Layout(frames: [1: rect(0, 0, 100, 100), 2: rect(50, 0, 100, 100),
                                     3: rect(100, 0, 100, 100)], order: [1, 2, 3])
        #expect(layout.raises(current: [1, 3, 2]).isEmpty,
                "3 overlaps the earlier background window 2; their peeks do not justify a flash")
    }

    // Two columns side by side, as a strip lays them out, and a floating window over the first.
    private let strip = Layout(frames: [1: rect(0, 0, 500, 900), 2: rect(500, 0, 500, 900)], order: [1, 2])

    @Test func `A floating window a tile came up over is raised again, and only it`() {
        let floating: [WindowID: CGRect] = [9: rect(100, 100, 300, 120)]
        let current: [WindowID] = [1, 9, 2]
        #expect(strip.stacking(floating: floating, current: current).raises(current: current) == [9])
    }

    @Test func `A floating window already above the tiles needs nothing`() {
        let floating: [WindowID: CGRect] = [9: rect(100, 100, 300, 120)]
        let current: [WindowID] = [9, 1, 2]
        #expect(strip.stacking(floating: floating, current: current).raises(current: current).isEmpty)
    }

    @Test func `A floating window over no tile is not raised`() {
        let floating: [WindowID: CGRect] = [9: rect(2000, 100, 300, 120)]
        let current: [WindowID] = [1, 2, 9]
        #expect(!strip.stacking(floating: floating, current: current).hasOverlaps)
    }

    @Test func `Overlapping floating windows keep the order the user gave them`() {
        let floating: [WindowID: CGRect] = [8: rect(100, 100, 300, 120), 9: rect(150, 150, 300, 120)]
        #expect(strip.stacking(floating: floating, current: [9, 8, 1, 2]).raises(current: [9, 8, 1, 2]).isEmpty)
        #expect(strip.stacking(floating: floating, current: [1, 8, 9, 2]).raises(current: [1, 8, 9, 2]) == [9, 8],
                "both go back above the tile, 8 still in front of 9")
    }

    @Test func `A floating window that is also a tile stays a tile`() {
        #expect(strip.stacking(floating: [1: rect(0, 0, 10, 10)], current: []) == strip)
    }
}
