import CoreGraphics
import ScuttleIDs
import Testing
@testable import scuttle

struct OverviewLayoutTests {
    private let display = CGSize(width: 3840, height: 1600)

    /// Workspace 1 with three half-width columns, the third scrolled out of view; 2 empty; 3 with one window.
    private func layout() -> OverviewLayout {
        OverviewLayout(rows: [
            .init(number: WorkspaceNumber(1), space: 11, windows: [
                (WindowID(1), CGRect(x: 0, y: 30, width: 1920, height: 1570)),
                (WindowID(2), CGRect(x: 1920, y: 30, width: 1920, height: 1570)),
                (WindowID(3), CGRect(x: 3840, y: 30, width: 1920, height: 1570)),
            ]),
            .init(number: WorkspaceNumber(2), space: 12, windows: []),
            .init(number: WorkspaceNumber(3), space: 13, windows: [(WindowID(4), CGRect(x: 960, y: 30, width: 1920, height: 1570))]),
        ], size: display)
    }

    @Test func theSelectedRowIsCentredAndTheOthersFadeWithDistance() {
        let layout = layout()
        #expect(layout.scale == OverviewLayout.zoom)
        #expect(zip(layout.viewports, layout.viewports.dropFirst()).allSatisfy { $0.maxY < $1.minY })
        for row in 0..<3 {
            let scroll = layout.scroll(toShow: row)
            #expect(abs(layout.viewports[row].midY - scroll - display.height / 2) < 0.5)
            #expect(layout.opacity(of: row, scroll: scroll) == 1)
        }
        let scroll = layout.scroll(toShow: 1)
        #expect(layout.opacity(of: 0, scroll: scroll) < 1)
        #expect(layout.opacity(of: 0, scroll: scroll) >= OverviewLayout.faintest)
        #expect(layout.opacity(of: 0, scroll: layout.scroll(toShow: 2)) == OverviewLayout.faintest)
    }

    @Test func aColumnOutOfViewIsHiddenAndRevealedByShiftingItsRowJustEnough() {
        let layout = layout()
        let viewport = layout.viewports[0]
        // As on screen: window 3 is wholly past the right edge.
        #expect(layout.tiles().first { $0.id == 3 }!.rect.minX >= viewport.maxX - 0.5)
        #expect(layout.hidden(inRow: 0, shift: 0) == (left: 0, right: 1))
        let shift = layout.shift(toReveal: 3, row: 0, from: 0)
        let revealed = layout.tile(CGRect(x: 3840, y: 30, width: 1920, height: 1570), row: 0, shift: shift)
        #expect(abs(revealed.maxX - viewport.maxX) < 0.5)
        #expect(layout.hidden(inRow: 0, shift: shift) == (left: 1, right: 0))
        // Back to the first: shown from its left edge again.
        #expect(abs(layout.shift(toReveal: 1, row: 0, from: shift)) < 0.5)
        // Already whole: no shift.
        #expect(layout.shift(toReveal: 2, row: 0, from: 0) == 0)
    }

    @Test func arrowsMoveAlongARowAndStopAtItsEnds() {
        let layout = layout()
        #expect(layout.move(.window(1), .right) == .window(2))
        #expect(layout.move(.window(3), .right) == .window(3))
        #expect(layout.move(.window(1), .left) == .window(1))
        #expect(layout.move(.window(1), .up) == .window(1))
    }

    @Test func downGoesToTheNearestTargetInTheNextRow() {
        let layout = layout()
        // Workspace 2 has no window: it is picked as a workspace.
        #expect(layout.move(.window(2), .down) == .workspace(row: 1))
        #expect(layout.move(.workspace(row: 1), .down) == .window(4))
        #expect(layout.move(.window(4), .up) == .workspace(row: 1))
        // From a workspace, the window nearest the middle; of two as near, the left one.
        #expect(layout.move(.workspace(row: 1), .up) == .window(1))
    }

    @Test func upAndDownGoByWhereTheRowsAreShiftedNow() {
        let layout = layout()
        // Window 5 on the right half of the workspace below workspace 1. Workspace 1 shifted to show window 3: it sits where window 2
        // did, and is the one above window 5.
        let shifted = OverviewLayout(rows: [layout.rows[0], OverviewLayout.Row(
            number: WorkspaceNumber(2), space: 12, windows: [(WindowID(5), CGRect(x: 1920, y: 30, width: 1920, height: 1570))])],
            size: display)
        var shifts: [CGFloat] = [shifted.shift(toReveal: 3, row: 0, from: 0), 0]
        #expect(shifted.move(.window(5), .up, shifts: shifts) == .window(3))
        shifts[0] = 0
        #expect(shifted.move(.window(5), .up, shifts: shifts) == .window(2))
    }

    @Test func aClickPicksTheWindowUnderIt() {
        let layout = layout()
        let tile = layout.tiles().first { $0.id == 2 }!.rect
        #expect(layout.target(at: CGPoint(x: tile.midX, y: tile.midY)) == .window(2))
        #expect(layout.target(at: CGPoint(x: layout.viewports[1].midX, y: layout.viewports[1].midY)) == .workspace(row: 1))
        #expect(layout.target(at: CGPoint(x: -10, y: -10)) == nil)
    }
}
