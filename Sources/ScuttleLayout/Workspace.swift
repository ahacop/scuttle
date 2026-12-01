import CoreGraphics

/// One Space's tiling state: the strip of columns, focus and fullscreen, laid out in a `frame` by its `settings`.
public struct Workspace: Equatable, Sendable {
    /// Where a workspace is laid out: what its display gives it. All of it changes together, when the display
    /// does.
    public struct Frame: Equatable, Sendable {
        /// The Space's visible rect, top-left origin.
        public var bounds: CGRect
        public var gaps: Gaps
        /// The edges of `bounds` with another display beyond them, where a window cannot hang over.
        public var walls: Set<Side>

        public init(bounds: CGRect, gaps: Gaps = .zero, walls: Set<Side> = []) {
            self.bounds = bounds
            self.gaps = gaps
            self.walls = walls
        }
    }

    /// How a workspace sizes its windows: what the config says of it. Widths are shares of the width inside the
    /// outer gaps.
    public struct Settings: Equatable, Sendable {
        /// The width of a new column.
        public var columnWidth: Double
        /// The widths `switch-preset-column-width` steps through, narrowest first. niri's by default.
        public var presetColumnWidths: [Double]
        /// The share a fullscreen window takes, centred. 1 fills the width.
        public var fullscreenWidth: Double
        /// A lone window's share, or nil to keep using the fullscreen width.
        public var loneWindowWidth: Double?
        /// When focusing a column centres it.
        public var centerFocusedColumn: CenterFocusedColumn

        public init(columnWidth: Double = 0.5, presetColumnWidths: [Double] = [0.33333, 0.5, 0.66667],
                    fullscreenWidth: Double = 1, loneWindowWidth: Double? = nil,
                    centerFocusedColumn: CenterFocusedColumn = .never) {
            self.columnWidth = columnWidth
            self.presetColumnWidths = presetColumnWidths
            self.fullscreenWidth = fullscreenWidth
            self.loneWindowWidth = loneWindowWidth
            self.centerFocusedColumn = centerFocusedColumn
        }
    }

    public var frame: Frame
    /// A new default column width, as on another display or after a config reload, is taken by the columns that
    /// had the old one: those were never given a width of their own.
    public var settings: Settings {
        didSet {
            let old = oldValue.columnWidth
            guard abs(settings.columnWidth - old) > 1e-9 else { return }
            for i in columns.indices {
                if abs(columns[i].width - old) < 1e-9 {
                    columns[i].width = settings.columnWidth
                    columns[i].widthBeforeMaximize = nil
                } else if let before = columns[i].widthBeforeMaximize, abs(before - old) < 1e-9 {
                    columns[i].widthBeforeMaximize = settings.columnWidth
                }
            }
        }
    }
    public var bounds: CGRect { frame.bounds }
    public var gaps: Gaps { frame.gaps }
    var walls: Set<Side> { frame.walls }
    var columnWidth: Double { settings.columnWidth }
    var presetColumnWidths: [Double] { settings.presetColumnWidths }
    var fullscreenWidth: Double { settings.fullscreenWidth }
    var loneWindowWidth: Double? { settings.loneWindowWidth }
    /// The strip: its columns left to right, possibly none.
    public internal(set) var columns: [Column] = []
    /// The focused window, if any.
    public internal(set) var focused: WindowID?
    /// Whether the focused window is shown fullscreen over the strip. Focusing another window or any layout
    /// command ends it.
    var isFullscreen = false
    /// The window shown fullscreen over the strip, if any.
    public var fullscreen: WindowID? { isFullscreen ? focused : nil }
    /// How far the strip is scrolled, in points from its start. The layout clamps it, unless `scrollsPastEnds`.
    var scrollOffset: CGFloat = 0
    /// Whether `scrollOffset` was left past an end of the strip on purpose: `center-focused-column = on-overflow`
    /// centred the first or last column, which leaves empty space beside it, as in niri.
    var scrollsPastEnds = false

    /// An empty workspace.
    public init(frame: Frame, settings: Settings = Settings()) {
        self.frame = frame
        self.settings = settings
    }

    /// An empty workspace with the default settings and no walls.
    public init(bounds: CGRect, gaps: Gaps = .zero) {
        self.init(frame: Frame(bounds: bounds, gaps: gaps))
    }

    /// All windows, left to right: one per column.
    public var windows: [WindowID] { columns.map(\.window) }

    /// Whether the window is tiled here.
    public func contains(_ id: WindowID) -> Bool { index(of: id) != nil }

    /// The index of the window's column.
    func index(of id: WindowID) -> Int? { columns.firstIndex { $0.window == id } }

    /// The window's column.
    public func column(of id: WindowID) -> Column? { index(of: id).map { columns[$0] } }

