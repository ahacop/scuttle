import CoreGraphics
import Testing
@testable import ScuttleLayout

/// The gutter parked windows show in, either side of the columns.
private let peek = Workspace.peek

/// A scrolling workspace with windows 1...n inserted in order, so n is focused and in view. Its columns go
/// between 0 and 1000, inside the gutters, when it has no gaps or walls.
private func strip(_ n: Int, width: Double = 0.5, gaps: Gaps = .zero, walls: Set<Side> = [],
                   center: CenterFocusedColumn = .never) -> Workspace {
    var ws = Workspace(bounds: rect(-peek, 0, 1000 + 2 * peek, 600), gaps: gaps)
    ws.settings.columnWidth = width
    ws.settings.centerFocusedColumn = center
    ws.frame.walls = walls
    for id in 0..<n { ws.insert(WindowID(id + 1)) }
    return ws
}

/// Left edges of the windows as the strip lays them out, on screen or not.
private func lefts(_ ws: Workspace) -> [CGFloat] {
    let frames = ws.stripLayout().frames
    return ws.windows.map { frames[$0]!.minX }
}

struct ScrollingGeometryTests {
    @Test func `A lone column keeps its width, flush left`() {
        #expect(strip(1).layout().frames[1] == rect(-peek, 0, 525, 600), "half the screen, as niri opens it")
        #expect(strip(1, width: 1).layout().frames[1] == rect(-peek, 0, 1000 + 2 * peek, 600), "a full-width one fills it")
    }

    @Test func `Columns that fit start at the left edge`() {
        let ws = strip(2, width: 0.49)
        #expect(ws.layout().frames[1] == rect(-peek, 0, 490, 600))
        #expect(ws.layout().frames[2] == rect(465, 0, 490, 600))
    }

    @Test func `Narrowing a column that makes the strip fit leaves the first column where it was`() {
        // As in the bug report: a half and a two-thirds column scroll; Alt-R wraps the first to a third and they fit.
        var ws = strip(2)
        ws.focus(1)
        ws.setWidth(ofColumn: 0, 0.66667)
        ws.reveal(1)
        let before = ws.layout().frames[1]!.minX
        ws.setWidth(ofColumn: 0, 0.33333)
        ws.reveal(1)
        #expect(ws.layout().frames[1]!.minX == before)
        #expect(before == -peek)
    }

    @Test func `Inner and outer gaps match on both sides`() {
        let ws = strip(2, width: 0.49, gaps: Gaps(all: 10))
        #expect(ws.layout().frames[1] == rect(-15, 10, 480, 580))
        #expect(ws.layout().frames[2] == rect(475, 10, 480, 580))
    }

    @Test func `A new column opens right of the focused one and scrolls into view`() {
        var ws = strip(3)
        #expect(lefts(ws) == [-475, 25, 525], "the last column reaches into the empty gutter")
        ws.focus(1)
        ws.insert(4)
        #expect(ws.windows == [1, 4, 2, 3])
        #expect(lefts(ws) == [-25, 475, 975, 1475])
    }

    @Test func `Focusing scrolls as little as shows the column`() {
        var ws = strip(4)
        #expect(lefts(ws) == [-975, -475, 25, 525])
        ws.focus(.left)
        #expect(lefts(ws) == [-975, -475, 25, 525], "already in view")
        ws.focus(.left)
        #expect(lefts(ws) == [-500, 0, 500, 1000])
        ws.focus(.right)
        #expect(lefts(ws) == [-500, 0, 500, 1000], "already in view")
    }

    @Test func `Scrolled out windows hang off the edge with a sliver showing`() {
        var ws = strip(4)
        ws.focus(2)
        let frames = ws.layout().frames
        #expect(frames[1]!.maxX == 0, "peek showing, in the left gutter")
        #expect(frames[2]!.minX == 0)
        #expect(frames[4]!.minX == 1000, "peek showing, in the right gutter")
    }

