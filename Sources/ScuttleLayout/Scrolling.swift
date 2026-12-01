import CoreGraphics

// The scrolling layout, after niri's: a row of columns, one window each and as tall as the screen,
// each as wide as its own share of the screen whatever the number of columns, so the row runs past the
// screen edges and scrolls to keep the focused column in view. Columns that fit, a lone one too, start at the left
// outer gap, as niri lays them out, and focusing a column scrolls just far enough to show it whole, unless
// `center-focused-column` centres it.
//
// macOS cannot clip another app's window at the screen edge, so a window scrolled out of view is parked
// instead: on an edge with nothing beyond it, it hangs off the screen with `peek` points left on, in a gutter
// the columns keep an inner gap clear of; on an edge with another display beyond it, it stops flush at the
// border, behind the columns in view, so it never shows on the other display.

extension Workspace {
    /// How much of a parked window stays on screen. The WindowServer takes any position that leaves a little of
    /// a window on screen, but pulls one asked to go wholly off back until 40 points show.
    static let peek: CGFloat = 25

    /// Narrowest a column can be resized to, as a share of the screen.
    static let minimumColumnWidth = 0.1

    /// Put a window in a new column right of the focused one, at the default width.
    mutating func insertColumn(_ id: WindowID) {
        let index = focused.flatMap(index(of:)).map { $0 + 1 } ?? columns.count
        columns.insert(Column(id, width: columnWidth), at: index)
    }

    /// Give column `index` the width `share`, kept between the narrowest a column goes and the whole screen.
    mutating func setWidth(ofColumn index: Int, _ share: Double) {
        columns[index].width = min(max(share, Self.minimumColumnWidth), 1)
    }

    /// Where the columns go: inside the outer gaps, and with more than one column also clear of the parked
    /// windows' gutter on each side without a wall, by half an inner gap, which with a column's own half makes
    /// a whole one. Column widths are shares of its width.
    var stripArea: CGRect {
        let area = gaps.inset(bounds)
        guard columns.count > 1 else { return area }
        let clear = Self.peek + gaps.inner / 2
        let left = walls.contains(.left) ? 0 : max(clear - gaps.left, 0)
        let right = walls.contains(.right) ? 0 : max(clear - gaps.right, 0)
        return CGRect(x: area.minX + left, y: area.minY, width: area.width - left - right, height: area.height)
    }

    /// Each column's start and width in points along the strip, from its left edge. Half an inner gap is part
    /// of a column on each side that has a neighbour, so neighbours end up a whole gap apart. Each column is its
    /// share of the screen, shrunk to its window's maximum width and grown to fit its minimum, which wins where
    /// the two disagree.
    func columnSpans(in area: CGRect) -> [(start: CGFloat, width: CGFloat)] {
        let count = columns.count, gap = gaps.inner
        var start: CGFloat = 0
        return columns.enumerated().map { i, column in
            let insets = (i > 0 ? gap / 2 : 0) + (i < count - 1 ? gap / 2 : 0)
            let minimum = column.minimumWidth ?? 0
            let maximum = column.maximumWidth.flatMap { $0 > 0 ? $0 : nil } ?? .greatestFiniteMagnitude
            let width = max(min((area.width * CGFloat(column.width)).rounded(), maximum + insets), minimum + insets)
            defer { start += width }
            return (start, width)
        }
    }

    /// The scroll offset the layout uses. The strip never scrolls past either end, and the column at an end
    /// reaches into the gutter there, which nothing is parked in, out to the outer gap. A strip that fits
    /// between the outer gaps starts at the left one, so changing a column's width never moves the first column.
    ///
    /// With `center-focused-column = always`, the focused column is centred whatever the scroll offset says,
    /// past the ends of the strip too, as niri does.
    func offset(for spans: [(start: CGFloat, width: CGFloat)], in area: CGRect) -> CGFloat {
        if settings.centerFocusedColumn == .always, let index = focused.flatMap(index(of:)) {
            return centered(index, spans, in: area)
        }
        if scrollsPastEnds, settings.centerFocusedColumn == .onOverflow { return scrollOffset }
        return clamped(scrollOffset, spans, in: area)
    }

