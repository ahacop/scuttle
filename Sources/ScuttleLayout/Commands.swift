import CoreGraphics

/// Commands that take a side, and resize. Each returns false when there was nothing to do.
extension Workspace {
    /// The window beside `id` on `side`: the next column that way.
    public func neighbor(of id: WindowID, _ side: Side) -> WindowID? {
        guard let column = index(of: id) else { return nil }
        let other = column + side.step
        return columns.indices.contains(other) ? columns[other].window : nil
    }

    /// The window a trackpad swipe toward `side` focuses: the column beside the focused one. Nil at the edge,
    /// where the swipe is macOS's again.
    public func swipeTarget(_ side: Side) -> WindowID? {
        focused.flatMap { neighbor(of: $0, side) }
    }

    /// Swap two windows' places in the strip, each keeping its own width. Focus stays where it was.
    @discardableResult
    public mutating func swap(_ first: WindowID, _ second: WindowID) -> Bool {
        guard first != second, let a = index(of: first), let b = index(of: second) else { return false }
        columns.swapAt(a, b)
        if let focused { focus(focused) }
        return true
    }

    /// Move the focused window's column one step to `side`, swapping it with its neighbour.
    @discardableResult
    public mutating func move(_ side: Side) -> Bool {
        isFullscreen = false
        guard let focused, let column = index(of: focused) else { return false }
        let other = column + side.step
        guard columns.indices.contains(other) else { return false }
        columns.swapAt(column, other)
        focus(focused)
        return true
    }

    /// Widen (positive) or narrow the focused window's column by `delta` points. False when nothing visibly changed.
    @discardableResult
    public mutating func resize(by delta: CGFloat) -> Bool {
        isFullscreen = false
        return resizeColumn(by: delta)
    }
}
