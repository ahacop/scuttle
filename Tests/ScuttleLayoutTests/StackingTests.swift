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

    @Test func `A raise that left the order as it was is not made again`() {
        var raises = FutileRaises()
        // A floating window 9 behind the focused tile 1 of another app: raised, it lands under 1 again.
        let asked = (1...3).map { _ in raises.allows([9], from: [1, 9, 2]) }
        #expect(asked == [true, false, false])
    }

    @Test func `A raise is made again once the order has changed or been right`() {
        var raises = FutileRaises()
        let asks: [(ids: [WindowID], order: [WindowID])] = [
            ([9], [1, 9, 2]),
            ([9], [2, 1, 9]),     // another order
            ([9, 1], [2, 1, 9]),  // other windows to raise
            ([9], [1, 9, 2]),
            ([], [9, 1, 2]),      // the raise worked: nothing needs raising
            ([9], [1, 9, 2]),     // then the tile came up over the floating window again
        ]
        #expect(asks.map { raises.allows($0.ids, from: $0.order) } == [true, true, true, true, true, true])
    }

    /// macOS as raising goes: a raised window of the active app comes to the front, and one of any other app lands
    /// just behind the front window. Runs `rounds` of asking the plan and raising what it says, as each raise's
    /// reorder event makes scuttle ask again, and answers every window raised.
    private func raised(over rounds: Int, floating owner: Int32, plan: (inout RaisePlan, [WindowID]) -> [WindowID]) -> [WindowID] {
        var order: [WindowID] = [1, 9, 2], all: [WindowID] = [], raises = RaisePlan()
        for _ in 0..<rounds {
            for id in plan(&raises, order) {
                order.removeAll { $0 == id }
                order.insert(id, at: owners[id] == owners[1] || id != 9 || owner == owners[1] ? 0 : 1)
                all.append(id)
            }
        }
        return all
    }
    private let owners: [WindowID: Int32] = [1: 100, 2: 200]
    private let over: [WindowID: CGRect] = [9: rect(100, 100, 300, 300)]

    @Test func `A floating window behind the focused tile of another app is raised once, not on every reorder`() {
        // The focused tile 1 is the active app's; the floating window 9 behind it belongs to another app.
        var owners = owners
        owners[9] = 300
        let all = raised(over: 50, floating: 300) { plan, order in
            plan.raises(for: strip, floating: over, current: order, front: 1, owners: owners)
        }
        #expect(all == [9], "each further raise flashes the window over the tile's border")
    }

    @Test func `Without the plan's memory that raise would be asked for every time`() {
        // What the model above does to a plan that forgets: the loop the test before it guards against.
        let all = raised(over: 50, floating: 300) { _, order in
            strip.stacking(floating: over, current: order).raises(current: order)
        }
        #expect(all.count == 50)
    }

    @Test func `A floating window of the active app is raised over the tile and stays`() {
        var owners = owners
        owners[9] = 100
        let all = raised(over: 50, floating: 100) { plan, order in
            plan.raises(for: strip, floating: over, current: order, front: 1, owners: owners)
        }
        #expect(all == [9])
    }
}