    /// Insert a window as a new column right of the focused one, and focus it.
    public mutating func insert(_ id: WindowID) {
        guard !contains(id) else { return }
        insertColumn(id)
        focus(id)
    }

    /// Remove a window and its column. If it was focused, focus moves to the column that takes its place: the one
    /// that was on its right, or at the end of the strip the one on its left.
    public mutating func remove(_ id: WindowID) {
        guard let index = index(of: id) else { return }
        columns.remove(at: index)
        if focused == id {
            isFullscreen = false
            focused = nil
            if !columns.isEmpty { focus(columns[min(index, columns.count - 1)].window) }
        }
    }

    /// Put `new` in `old`'s column, keeping its width, focus and fullscreen: another tab of the same native tab
    /// group became the one shown. The old window's size limits go with it. Does nothing if `old` is not here or
    /// `new` already is.
    public mutating func replace(_ old: WindowID, with new: WindowID) {
        guard let index = index(of: old), !contains(new) else { return }
        columns[index].window = new
        columns[index].minimumWidth = nil
        columns[index].maximumWidth = nil
        if focused == old { focused = new }
    }

    /// Give each window the narrowest and widest it goes, where known, and forget the limits of those not listed.
    /// False when nothing changed.
    @discardableResult
    public mutating func setWidthLimits(minimum: [WindowID: CGFloat], maximum: [WindowID: CGFloat]) -> Bool {
        let before = columns
        for i in columns.indices {
            columns[i].minimumWidth = minimum[columns[i].window]
            columns[i].maximumWidth = maximum[columns[i].window]
        }
        return columns != before
    }

    /// Focus a window and scroll its column into view. Ends fullscreen unless it is the fullscreen window.
    public mutating func focus(_ id: WindowID) {
        guard contains(id) else { return }
        let previous = focused
        if focused != id { isFullscreen = false }
        focused = id
        reveal(id, from: previous)
    }

    /// Scrolls as little as shows the focused column whole again, after its width or a neighbour's changed for
    /// another reason than a command: a window's size limits becoming known.
    public mutating func revealFocused() {
        if let focused { reveal(focused) }
    }

    /// Focus the neighbour on `side`. At the edge, `wrapping` focuses the window at the opposite edge
    /// instead. Returns false when there is nothing to focus.
    @discardableResult
    public mutating func focus(_ side: Side, wrapping: Bool = false) -> Bool {
        guard let focused,
              let target = neighbor(of: focused, side) ?? (wrapping ? edgeWindow(side.opposite) : nil),
              target != focused else { return false }
        focus(target)
        return true
    }

    /// The window at the `side` edge: the first or last column.
    public func edgeWindow(_ side: Side) -> WindowID? {
        side == .left ? columns.first?.window : columns.last?.window
    }

    /// Give every column the default width.
    public mutating func balanceSizes() {
        isFullscreen = false
        for i in columns.indices {
            columns[i].width = columnWidth
            columns[i].widthBeforeMaximize = nil
        }
        if let focused { reveal(focused) }
    }

    /// Toggle fullscreen for the focused window. The strip is not changed.
    public mutating func toggleFullscreen() {
        if focused != nil { isFullscreen.toggle() }
    }

    /// Frames and stacking for every window. A fullscreen window covers the bounds minus outer gaps, narrowed to
    /// `fullscreenWidth` and centred, and comes first; a lone window uses `loneWindowWidth` when set.
    /// Scrolled-out windows are parked where macOS lets them be, see `parked(_:)`.
    /// As `layout()`, with the columns out of view where the strip has them rather than parked against the display's
    /// edges, each `peek` showing: what the overview draws, so each column is in its own place.
    public func unparkedLayout() -> Layout {
        var result = layout()
        for (id, frame) in stripLayout().frames where id != fullscreen && result.frames[id] == parked(frame) {
            result.frames[id] = frame
        }
        return result
    }

    public func layout() -> Layout {
        var result = stripLayout()
        result.frames = result.frames.mapValues(parked)
        let whole = gaps.inset(bounds)
        if let fullscreen {
            result.frames[fullscreen] = narrowed(whole, to: fullscreenWidth)
            result.order = [fullscreen] + result.order.filter { $0 != fullscreen }
        } else if result.frames.count == 1, let (id, frame) = result.frames.first, frame.isClose(to: whole, within: 1) {
            // Alone and filling the workspace.
            result.frames[id] = narrowed(frame, to: loneWindowWidth ?? fullscreenWidth)
        }
        return result
    }

    /// Keep the window centred within its original frame when narrowing it.
    private func narrowed(_ frame: CGRect, to share: Double) -> CGRect {
        guard share < 1 else { return frame }
        let width = (frame.width * share).rounded()
        return CGRect(x: frame.minX + ((frame.width - width) / 2).rounded(), y: frame.minY, width: width, height: frame.height)
    }
}
