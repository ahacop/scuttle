import CoreGraphics
import Testing
@testable import ScuttleLayout

struct InsertTests {
    @Test func `First window is the only column`() {
        let ws = workspace(1)
        #expect(ws.windows == [1])
        #expect(ws.focused == 1)
    }

    @Test func `Windows are columns side by side whatever the shape of the display`() {
        #expect(workspace(3).windows == [1, 2, 3])
        #expect(workspace(3, bounds: rect(0, 0, 500, 1000)).windows == [1, 2, 3])
    }

    @Test func `New window goes after focused`() {
        var ws = workspace(3, bounds: rect(0, 0, 3000, 500))
        ws.focus(1)
        ws.insert(4)
        #expect(ws.windows == [1, 4, 2, 3])
        #expect(ws.focused == 4)
    }

    @Test func `Inserting known window is ignored`() {
        var ws = workspace(2)
        ws.insert(1)
        #expect(ws.windows == [1, 2])
    }
}

struct RemoveTests {
    @Test func `Remove closes the column and leaves the others their widths`() {
        var ws = workspace(3)
        let width = ws.layout().frames[1]!.width
        ws.remove(2)
        #expect(ws.windows == [1, 3])
        #expect(ws.layout().frames[1]!.width == width)
        #expect(ws.layout().frames[3]!.width == width)
    }

    @Test func `Remove last window leaves an empty strip`() {
        var ws = workspace(1)
        ws.remove(1)
        #expect(ws.windows == [])
        #expect(ws.focused == nil)
    }

    @Test func `Removing focused focuses window in its place`() {
        var ws = workspace(3, bounds: rect(0, 0, 3000, 500))
        ws.focus(2)
        ws.remove(2)
        #expect(ws.focused == 3)
    }

    @Test func `Removing the focused last column focuses the one on its left`() {
        var ws = workspace(3)
        ws.remove(3)
        #expect(ws.focused == 2)
    }

    @Test func `Removing other window keeps focus`() {
        var ws = workspace(3)
        ws.remove(1)
        #expect(ws.focused == 3)
    }
}

struct ReplaceTests {
    @Test func `Replace ignores missing or present windows`() {
        var ws = workspace(2)
        ws.replace(7, with: 9)
        ws.replace(1, with: 2)
        #expect(ws.windows == [1, 2])
    }

    @Test func `Replace keeps the column's width and focus but not the old window's limits`() {
        var ws = workspace(2)
        ws.switchPresetColumnWidth()
        ws.limit(2, minimum: 300, maximum: 900)
        let width = ws.column(of: 2)!.width
        ws.replace(2, with: 9)
        #expect(ws.windows == [1, 9])
        #expect(ws.focused == 9)
        #expect(ws.column(of: 9) == Column(9, width: width))
    }
}

struct ColumnModelTests {
    @Test func `A column's width moves with its window`() {
        var ws = workspace(2)
        ws.switchPresetColumnWidth()
        let wide = ws.column(of: 2)!.width
        let moved = ws.move(.left)
        #expect(moved)
        #expect(ws.windows == [2, 1])
        #expect(ws.columns.map(\.width) == [wide, ws.columnWidth])
    }

    @Test func `Width limits report whether they changed, and drop windows not listed`() {
        var ws = workspace(2)
        let first = ws.setWidthLimits(minimum: [1: 400], maximum: [2: 600])
        let again = ws.setWidthLimits(minimum: [1: 400], maximum: [2: 600])
        #expect(first && !again)
        #expect(ws.column(of: 1)?.minimumWidth == 400)
        #expect(ws.column(of: 2)?.maximumWidth == 600)
        let cleared = ws.setWidthLimits(minimum: [:], maximum: [:])
        #expect(cleared)
        #expect(ws.columns.allSatisfy { $0.minimumWidth == nil && $0.maximumWidth == nil })
    }

    @Test func `The strip has an edge on each side`() {
        let ws = workspace(3)
        #expect(ws.edgeWindow(.left) == 1)
        #expect(ws.edgeWindow(.right) == 3)
        #expect(workspace(0).edgeWindow(.left) == nil)
    }

    @Test func `Only left and right are sides of a strip`() {
        #expect(Direction.left.side == .left)
        #expect(Direction.right.side == .right)
        #expect(Direction.up.side == nil)
        #expect(Direction.down.side == nil)
    }
}