    @Test func `Unparked, every column out of view keeps its own place in the strip`() {
        var ws = strip(5)
        ws.focus(1)
        let parked = ws.layout().frames, unparked = ws.unparkedLayout().frames, strip = ws.stripLayout().frames
        // Parked, the two wholly past the right edge lie on top of each other.
        #expect(parked[4]!.minX == parked[5]!.minX)
        #expect((1...5).allSatisfy { unparked[WindowID($0)] == strip[WindowID($0)] })
        #expect(Set((1...5).map { unparked[WindowID($0)]!.minX }).count == 5)
    }

    @Test func `Columns keep an inner gap from the slivers`() {
        var ws = strip(4, gaps: Gaps(all: 10))
        ws.focus(2)
        let frames = ws.layout().frames
        #expect(frames[1]!.maxX == 0)
        #expect(frames[2]!.minX == 10)
        #expect(frames[3]!.maxX == 990)
        #expect(frames[4]!.minX == 1000)
    }

    @Test func `The columns in view stay a gap from their neighbours, slack or not`() {
        var ws = strip(3, width: 0.49, gaps: Gaps(all: 10))
        var frames = ws.layout().frames
        #expect(frames[1]!.maxX == 40, "the slack widens the sliver")
        #expect(frames[2]!.minX == 50)
        #expect(frames[3]!.maxX == 1015, "the end column reaches the outer gap")
        ws.focus(1)
        frames = ws.layout().frames
        #expect(frames[1]!.minX == -15)
        #expect(frames[3]!.minX - frames[2]!.maxX == 10)
    }

    @Test func `At a wall scrolled out windows stay on screen behind the ones in view`() {
        var ws = strip(4, walls: [.left, .right])
        ws.focus(2)
        let layout = ws.layout()
        #expect(layout.frames[2]!.minX == -peek, "no gutter at a wall")
        #expect(layout.frames[1]!.minX == -peek)
        #expect(layout.frames[4]!.minX == 500)
        #expect(layout.order == [2, 1, 3, 4])
    }

    @Test func `Partly visible columns stay where the strip puts them`() {
        var ws = strip(3, width: 0.4)
        ws.focus(1)
        #expect(ws.layout().frames[3]!.minX == 775)
        #expect(!ws.isInView(3))
        #expect(ws.isInView(2))
    }

    @Test func `A column grows to its windows minimum width`() {
        var ws = strip(2)
        ws.limit(1, minimum: 700)
        ws.focus(1)
        #expect(ws.layout().frames[1]!.width == 700)
        #expect(lefts(ws) == [-25, 675])
    }

    @Test func `A column shrinks to its windows maximum width, and its neighbour closes up`() {
        var ws = strip(2)
        let unlimited = lefts(ws)
        ws.limit(1, maximum: 300)
        #expect(ws.layout().frames[1]!.width == 300)
        #expect(ws.layout().frames[2]!.minX - ws.layout().frames[1]!.maxX == 0, "strip(_:) has no gaps")
        #expect(lefts(ws)[0] == unlimited[0])
        ws.limit(1, maximum: 100_000)
        #expect(lefts(ws) == unlimited, "a limit nothing reaches changes nothing")
    }

    @Test func `A new column that turns out wider is shown whole`() {
        var ws = strip(3)
        ws.focus(3)
        ws.insert(4)
        ws.limit(4, minimum: 800)
        let edge = strip(4).layout().frames[4]!.maxX
        #expect(ws.layout().frames[4]!.maxX > edge, "scrolled for the width it had")
        ws.revealFocused()
        #expect(ws.layout().frames[4]!.width == 800)
        #expect(ws.layout().frames[4]!.maxX == edge, "where the last column ends")
        #expect(ws.isInView(4))
    }

    @Test func `A minimum wider than the maximum wins`() {
        var ws = strip(2)
        ws.limit(1, minimum: 700)
        ws.limit(1, maximum: 300)
        #expect(ws.layout().frames[1]!.width == 700)
    }

    @Test func `Closing the last column scrolls back`() {
        var ws = strip(3)
        ws.remove(3)
        #expect(ws.focused == 2)
        #expect(lefts(ws) == [-25, 475], "two that fit, from the left edge")
    }

}

