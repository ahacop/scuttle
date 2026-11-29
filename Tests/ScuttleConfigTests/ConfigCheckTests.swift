import Testing
@testable import ScuttleConfig

struct ConfigCheckTests {
    private func check(_ toml: String) throws -> [ConfigFinding] {
        checkConfig(try Config.parse(toml))
    }

    @Test func `Default config is clean`() throws {
        let findings = checkConfig(Config.default)
        #expect(findings == [])
    }

    @Test func `Missing bindings are a warning`() throws {
        let findings = try check("workspaces = 3")
        #expect(findings.map(\.level) == [.warning])
        #expect(findings[0].message.contains("[bindings]"))
    }

    @Test func `Workspace table past the last workspace is a warning`() throws {
        let findings = try check("workspaces = 3\n[bindings]\nalt-h = 'focus left'\n[workspace.3]\ntiling = false\n[workspace.7]\ntiling = false\n[workspace.4]\ntiling = false")
        #expect(findings == [
            .init(level: .warning, message: "workspace.4: past the last workspace (3), so it does nothing"),
            .init(level: .warning, message: "workspace.7: past the last workspace (3), so it does nothing"),
        ])
    }

    /// The error a config fails to load with, nil if it loads.
    private func failure(_ toml: String) -> ConfigError? {
        do {
            _ = try Config.parse(toml)
            return nil
        } catch {
            return error
        }
    }

    @Test func `An unknown command in a binding fails the load, naming the key and line`() {
        let error = failure("[bindings]\nalt-h = 'fly left'")
        #expect(error?.path == "bindings.alt-h")
        #expect(error?.line == 2)
        #expect(error?.message.contains("unknown command 'fly left'") == true, "\(error?.message ?? "")")
    }

    @Test func `A bad command in a rule fails the load`() {
        let error = failure("""
        [bindings]
        alt-h = 'focus left'
        [[rules]]
        app-id = 'com.apple.finder'
        run = 'layout floating'
        [[rules]]
        run = 'float'
        """)
        #expect(error?.path == "rules[1].run")
    }

    @Test func `A bad command in a hook fails the load, whichever hook and wherever in its list`() {
        #expect(failure("[hooks]\nfocus-changed = ['exec-and-forget true', 'nonsense']")?.path == "hooks.focus-changed")
        let startup = failure("""
        [hooks]
        startup = ['exec-and-forget true', 'balance-sizes', 'focus-monitor next', 'focus left --boundaries nowhere']
        """)
        #expect(startup?.path == "hooks.startup")
    }

    @Test func `Every command the config holds is already parsed`() throws {
        let config = try Config.parse("""
        [hooks]
        startup = 'balance-sizes'
        [bindings]
        alt-h = ['focus left', 'maximize-column']
        [[rules]]
        run = 'layout floating'
        """)
        #expect(config.hooks.startup.map(\.command) == [.balanceSizes])
        #expect(config.rules[0].run.map(\.command) == [.layout([.floating])])
        #expect(config.bindings.bindings.values.first?.commands.map(\.text) == ["focus left", "maximize-column"])
    }
}
