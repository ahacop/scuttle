/// A native Space, by the id the window server gives it. A type of its own so that a Space is never taken for a
/// window id, a workspace number or a time, all of which are integers too.
///
/// "No Space" is `nil`, never 0: the window server answers 0 for a window on no Space, and `init(nonZero:)` turns
/// that into nil where it comes in.
public struct SpaceID: RawRepresentable, Hashable, Sendable, CustomStringConvertible, ExpressibleByIntegerLiteral {
    public let rawValue: UInt64

    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public init(_ rawValue: UInt64) { self.rawValue = rawValue }
    public init(integerLiteral value: UInt64) { rawValue = value }

    /// Nil for 0, the window server's "none".
    public init?(nonZero rawValue: UInt64) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }

    /// The bare number, as logs, hooks and `debug-state` print it.
    public var description: String { "\(rawValue)" }
}