    /// `offset` kept from scrolling past either end of the strip.
    private func clamped(_ offset: CGFloat, _ spans: [(start: CGFloat, width: CGFloat)], in area: CGRect) -> CGFloat {
        let total = spans.last.map { $0.start + $0.width } ?? 0, inset = gaps.inset(bounds)
        let first = area.minX - inset.minX, last = total - area.width - (inset.maxX - area.maxX)
        guard first < last else { return first }
        return min(max(offset, first), last)
    }

    /// Scroll as little as shows the window's column whole, as Hyprland's `fit` does. A column wider than the
    /// screen is centred, and so is the column `center-focused-column` asks to be: every one with `always`, and
    /// with `on-overflow` one that doesn't fit on screen beside its neighbour towards `previous`, the window focused
    /// before it.
    mutating func reveal(_ id: WindowID, from previous: WindowID? = nil) {
        guard let index = index(of: id) else { return }
        let area = stripArea, spans = columnSpans(in: area), column = spans[index]
        let current = offset(for: spans, in: area)
        if column.width > area.width {
            scrollOffset = column.start - (area.width - column.width) / 2
            scrollsPastEnds = false
        } else if centers(index, after: previous, spans, in: area) {
            scrollOffset = centered(index, spans, in: area)
            scrollsPastEnds = settings.centerFocusedColumn == .onOverflow
        } else {
            scrollOffset = min(max(current, column.start + column.width - area.width), column.start)
            // Past an end, the strip stays there while nothing needs scrolling, as niri leaves it; the next scroll
            // brings it back within the ends, so an end column reaches the outer gap again.
            if scrollOffset != current { scrollsPastEnds = false }
        }
    }

    /// Whether `center-focused-column` centres column `index` on focusing it after `previous`.
    private func centers(_ index: Int, after previous: WindowID?, _ spans: [(start: CGFloat, width: CGFloat)],
                         in area: CGRect) -> Bool {
        switch settings.centerFocusedColumn {
        case .never: return false
        case .always: return true
        case .onOverflow, .onOverflowStopAtEnds:
            // As niri: not the previous column itself but the target's neighbour on the side focus came from, so a
            // jump from far away centres only a column that doesn't fit beside that neighbour.
            guard let previous = previous.flatMap(index(of:)), previous != index else { return false }
            let other = previous > index ? min(index + 1, columns.count - 1) : max(index - 1, 0)
            let (a, b) = (spans[index], spans[other])
            return max(a.start + a.width, b.start + b.width) - min(a.start, b.start) > area.width
        }
    }

    /// The scroll offset that puts column `index`'s window in the middle of the display inside the outer gaps.
    /// The half gaps a column's span carries beside a neighbour are left out, so the window itself is centred.
    private func centered(_ index: Int, _ spans: [(start: CGFloat, width: CGFloat)], in area: CGRect) -> CGFloat {
        let gap = gaps.inner, span = spans[index]
        let lead = index > 0 ? gap / 2 : 0, trail = index < columns.count - 1 ? gap / 2 : 0
        let window = (start: span.start + lead, width: span.width - lead - trail)
        return area.minX + window.start + window.width / 2 - gaps.inset(bounds).midX
    }

    /// The strip laid out at the current scroll offset, windows anywhere along it, on screen or not. The focused
    /// column comes first in the stacking, then the others by distance from it.
    func stripLayout() -> Layout {
        var result = Layout()
        let area = stripArea, spans = columnSpans(in: area), offset = offset(for: spans, in: area)
        let gap = gaps.inner, last = columns.count - 1
        let front = focused.flatMap(index(of:)) ?? 0
        for i in columns.indices.sorted(by: { (abs($0 - front), $0) < (abs($1 - front), $1) }) {
            let span = spans[i]
            let lead = i > 0 ? gap / 2 : 0, trail = i < last ? gap / 2 : 0
            let x = area.minX + span.start - offset
            let (a, b) = ((x + lead).rounded(), (x + span.width - trail).rounded())
            result.frames[columns[i].window] = CGRect(x: a, y: area.minY, width: b - a, height: area.height)
            result.order.append(columns[i].window)
        }
        return result
    }

