import CoreGraphics

/// Where a window's column stood in the strip and how wide it was, to put the window back there after it has been
/// away for a while, such as in macOS's native full screen.
public struct ColumnPlace: Equatable, Sendable {
    /// The windows of the columns on its left, nearest first.
    var left: [WindowID]
    /// The windows of the columns on its right, nearest first.
    var right: [WindowID]
    var width: Double
    var widthBeforeMaximize: Double?
}

extension Workspace {
    /// Where the window's column is and how wide, nil if it is not tiled here.
    public func place(of id: WindowID) -> ColumnPlace? {
        guard let i = index(of: id) else { return nil }
        return ColumnPlace(left: columns[..<i].reversed().map(\.window), right: columns[(i + 1)...].map(\.window),
                           width: columns[i].width, widthBeforeMaximize: columns[i].widthBeforeMaximize)
    }

    /// Insert a window as a new column where `place` says, at its width, and focus it: right of the nearest of its
    /// left neighbours still here, or else left of the nearest of its right ones. With none of them here, it goes
    /// at the end it was nearer to.
    public mutating func insert(_ id: WindowID, at place: ColumnPlace) {
        guard !contains(id) else { return }
        let index = place.left.lazy.compactMap(index(of:)).first.map { $0 + 1 }
            ?? place.right.lazy.compactMap(index(of:)).first
            ?? (place.left.count <= place.right.count ? 0 : columns.count)
        var column = Column(id, width: place.width)
        column.widthBeforeMaximize = place.widthBeforeMaximize
        columns.insert(column, at: index)
        focus(id)
    }
}
