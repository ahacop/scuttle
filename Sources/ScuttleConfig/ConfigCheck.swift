/// A problem `scuttle doctor` found in a config that still parsed.
public struct ConfigFinding: Equatable, CustomStringConvertible {
    public enum Level: String { case error, warning }
    public let level: Level
    public let message: String

    public var description: String { "\(level.rawValue): \(message)" }
}

/// Checks a parsed config beyond what parsing guarantees: some bindings, and no `[workspace.N]` table past the
/// last workspace. Commands are not checked here: one that does not parse fails the load.
public func checkConfig(_ config: Config) -> [ConfigFinding] {
    var findings: [ConfigFinding] = []
    if config.bindings.bindings.isEmpty {
        findings.append(.init(level: .warning, message: "no [bindings]: no key bindings are active"))
    }
    // Harmless, so parsing accepts it; but a typo or a lowered `workspaces` leaves settings that never apply.
    for number in config.workspaceLayouts.keys.sorted() where number.rawValue > config.workspaces {
        findings.append(.init(level: .warning, message: "workspace.\(number): past the last workspace (\(config.workspaces)), so it does nothing"))
    }
    return findings
}
