/// A display, by the UUID macOS gives it, which stays the same across reconnects. A type of its own so that a
/// display is never taken for its name, a config pattern or any other string.
public struct DisplayID: RawRepresentable, Hashable, Sendable, Comparable, CustomStringConvertible,
    ExpressibleByStringInterpolation {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public static func < (a: DisplayID, b: DisplayID) -> Bool { a.rawValue < b.rawValue }

    /// The bare UUID, as logs and `debug-state` print it.
    public var description: String { rawValue }
}
