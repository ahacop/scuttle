import Testing
@testable import ScuttleLayout

@Suite struct ColumnPlaceTests {
    @Test func comesBackWhereItWasAtItsWidth() {
        var ws = workspace(4)
        ws.focus(2)
        ws.setWidth(ofColumn: 1, 0.7)
        let place = ws.place(of: 2)!
        ws.remove(2)
        ws.focus(4)
        ws.insert(2, at: place)
        #expect(ws.columns.map(\.window) == [1, 2, 3, 4])
        #expect(ws.columns[1].width == place.width)
        #expect(ws.columns[1].width != ws.columns[0].width)
        #expect(ws.focused == 2)
    }

    @Test func followsItsNeighboursWhenTheyMove() {
        var ws = workspace(4)
        let place = ws.place(of: 2)!
        ws.remove(2)
        ws.remove(1)
        ws.insert(1)
        // 1 is now last: 2 goes right of it, its nearest left neighbour.
        ws.insert(2, at: place)
        #expect(ws.columns.map(\.window) == [3, 4, 1, 2])
    }

    @Test func usesARightNeighbourWhenTheLeftOnesAreGone() {
        var ws = workspace(3)
        let place = ws.place(of: 2)!
        ws.remove(2)
        ws.remove(1)
        ws.insert(2, at: place)
        #expect(ws.columns.map(\.window) == [2, 3])
    }

    @Test func goesToTheNearerEndWithNoNeighboursLeft() {
        var ws = workspace(2)
        let place = ws.place(of: 1)!
        ws.remove(1)
        ws.remove(2)
        ws.insert(5)
        ws.insert(6)
        ws.insert(1, at: place)
        #expect(ws.columns.map(\.window) == [1, 5, 6])
    }
}
