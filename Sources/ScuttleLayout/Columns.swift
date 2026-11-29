import CoreGraphics

// What a strip of columns is made of: window ids, columns and directions. No AppKit here.

/// Opaque window identifier, the WindowServer window number.
public typealias WindowID = UInt32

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

/// A direction for focus, displays and swipes. The strip runs left to right; up and down only ever lead to
/// another display or Space.
public enum Direction: Equatable, Sendable {
    case left, right, up, down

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
