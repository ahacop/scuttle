import Foundation
import ScuttleCommands

/// A regex from the config, compiled once when the config loads: a rule is matched against every window, and
/// border rules again whenever a border is drawn. Searched case-insensitively, anywhere in the text.
public struct Pattern: Equatable, @unchecked Sendable, CustomStringConvertible, ExpressibleByStringLiteral {
    /// The regex as written.
    public let source: String
    private let regex: NSRegularExpression

    /// Nil for text that is not a regex.
    public init?(_ source: String) {
        guard let regex = try? NSRegularExpression(pattern: source, options: .caseInsensitive) else { return nil }
        self.source = source
        self.regex = regex
    }

    /// For patterns written in the source, which are known to compile. One that does not stops here.
    public init(stringLiteral source: String) {
        guard let pattern = Pattern(source) else { preconditionFailure("'\(source)' is not a valid regex") }
        self = pattern
    }

    /// Whether the pattern is found in `text`. Never in no text at all.
    public func matches(_ text: String?) -> Bool {
        guard let text else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public static func == (a: Pattern, b: Pattern) -> Bool { a.source == b.source }
    public var description: String { source }
}

/// Conditions shared by placement and decoration rules. Every supplied selector must match.
/// Regexes are case-insensitive searches; app-id is exact. Missing identifiers never match a
/// positive selector and never trigger an exclusion.
public struct WindowMatcher: Equatable {
    public var appId: String?
    public var appIdRegex: Pattern?
    public var appName: Pattern?
    public var title: Pattern?
    public var windowIdentifier: Pattern?
    public var excludeWindowIdentifier: Pattern?
    public var kind: WindowKind?

    public init() {}

    init(_ t: Table) throws {
        appId = try t.string("app-id")
        appIdRegex = try regex(t, "app-id-regex")
        appName = try regex(t, "app-name")
        title = try regex(t, "title")
        windowIdentifier = try regex(t, "window-identifier")
        excludeWindowIdentifier = try regex(t, "exclude-window-identifier")
        kind = try t.choice("kind")
    }

    public func matches(appId: String?, appName: String?, title: String, kind: WindowKind?, windowIdentifier: String? = nil) -> Bool {
        /// A selector left out matches anything.
        func search(_ pattern: Pattern?, _ text: String?) -> Bool { pattern?.matches(text) ?? true }
        return (self.appId == nil || self.appId == appId) && (self.kind == nil || self.kind == kind)
            && search(appIdRegex, appId) && search(self.appName, appName) && search(self.title, title)
            && search(self.windowIdentifier, windowIdentifier)
            && excludeWindowIdentifier?.matches(windowIdentifier) != true
    }
}

/// One-shot commands for a newly classified window.
public struct WindowRule: Equatable {
    public var match = WindowMatcher()
    public var run: [ParsedCommand] = []

    public init() {}

    init(_ t: Table) throws {
        match = try WindowMatcher(t)
        guard let run = try t.commands("run") else { throw ConfigError(path: t.path("run"), "missing, every rule needs 'run'") }
        self.run = run
        try t.done()
    }
}

/// Persistent decoration, independent of placement. The last matching border rule wins.
public struct BorderRule: Equatable {
    public var match = WindowMatcher()
    public var enabled: Bool

    init(_ t: Table) throws {
        match = try WindowMatcher(t)
        guard let enabled = try t.bool("enabled") else {
            throw ConfigError(path: t.path("enabled"), "missing, every border rule needs 'enabled'")
        }
        self.enabled = enabled
        try t.done()
    }
}

private func regex(_ t: Table, _ key: String) throws -> Pattern? {
    guard let source = try t.string(key) else { return nil }
    guard let pattern = Pattern(source) else {
        throw ConfigError(path: t.path(key), "'\(source)' is not a valid regex")
    }
    return pattern
}

public enum WindowKind: String, CaseIterable {
    case normal, dialog, sheet, panel
}

/// What a key combo does: the commands it runs, in order, in every app but the excluded ones.
public struct KeyBinding: Equatable {
    public var commands: [ParsedCommand]
    /// Bundle IDs whose windows get the key instead: in them scuttle leaves the combo alone.
    public var excludeApps: [String] = []

    public init(_ commands: [ParsedCommand], excludeApps: [String] = []) {
        self.commands = commands
        self.excludeApps = excludeApps
    }

    /// The table form, `{ command = ..., exclude-apps = [...] }`.
    init(_ t: Table) throws {
        guard let commands = try t.commands("command") else {
            throw ConfigError(path: t.path("command"), "missing, a binding table needs 'command'")
        }
        self.init(commands, excludeApps: try t.strings("exclude-apps") ?? [])
        try t.done()
    }

    /// Whether the combo is scuttle's while this app is frontmost.
    public func applies(to bundleID: String?) -> Bool {
        !(bundleID.map(excludeApps.contains) ?? false)
    }
}

/// `[bindings]`: key combos mapped to their bindings. A binding is a command string, a list of
/// them, or a table with `command` and `exclude-apps`.
public struct Bindings: Equatable {
    public var bindings: [KeyCombo: KeyBinding] = [:]

    public init() {}

    /// `mod` is what a key's `mod` modifier stands for, from `[modifiers] mod`.
    init(_ t: Table, mod: KeyCombo.Modifiers = .alt) throws {
        for key in t.keys {
            let combo: KeyCombo
            do {
                combo = try KeyCombo(key, mod: mod)
            } catch {
                throw ConfigError(path: t.path(key), error.message)
            }
            if bindings[combo] != nil {
                throw ConfigError(path: t.path(key), "'\(combo)' is bound twice")
            }
            bindings[combo] = try t.isTable(key) ? KeyBinding(try t.table(key)!) : KeyBinding(try t.commands(key)!)
        }
        try t.done()
    }
}
