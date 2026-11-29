import CoreGraphics
@_exported import ScuttleIDs

// What a strip of columns is made of: window ids, columns and directions. No AppKit here.

/// One column of the strip: one window, as tall as the strip, and everything about its width.
public struct Column: Equatable, Sendable {
    /// The window the column shows.
    public internal(set) var window: WindowID
    /// The column's width, as a share of the strip's width.
    public internal(set) var width: Double
    /// The width the column had before `maximize-column` widened it.
    var widthBeforeMaximize: Double?
    /// The narrowest the window goes: what its app says, or a width it refused to go below. The column grows to it.
    public internal(set) var minimumWidth: CGFloat?
    /// The widest the window goes, where its app says. The column shrinks to it.
    public internal(set) var maximumWidth: CGFloat?

    init(_ window: WindowID, width: Double) {
        self.window = window
        self.width = width
    }
}

/// An axis, for finding displays in line with each other.
public enum Orientation: Equatable, Sendable {
    case horizontal, vertical
}

/// One of the two ways along a strip, which runs left to right: where a neighbouring column is, which edge of
/// the strip, which edge of a display. Everything inside a workspace takes a side, so "up" and "down" cannot
/// be asked of it.
public enum Side: Equatable, Sendable {
    case left, right

    /// The other side.
    public var opposite: Side { self == .left ? .right : .left }
    /// How far along the strip one step to this side is: 1 to the right, the way column indices grow.
    var step: Int { self == .right ? 1 : -1 }
}

/// When focusing a column centres it on the display, as niri's `center-focused-column`.
public enum CenterFocusedColumn: String, CaseIterable, Sendable {
    /// Scroll as little as shows the column whole.
    case never
    /// Keep the focused column centred, the first and last too, past the ends of the strip.
    case always
    /// Centre a column that doesn't fit on the display beside its neighbour on the side focus came from, the first
    /// and last too, past the ends of the strip, as niri does.
    case onOverflow = "on-overflow"
    /// As `onOverflow`, but the strip doesn't scroll past either end, so a centred first or last column stops at
    /// the display's edge.
    case onOverflowStopAtEnds = "on-overflow-stop-at-ends"
}

/// A direction for `focus` and displays. Left and right are also sides of a strip; up and down only ever lead
/// to another display.
public enum Direction: Equatable, Sendable {
    case left, right, up, down

    /// The side of a strip this direction is, nil for up and down.
    public var side: Side? {
        switch self {
        case .left: .left
        case .right: .right
        case .up, .down: nil
        }
    }

    /// The axis this direction moves along.
    public var orientation: Orientation { self == .left || self == .right ? .horizontal : .vertical }
    /// True for right and down. Right is the direction of increasing column index.
    public var isForward: Bool { self == .right || self == .down }
    /// The direction pointing the other way.
    public var opposite: Direction {
        switch self {
        case .left: .right
        case .right: .left
        case .up: .down
        case .down: .up
        }
    }
}
