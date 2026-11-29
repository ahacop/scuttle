import Foundation
import Testing
@testable import ScuttleCommands

/// docs/commands.md is written by hand; `Command.all` owns the names, the docs the prose. These keep them in step.
struct DocsTests {
    private static let commands: String = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/commands.md")
        return try! String(contentsOf: url, encoding: .utf8)
    }()

    /// The contents of every `backticked` span in `text`.
    private static func spans(_ text: some StringProtocol) -> [String] {
        text.split(separator: "`", omittingEmptySubsequences: false).enumerated().filter { $0.offset % 2 == 1 }.map { String($0.element) }
    }

    /// A table row's cells, split at the pipes outside `backticked` spans, as kramdown splits them: a pipe inside one
    /// separates alternatives in a command, and escaping it would show the backslash.
    private static func cells(_ row: some StringProtocol) -> [String] {
        var cells = [""], inCode = false
        for character in row {
            if character == "`" { inCode.toggle() }
            if character == "|" && !inCode { cells.append("") } else { cells[cells.count - 1].append(character) }
        }
        return cells
    }

    @Test func `Command table lists every command`() {
        // The first table's rows, up to the first line that isn't one.
        let rows = Self.commands.split(separator: "\n").drop { !$0.hasPrefix("|") }.prefix { $0.hasPrefix("|") }
        let names = rows.flatMap { row in
            Self.spans(Self.cells(row)[1]).map { String($0.prefix { $0 != " " }) }
        }
        #expect(!names.isEmpty)
        #expect(Set(names) == Set(Command.all.map(\.name)))
        #expect(!Self.commands.contains("\\|"), "kramdown shows the backslash of an escaped pipe in a code span")
    }

    @Test func `Every format variable is documented`() {
        let documented = Set(Self.spans(Self.commands))
        for name in WorkspaceQuery.variables + WindowQuery.variables + MonitorQuery.variables + Format.special {
            #expect(documented.contains(name) || documented.contains("%{\(name)}"), "\(name)")
        }
    }

    @Test func `Window targeting syntax stays in the help and manual`() {
        let targets: Set<String> = ["move-window-to-workspace", "move-window-to-display", "layout"]
        let manual = Self.spans(Self.commands)
        for doc in Command.all {
            #expect(doc.syntax.contains("--window-id <id>") == targets.contains(doc.name))
            if targets.contains(doc.name) {
                #expect(manual.contains { $0.hasPrefix("\(doc.name) ") && $0.contains("--window-id <id>") })
            }
        }
    }
}
