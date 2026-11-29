import CoreGraphics
import Testing
@testable import ScuttleLayout

struct SwapAndMoveTests {
    @Test func `Move swaps with the column to the right`() {
        var ws = workspace(3, bounds: rect(0, 0, 3000, 500))
        ws.focus(1)
        ws.move(.right)
        #expect(ws.windows == [2, 1, 3])
    }

    @Test func `Move swaps with the column to the left`() {
        var ws = workspace(3)
        ws.move(.left)
        #expect(ws.windows == [1, 3, 2])
    }
}