struct ScrollingCommandTests {
    @Test func `Move swaps a lone window's column with its neighbour, width and all`() {
        var ws = strip(3)
        ws.focus(1)
        #expect(ws.resize(by: 100) == true)
        #expect(ws.move(.right) == true)
        #expect(ws.windows == [2, 1, 3])
        #expect(ws.stripLayout().frames[1]!.width == 600)
        var single = strip(1)
        #expect(single.move(.right) == false)
    }

    @Test func `A lone column resizes too`() {
        var ws = strip(1)
        #expect(ws.resize(by: 105) == true)
        #expect(ws.stripLayout().frames[1]!.width == 630)
        #expect(ws.resize(by: 1000) == true)
        #expect(ws.resize(by: 100) == false, "no wider than the screen")
    }

    @Test func `Balance resets every column to the default width`() {
        var ws = strip(2)
        ws.resize(by: 200)
        ws.balanceSizes()
        #expect(lefts(ws) == [-25, 475])
    }

    @Test func `A swipe goes to the next column until the last`() {
        var ws = strip(3)
        #expect(ws.swipeTarget(.left) == 2)
        #expect(ws.swipeTarget(.right) == nil, "past the last column the swipe switches Space")
        ws.focus(1)
        #expect(ws.swipeTarget(.left) == nil)
        #expect(ws.swipeTarget(.right) == 2)
        #expect(strip(1).swipeTarget(.left) == nil && strip(1).swipeTarget(.right) == nil)
    }

}

struct ColumnWidthTests {
    private func width(_ ws: Workspace, _ id: WindowID) -> CGFloat { ws.stripLayout().frames[id]!.width }

    @Test func `Presets step to the next wider one and wrap`() {
        var ws = strip(3)
        #expect(ws.presetColumnWidths == [0.33333, 0.5, 0.66667], "niri's defaults")
        #expect(ws.switchPresetColumnWidth() == true)
        #expect(width(ws, 3) == 667)
        #expect(ws.switchPresetColumnWidth() == true)
        #expect(width(ws, 3) == 333, "past the widest it wraps to the narrowest")
        #expect(ws.switchPresetColumnWidth() == true)
        #expect(width(ws, 3) == 500)
        #expect(width(ws, 2) == 500, "only the focused column changes")
    }

    @Test func `A width between presets goes to the next wider one`() {
        var ws = strip(2, width: 0.4)
        ws.switchPresetColumnWidth()
        #expect(width(ws, 2) == 500)
        var wide = strip(2, width: 0.9)
        wide.switchPresetColumnWidth()
        #expect(width(wide, 2) == 333)
    }

    @Test func `Presets come from the workspace`() {
        var ws = strip(3)
        ws.settings.presetColumnWidths = [0.25, 0.75]
        ws.switchPresetColumnWidth()
        #expect(width(ws, 3) == 750)
        ws.settings.presetColumnWidths = [0.75]
        #expect(ws.switchPresetColumnWidth() == false, "already the only preset")
    }

    @Test func `Columns are one window each and move only sideways`() {
        var ws = strip(3)
        #expect(ws.windows == [1, 2, 3])
        #expect(ws.move(.left) == true)
        #expect(ws.windows == [1, 3, 2])
        #expect(ws.focused == 3)
        ws.remove(3)
        #expect(ws.windows == [1, 2])
    }

    @Test func `Presets reveal the column they widen`() {
        var ws = strip(3)
        ws.focus(1)
        ws.focus(3)
        ws.switchPresetColumnWidth()
        #expect(ws.isInView(3))
    }

    @Test func `A lone column steps through the presets too`() {
        var ws = strip(1)
        ws.switchPresetColumnWidth()
        #expect(width(ws, 1) == 700)
    }

    @Test func `Maximize widens the column to the screen and back`() {
        var ws = strip(2)
        #expect(ws.toggleMaximizedColumn() == true)
        #expect(width(ws, 2) == 1000)
        #expect(ws.isInView(2))
        #expect(ws.contains(1), "the other column stays in the strip")
        #expect(ws.toggleMaximizedColumn() == true)
        #expect(width(ws, 2) == 500)
    }

