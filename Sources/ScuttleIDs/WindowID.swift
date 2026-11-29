/// A window, by its WindowServer window number. A type of its own so that a window is never taken for a Space, a
/// process or a workspace number.
///
/// "No window" is `nil`, never 0: the window server and Accessibility answer 0 for none, and `init(nonZero:)`
/// turns that into nil where it comes in. Ids are reused once a window is gone.
public struct WindowID: RawRepresentable, Hashable, Sendable, Comparable, Codable, CustomStringConvertible,
    ExpressibleByIntegerLiteral {
    public let rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public init(_ rawValue: UInt32) { self.rawValue = rawValue }
    /// From a count or an index, as tests number their windows.
    public init(_ value: some BinaryInteger) { rawValue = UInt32(value) }

    /// A literal 0 is a mistake for `nil`, and stops here rather than passing for a window.
    public init(integerLiteral value: UInt32) {
        precondition(value != 0, "0 is not a window id; no window is nil")
        rawValue = value
    }

    /// Nil for 0, the window server's "none".
    public init?(nonZero rawValue: UInt32) {
        guard rawValue != 0 else { return nil }
        self.rawValue = rawValue
    }

    public static func < (a: WindowID, b: WindowID) -> Bool { a.rawValue < b.rawValue }

    /// The bare number, as logs, queries and `debug-state` print it.
    public var description: String { "\(rawValue)" }

    /// Coded as the bare number, which is what the recovery journal holds.
    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(UInt32.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
