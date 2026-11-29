/// A workspace, by its number: 1 for the first, counted across displays. A type of its own so that a workspace
/// number is never taken for a display's number, an index or a count, all of which are small integers too.
public struct WorkspaceNumber: RawRepresentable, Hashable, Sendable, Comparable, CustomStringConvertible,
    ExpressibleByIntegerLiteral {
    public let rawValue: Int

    public init(rawValue: Int) { self.rawValue = rawValue }
    public init(_ rawValue: Int) { self.rawValue = rawValue }
    public init(integerLiteral value: Int) { rawValue = value }

    /// Workspaces 1 through `count`, none for a count of 0 or less.
    public static func all(upTo count: Int) -> [WorkspaceNumber] {
        count < 1 ? [] : (1...count).map { WorkspaceNumber(rawValue: $0) }
    }

    public static func < (a: WorkspaceNumber, b: WorkspaceNumber) -> Bool { a.rawValue < b.rawValue }

    /// The bare number, as commands, hooks and logs print it.
    public var description: String { "\(rawValue)" }
}