    @Test func `Maximize restores a preset width, and a preset ends it`() {
        var ws = strip(2)
        ws.switchPresetColumnWidth()
        ws.toggleMaximizedColumn()
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 667)
        ws.toggleMaximizedColumn()
        ws.switchPresetColumnWidth()
        #expect(width(ws, 2) == 333, "from full width the presets wrap")
        ws.toggleMaximizedColumn()
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 333)
    }

    @Test func `A column widened to full width restores to the default width`() {
        var ws = strip(2)
        _ = ws.resizeColumn(by: 1000)
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 500)
    }

    @Test func `Where new columns open full width, maximize restores the widest narrower preset`() {
        var ws = strip(2, width: 1)
        ws.settings.presetColumnWidths = [0.5, 0.75, 1]
        #expect(ws.toggleMaximizedColumn() == true)
        #expect(width(ws, 2) == 750)
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 1000)
        ws.settings.presetColumnWidths = [1]
        ws.toggleMaximizedColumn()
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 1000, "with nothing narrower it stays")
    }

    @Test func `Columns at the default width take a new default, others keep theirs`() {
        var ws = strip(3)
        ws.focus(2)
        ws.switchPresetColumnWidth()
        ws.focus(3)
        ws.toggleMaximizedColumn()
        ws.settings.columnWidth = 0.4
        #expect(width(ws, 1) == 400, "as on another display")
        #expect(width(ws, 2) == 667, "a width of its own stays")
        ws.toggleMaximizedColumn()
        #expect(width(ws, 3) == 400, "a maximized column goes back to the new default")
        ws.settings.columnWidth = 1
        #expect(width(ws, 1) == 1000, "as on a display whose columns open full width")
    }

    @Test func `Maximizing a lone column fills the screen`() {
        var ws = strip(1)
        ws.toggleMaximizedColumn()
        #expect(ws.layout().frames[1] == rect(-peek, 0, 1000 + 2 * peek, 600))
        #expect(ws.fullscreen == nil, "not the fullscreen command")
    }

    @Test func `Width commands end fullscreen so the width shows`() {
        var ws = strip(2)
        ws.toggleFullscreen()
        #expect(ws.switchPresetColumnWidth() == true)
        #expect(ws.fullscreen == nil)
        #expect(width(ws, 2) == 667)
        ws.toggleFullscreen()
        ws.settings.presetColumnWidths = [0.66667]
        #expect(ws.switchPresetColumnWidth() == true, "ending fullscreen is a change even at the only preset")
        ws.toggleFullscreen()
        #expect(ws.toggleMaximizedColumn() == true)
        #expect(ws.fullscreen == nil)
        #expect(width(ws, 2) == 1000, "fullscreen to maximized")
        ws.toggleFullscreen()
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 1000, "already maximized: only fullscreen ends")
        ws.toggleMaximizedColumn()
        #expect(width(ws, 2) == 667)
    }

    @Test func `Nothing to widen without a focused window`() {
        var ws = Workspace(bounds: rect(0, 0, 1000, 600))
        #expect(ws.switchPresetColumnWidth() == false)
        #expect(ws.toggleMaximizedColumn() == false)
    }
}

/// `center-focused-column`. Five columns of 400 make a strip of 2000 whose ends reach `peek` into the gutters, and the
/// display's middle is 500.
struct CenterFocusedColumnTests {
    @Test func `Never scrolls only as far as shows the column`() {
        var ws = strip(5, width: 0.4)
        ws.focus(2)
        #expect(lefts(ws)[1] == 0, "flush with the left edge, as before")
    }

    @Test func `Always centres the focused column, past the ends of the strip too`() {
        var ws = strip(5, width: 0.4, center: .always)
        #expect(lefts(ws)[4] == 300, "the last column, with nothing right of it")
        ws.focus(3)
        #expect(lefts(ws)[2] == 300)
        ws.focus(1)
        #expect(lefts(ws)[0] == 300, "the first column, with nothing left of it")
    }