    /// Where a window of the strip goes on screen: where the strip puts it while at least `peek` of it is on
    /// screen, so a neighbour of the columns in view stays a gap from them, else hanging off the edge with `peek`
    /// left on, under that neighbour. At a wall it stays wholly on screen instead, behind the columns.
    func parked(_ frame: CGRect) -> CGRect {
        var x = frame.minX
        x = min(x, walls.contains(.right) ? bounds.maxX - frame.width : bounds.maxX - Self.peek)
        x = max(x, walls.contains(.left) ? bounds.minX : bounds.minX + Self.peek - frame.width)
        return CGRect(x: x, y: frame.minY, width: frame.width, height: frame.height)
    }

    /// Whether the strip shows the whole window now.
    public func isInView(_ id: WindowID) -> Bool {
        guard let frame = stripLayout().frames[id] else { return true }
        return frame.minX >= bounds.minX - 1 && frame.maxX <= bounds.maxX + 1
    }

    /// Grow (positive) or shrink the focused window's column by `delta` points. False when nothing visibly changed.
    mutating func resizeColumn(by delta: CGFloat) -> Bool {
        guard let focused, let column = index(of: focused) else { return false }
        let old = columns[column].width
        let (before, offset) = (stripLayout(), scrollOffset)
        setWidth(ofColumn: column, old + Double(delta / stripArea.width))
        reveal(focused)
        // A step the minimum sizes swallow whole is undone, so the width does not drift out of sight.
        guard stripLayout() == before else { return true }
        setWidth(ofColumn: column, old)
        scrollOffset = offset
        return false
    }

    /// `switch-preset-column-width`: give the focused window's column the first preset wider than it is now, or
    /// the first preset when it is as wide as the widest already, as niri does. Ends fullscreen. False when nothing
    /// changed.
    @discardableResult
    public mutating func switchPresetColumnWidth() -> Bool {
        guard let focused, let column = index(of: focused), let first = presetColumnWidths.first else {
            return false
        }
        let current = columns[column].width
        let next = presetColumnWidths.first { $0 > current + 0.001 } ?? first
        // Ending fullscreen counts as a change: the column's width shows again.
        let wasFullscreen = isFullscreen
        isFullscreen = false
        guard abs(next - current) > 1e-9 else { return wasFullscreen }
        columns[column].widthBeforeMaximize = nil
        setWidth(ofColumn: column, next)
        reveal(focused)
        return true
    }

    /// `maximize-column`: widen the focused window's column to the whole screen, or give a column already that
    /// wide back the width it had before. The column stays in the strip. From fullscreen, it ends fullscreen and
    /// maximizes. False when there is no column.
    @discardableResult
    public mutating func toggleMaximizedColumn() -> Bool {
        guard let focused, let column = index(of: focused) else { return false }
        let current = columns[column].width
        // From fullscreen, which hides the column's width, maximizing is what the window is asked for.
        if isFullscreen {
            isFullscreen = false
            if current >= 1 - 1e-9 { reveal(focused); return true }
        }
        if current >= 1 - 1e-9 {
            // Without a narrower width to go back to, as for a new column where the default is the whole width,
            // the widest preset narrower than that.
            let narrower = { (width: Double) in width < 1 - 1e-9 ? width : nil }
            let restored = columns[column].widthBeforeMaximize.flatMap(narrower) ?? narrower(columnWidth)
                ?? presetColumnWidths.last { $0 < 1 - 1e-9 }
            columns[column].widthBeforeMaximize = nil
            guard let restored else { reveal(focused); return true }
            setWidth(ofColumn: column, restored)
        } else {
            columns[column].widthBeforeMaximize = current
            setWidth(ofColumn: column, 1)
        }
        reveal(focused)
        return true
    }
}
