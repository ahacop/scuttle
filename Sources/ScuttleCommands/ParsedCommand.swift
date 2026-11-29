/// A command as it was written, with what it parses to: what the config holds for a binding, a rule or a hook.
/// One that does not parse cannot be made, so anything that holds these can run them without looking again.
public struct ParsedCommand: Equatable, Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    /// The text as written, for the menu and for log lines.
    public let text: String
    public let command: Command

    public init(_ text: String) throws(CommandError) {
        self.text = text
        command = try Command.parse(text)
    }

    /// For commands written in the source, which are known to parse. One that does not stops here.
    public init(stringLiteral text: String) {
        do {
            try self.init(text)
        } catch {
            preconditionFailure("\(error)")
        }
    }

    public var description: String { text }
}