    @Test func `Always centres a lone column`() {
        let frame = strip(1, center: .always).stripLayout().frames[1]!
        #expect(abs(frame.midX - 500) <= 1)
    }

    @Test func `Always centres the window, not the gaps beside it`() {
        var ws = strip(3, width: 0.4, gaps: Gaps(inner: 20, top: 0, bottom: 0, left: 0, right: 0), center: .always)
        for id: WindowID in [1, 2, 3] {
            ws.focus(id)
            let frame = ws.stripLayout().frames[id]!
            #expect(abs(frame.midX - 500) <= 1, "window \(id)")
        }
    }

    @Test func `Always keeps the focused column centred when a column closes`() {
        var ws = strip(5, width: 0.4, center: .always)
        ws.focus(3)
        ws.remove(1)
        #expect(ws.stripLayout().frames[3]!.minX == 300)
    }

    @Test func `On overflow, a column that fits beside its neighbour only scrolls into view`() {
        var ws = strip(5, width: 0.4, center: .onOverflow)
        #expect(lefts(ws)[4] == 600 + peek, "each new column fits with its neighbour, so the strip ends at the right edge")
        ws.focus(4)
        #expect(lefts(ws)[3] == 200 + peek, "already in view: nothing moves")
    }

    @Test func `On overflow, a far jump checks the neighbour on the side focus came from, not the window left`() {
        var ws = strip(5, width: 0.4, center: .onOverflow)
        ws.focus(1)
        #expect(lefts(ws)[0] == -peek, "1 and 5 don't fit together, but 1 fits beside 2: scrolled just enough")
    }

    @Test func `On overflow, a column that doesn't fit beside its neighbour is centred`() {
        var ws = strip(5, width: 0.4, center: .onOverflow)
        ws.setWidth(ofColumn: 2, 0.7)
        ws.focus(1)
        ws.focus(3)
        #expect(abs(ws.stripLayout().frames[3]!.midX - 500) <= 1, "from the left, 3 doesn't fit beside 2")
        ws.focus(5)
        ws.focus(3)
        #expect(abs(ws.stripLayout().frames[3]!.midX - 500) <= 1, "from the right, 3 doesn't fit beside 4")
    }

    @Test func `On overflow, the first and last columns are centred past the ends of the strip`() {
        var ws = strip(5, width: 0.6, center: .onOverflow)
        #expect(lefts(ws)[4] == 200, "5 doesn't fit beside 4: centred, with empty space right of it")
        ws.focus(1)
        #expect(lefts(ws)[0] == 200, "1 doesn't fit beside 2: centred, with empty space left of it")
    }

    @Test func `On overflow, the strip stays past its end until the next scroll`() {
        var ws = strip(4, width: 0.4, center: .onOverflow)
        ws.setWidth(ofColumn: 0, 0.7)
        ws.focus(1)
        #expect(lefts(ws)[0] == 150, "1 doesn't fit beside 2: centred past the start")
        ws.focus(2)
        #expect(lefts(ws)[1] == 300, "2 doesn't fit beside 1 either, so it is centred too")
        ws.focus(4)
        #expect(lefts(ws)[3] == 600 + peek, "4 fits beside 3: scrolled, and back within the ends to the outer gap")
        ws.focus(3)
        #expect(lefts(ws)[2] == 200 + peek, "already in view: nothing moves")
    }

    @Test func `On overflow stopping at the ends, centring stops at the ends of the strip`() {
        var ws = strip(5, width: 0.6, center: .onOverflowStopAtEnds)
        #expect(lefts(ws)[4] == 400 + peek, "5 doesn't fit beside 4, but the strip doesn't scroll past its end")
        ws.focus(1)
        #expect(lefts(ws)[0] == -peek, "1 doesn't fit beside 2, but the strip doesn't scroll past its start")
    }

    @Test func `A reloaded config that stops at the ends brings a strip past its end back`() {
        var ws = strip(5, width: 0.6, center: .onOverflow)
        ws.settings.centerFocusedColumn = .onOverflowStopAtEnds
        #expect(lefts(ws)[4] == 400 + peek)
    }
}
