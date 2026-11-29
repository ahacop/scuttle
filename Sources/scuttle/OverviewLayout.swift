import CoreGraphics
import ScuttleIDs

/// Where the overview draws each workspace and window, and how the keys move between them. No AppKit: the panel in
/// Overview.swift draws what this places. Coordinates are the display's own points, top-left origin.
struct OverviewLayout: Equatable {
    struct Row: Equatable {
        let number: WorkspaceNumber
        let space: SpaceID
        /// The windows, each where it is (or will be, tiled) on its display, in the display's own coordinates.
        let windows: [(id: WindowID, frame: CGRect)]

        static func == (a: Row, b: Row) -> Bool {
            a.number == b.number && a.space == b.space && a.windows.map(\.id) == b.windows.map(\.id)
                && a.windows.map(\.frame) == b.windows.map(\.frame)
        }
    }

    /// A window, or a workspace without one to pick.
    enum Target: Equatable {
        case window(WindowID)
        case workspace(row: Int)
    }

    let rows: [Row]
    let size: CGSize
    /// How much smaller than the display each workspace is drawn.
    let scale: CGFloat
    /// Each row's workspace, the display's size scaled, top to bottom in the overview's content, which scrolls to
    /// put the selected row in the middle of the display.
    let viewports: [CGRect]

    static let rowGap: CGFloat = 28
    /// The zoom, as niri's overview has one: the rows are as big as this and scroll, rather than all shrunk to fit,
    /// which left them a sixth of a wide display's size.
    static let zoom: CGFloat = 0.42
    /// How faint a row is drawn when it is a whole row away from the middle, and the floor further out.
    static let fadePerRow: CGFloat = 0.65
    static let faintest: CGFloat = 0.25

    init(rows: [Row], size: CGSize) {
        self.rows = rows
        self.size = size
        scale = min(Self.zoom, 0.9)
        let rowHeight = size.height * scale, width = size.width * scale
        let left = (size.width - width) / 2
        viewports = rows.indices.map { i in
            CGRect(x: left, y: CGFloat(i) * (rowHeight + Self.rowGap), width: width, height: rowHeight)
        }
    }

    /// How far the content is scrolled to put a row in the middle of the display. The first and last rows are
    /// centred too, with nothing above or below them.
    func scroll(toShow row: Int) -> CGFloat {
        guard viewports.indices.contains(row) else { return 0 }
        return viewports[row].midY - size.height / 2
    }

    /// How opaque a row is drawn, scrolled by `scroll`: whole in the middle, fainter the further from it.
    func opacity(of row: Int, scroll: CGFloat) -> CGFloat {
        let viewport = viewports[row]
        let away = abs(viewport.midY - scroll - size.height / 2) / (viewport.height + Self.rowGap)
        return max(Self.faintest, 1 - away * Self.fadePerRow)
    }

    /// Where a window of row `row` is drawn, its strip scrolled sideways by `shift`, positive to the right. Columns
    /// out of the workspace's view fall outside its viewport; the overview clips them there and shows them faint
    /// beside it.
    func tile(_ frame: CGRect, row: Int, shift: CGFloat = 0) -> CGRect {
        let viewport = viewports[row]
        return CGRect(x: viewport.minX + frame.minX * scale + shift, y: viewport.minY + frame.minY * scale,
                      width: frame.width * scale, height: frame.height * scale)
    }

    /// Every window's tile, with its row, each row's strip shifted as `shifts` says (none: as on screen).
    func tiles(shifts: [CGFloat] = []) -> [(id: WindowID, row: Int, rect: CGRect)] {
        rows.enumerated().flatMap { i, row in
            row.windows.map { ($0.id, i, tile($0.frame, row: i, shift: shifts.indices.contains(i) ? shifts[i] : 0)) }
        }
    }

    /// What is under a point: a window's tile, else a row's workspace, else nothing.
    func target(at point: CGPoint, shifts: [CGFloat] = []) -> Target? {
        // The front window first: the last drawn.
        if let hit = tiles(shifts: shifts).reversed().first(where: { $0.rect.contains(point) }) { return .window(hit.id) }
        return viewports.firstIndex { $0.contains(point) }.map { .workspace(row: $0) }
    }

    /// The shift that shows a window whole in its row's viewport, moving the strip as little as it can from
    /// `shift`, as `focus left` and `focus right` scroll the real strip. A window wider than the viewport is shown
    /// from its left edge.
    func shift(toReveal id: WindowID, row: Int, from shift: CGFloat) -> CGFloat {
        guard let frame = rows[row].windows.first(where: { $0.id == id })?.frame else { return shift }
        let viewport = viewports[row], rect = tile(frame, row: row, shift: shift)
        // Half a point either way is a rounding error, not a window out of view.
        if rect.minX < viewport.minX - 0.5 || rect.width > viewport.width + 0.5 { return shift + viewport.minX - rect.minX }
        if rect.maxX > viewport.maxX + 0.5 { return shift - (rect.maxX - viewport.maxX) }
        return shift
    }

    /// How many of a row's windows are wholly out of its viewport, to the left and to the right.
    func hidden(inRow row: Int, shift: CGFloat) -> (left: Int, right: Int) {
        let viewport = viewports[row]
        let rects = rows[row].windows.map { tile($0.frame, row: row, shift: shift) }
        return (rects.filter { $0.maxX <= viewport.minX + 1 }.count, rects.filter { $0.minX >= viewport.maxX - 1 }.count)
    }

    func row(of target: Target) -> Int? {
        switch target {
        case .workspace(let row): rows.indices.contains(row) ? row : nil
        case .window(let id): rows.firstIndex { $0.windows.contains { $0.id == id } }
        }
    }

    /// The targets of a row, left to right: its windows by where their tiles start, or the workspace itself.
    func targets(inRow row: Int) -> [Target] {
        let windows = rows[row].windows.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        return windows.isEmpty ? [.workspace(row: row)] : windows.map { .window($0.id) }
    }

    /// Where an arrow key goes from `target`: along its row, or to the row above or below, to the target nearest it
    /// across as the rows are shifted now. Stays put at an edge.
    func move(_ target: Target, _ direction: OverviewDirection, shifts: [CGFloat] = []) -> Target {
        guard let row = row(of: target) else { return target }
        let here = targets(inRow: row)
        let at = here.firstIndex(of: target) ?? 0
        switch direction {
        case .left: return here[max(at - 1, 0)]
        case .right: return here[min(at + 1, here.count - 1)]
        case .up, .down:
            let next = row + (direction == .up ? -1 : 1)
            guard rows.indices.contains(next) else { return target }
            let x = centreX(of: target, row: row, shifts: shifts)
            // The nearest; of two within half a point of each other, the left one.
            let candidates = targets(inRow: next)
            let distances = candidates.map { abs(centreX(of: $0, row: next, shifts: shifts) - x) }
            let nearest = distances.min()!
            return candidates[distances.firstIndex { $0 <= nearest + 0.5 }!]
        }
    }

    private func centreX(of target: Target, row: Int, shifts: [CGFloat]) -> CGFloat {
        if case .window(let id) = target, let frame = rows[row].windows.first(where: { $0.id == id })?.frame {
            return tile(frame, row: row, shift: shifts.indices.contains(row) ? shifts[row] : 0).midX
        }
        return viewports[row].midX
    }
}

enum OverviewDirection {
    case left, right, up, down
}
