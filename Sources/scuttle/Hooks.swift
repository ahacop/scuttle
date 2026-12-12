import Foundation
import ScuttleCommands
import ScuttleConfig
import ScuttleIDs

// The config's `[hooks]`: `workspace-changing` when scuttle starts or retargets a switch, `workspace-changed`
// when any display's current workspace changes (scuttle's switches and native ones alike), a scuttle switch
// gives up, or `follow-space-order` renumbers a display's workspaces, `focus-changed` when the focused
// window changes, debounced, `display-changed` once the workspaces have moved after a
// display connects or disconnects, and `startup` once. Started once the coordinator has read the windows and displays, so startup fires nothing
// but `startup`. Main thread only.
final class Hooks {
    private var workspaceHooks: WorkspaceHooks?
    private let pendingFocus = Delayed()
    /// The displays connected when last seen, by UUID.
    private var connected: Set<DisplayID> = []
    private let displays: DisplayModel
    private let numbers: WorkspaceNumbers
    private let switcher: SpaceSwitcher
    /// The config's `[hooks]` as they are now: a reload changes them.
    private let hooks: () -> ScuttleConfig.Hooks

    init(displays: DisplayModel, numbers: WorkspaceNumbers, switcher: SpaceSwitcher = .shared,
         hooks: @escaping () -> ScuttleConfig.Hooks) {
        self.displays = displays
        self.numbers = numbers
        self.switcher = switcher
        self.hooks = hooks
    }

    func start(coordinator: Coordinator) {
        workspaceHooks = WorkspaceHooks(model: displays, numbers: numbers, switcher: switcher) { [weak self] new, old, i in
            guard let self else { return }
            runWorkspaceHooks(hooks().workspaceChanged, workspace: new, previous: old, display: i)
        }
        connected = Set(displays.displays.map(\.uuid))
        numbers.onArranged = { [weak self] in self?.arranged() }
        switcher.onTarget = { [weak self] uuid, target in self?.switchTargeted(uuid, target) }
        coordinator.onFocusChange = { [weak self] in self?.focusChanged() }
        run(hooks().startup)
    }

    /// Reports displays that came or went once the workspaces have moved to the displays now present, which
    /// waits for the displays to settle.
    private func arranged() {
        let now = Set(displays.displays.map(\.uuid))
        guard now != connected else { return }
        let previous = connected.count
        connected = now
        run(hooks().displayChanged, env: ["SCUTTLE_DISPLAYS": "\(now.count)", "SCUTTLE_PREV_DISPLAYS": "\(previous)"])
    }

    /// Announces where a scuttle switch is going before it lands, so a bar can show it at once.
    private func switchTargeted(_ uuid: DisplayID, _ target: SpaceID) {
        let displays = displays.displays
        guard let i = displays.firstIndex(where: { $0.uuid == uuid }) else { return }
        let workspace = numbers.label(of: target)
        runWorkspaceHooks(hooks().workspaceChanging, workspace: workspace, previous: number(displays[i]), display: i)
    }

    /// Runs workspace hooks with the numbers `exec-and-forget` passes on; `display` is 0-based.
    private func runWorkspaceHooks(_ commands: [ParsedCommand], workspace: String, previous: String, display: Int) {
        run(commands, env: ["SCUTTLE_WORKSPACE": workspace, "SCUTTLE_PREV_WORKSPACE": previous, "SCUTTLE_DISPLAY": "\(display + 1)"])
    }

    private func focusChanged() {
        pendingFocus.schedule(after: 0.05) { [weak self] in self.map { run($0.hooks().focusChanged) } }
    }

    private func number(_ display: Display) -> String {
        numbers.label(of: display.currentSpaceID)
    }
}

/// Runs a hook's commands through the dispatcher, logging failures. `env` reaches `exec-and-forget`.
private func run(_ commands: [ParsedCommand], env: [String: String] = [:]) {
    for command in commands {
        let reply = Dispatcher.run(command.command, env: env)
        if !reply.ok { fputs("hook \(command): \(reply.text)\n", stderr) }
    }
}

/// Starts a process without waiting for it. Its output goes to scuttle's own stdout and stderr, the log.
/// scuttle's own directory and Homebrew's go first on PATH, since apps started from Finder lack them, so scripts
/// can call `scuttle` and find Homebrew tools: /opt/homebrew on Apple silicon, /usr/local on Intel.
func exec(_ argv: [String], env: [String: String] = [:]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: argv[0])
    process.arguments = Array(argv.dropFirst())
    var environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
    let own = Bundle.main.executableURL?.deletingLastPathComponent().path ?? ""
    environment["PATH"] = own + ":/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin:"
        + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        fputs("exec \(argv[0]): \(error.localizedDescription)\n", stderr)
    }
}
