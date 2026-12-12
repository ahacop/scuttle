import AppKit
import ScuttleCommands
import ScuttleConfig
import ScuttleLayout
import ScuttlePrivate

/// Why a command was not carried out. Its text is the error reply.
struct Refusal: Error {
    let text: String
    init(_ text: String) { self.text = text }
}

// Runs commands from bindings, the CLI and the menu against what exists today. Main thread only.
// Workspaces are numbered across displays; relative workspace targets stay within one display.
//
// Everything below `run` answers with the text of a successful reply and throws a `Refusal` otherwise, so
// there is one place where either becomes a `Reply`.
enum Dispatcher {
    /// `env` is added to the environment of an `exec-and-forget`, for hooks.
    static func run(_ line: String, env: [String: String] = [:]) -> Reply {
        do {
            return run(try Command.parse(line), env: env)
        } catch {
            return .error(error.description)
        }
    }

    /// `window` stands in for the focused window in commands that act on one. Rules supply it directly;
    /// --window-id uses the same path after validating that the window can be targeted.
    static func run(_ command: Command, window: WindowID? = nil, env: [String: String] = [:]) -> Reply {
        do {
            return .ok(try perform(command, window: window, env: env))
        } catch {
            return .error(error.text)
        }
    }

    // What the commands act on. The coordinator exists only once Accessibility is granted.
    static var coordinator: Coordinator? { AppState.shared.coordinator }
    static var model: DisplayModel { AppState.shared.displays }
    static var numbers: WorkspaceNumbers { AppState.shared.numbers }

    /// The coordinator, for commands that are nothing without tiling.
    private static func tiling() throws(Refusal) -> Coordinator {
        guard let coordinator else { throw Refusal("tiling is not running") }
        return coordinator
    }

    private static func perform(_ command: Command, window: WindowID?, env: [String: String]) throws(Refusal) -> String {
        switch command {
        case .targetWindow(let id, let command):
            guard windowList().contains(where: { $0.id == id }),
                  !windowInfo(id).isMinimized,
                  coordinator?.layout(of: id) != nil,
                  numbers.number(of: windowSpace(id)) != nil else {
                throw Refusal("window \(id) is not a managed window on a numbered workspace; see `scuttle list-windows --all`")
            }
            // Only an explicit ID changes relative workspace semantics. Rules already supply an implicit
            // window override and retain their focused-display targets.
            if case .moveWindowToWorkspace(let target, let follow) = command {
                let n = try resolve(target, relativeTo: windowSpace(id))
                return try perform(.moveWindowToWorkspace(.number(n), follow: follow), window: id, env: env)
            }
            return try perform(command, window: id, env: env)
        case .workspace(let target):
            return try show(resolve(target))
        case .workspaceBackAndForth:
            guard let display = model.focusedDisplay(), let previous = model.previousSpace(on: display),
                  let n = numbers.number(of: previous) else {
                throw Refusal("no previous workspace")
            }
            return try show(resolve(.number(n)))
        case .moveWindowToWorkspace(let target, let follow):
            return try moveWindowToWorkspace(target, follow: follow, window: window ?? focusedWindowID())
        case .moveWindowToDisplay(let target, let follow):
            return try moveWindowToDisplay(target, follow: follow, window: window ?? focusedWindowID())
        case .focus(let direction, let boundaries, let action):
            return try focus(direction, boundaries: boundaries, action: action)
        case .focusMonitor(let target):
            return try focusMonitor(target)
        case .focusMonitorNumber(let n):
            return try focusMonitor(number: n)
        case .layout(let names):
            return try layout(names, window: window)
        case .move(let side):
            return try onWorkspace("move \(side)", window: window) { $0.move(side) }
        case .resize(let delta):
            return try onWorkspace("resize width \(delta)", window: window) { $0.resize(by: CGFloat(delta)) }
        case .fullscreen:
            return try onWorkspace("fullscreen", window: window) { $0.toggleFullscreen(); return true }
        case .overview:
            return Overview.shared.toggle()
        case .switchPresetColumnWidth:
            return try onWorkspace("switch-preset-column-width", window: window) { $0.switchPresetColumnWidth() }
        case .maximizeColumn:
            return try onWorkspace("maximize-column", window: window) { $0.toggleMaximizedColumn() }
        case .balanceSizes:
            return try onWorkspace("balance-sizes", window: window) { $0.balanceSizes(); return true }
        case .clearMinimumSizes:
            try tiling().clearMinimumSizes()
            return "cleared minimum sizes"
        case .reloadConfig:
            if let error = AppState.shared.loadConfig() { throw Refusal("config: \(error)") }
            return "reloaded \(Config.userConfigURL.path)"
        case .enable(let toggle):
            let on = toggle == .toggle ? !AppState.shared.enabled : toggle == .on
            AppState.shared.setEnabled(on)
            return on ? "enabled" : "disabled"
        case .listWindows(let query):
            return try listWindows(query)
        case .listWorkspaces(let query):
            return listWorkspaces(query)
        case .listMonitors(let query):
            return listMonitors(query)
        case .debugState:
            return try tiling().debugState()
        case .execAndForget(let shell):
            exec(["/bin/sh", "-c", shell], env: env)
            return ""
        }
    }

    // MARK: Workspaces

    /// Relative targets step from an explicitly selected window's Space, or from the focused display's current or
    /// pending workspace so rapid requests add up. Neither wraps nor crosses displays.
    private static func resolve(_ target: WorkspaceTarget, relativeTo space: SpaceID? = nil) throws(Refusal) -> WorkspaceNumber {
        model.reconcile()
        switch target {
        case .number(let n):
            guard (1...numbers.count).contains(n.rawValue) else { throw Refusal("no workspace \(n), there are \(numbers.count)") }
            return n
        case .prev, .next:
            let display = space.flatMap { model.display(containingSpace: $0) } ?? model.focusedDisplay()
            guard let display, let current = numbers.number(of: space ?? targetSpaceID(on: display)) else {
                throw Refusal("not on a numbered workspace")
            }
            let here = numbers.workspaces(on: display)
            guard let at = here.firstIndex(of: current) else { throw Refusal("not on a numbered workspace") }
            let i = at + (target == .next ? 1 : -1)
            guard here.indices.contains(i) else { throw Refusal("no \(target == .next ? "next" : "previous") workspace on this display") }
            return here[i]
        }
    }

    /// The Space workspace `n` is and the display it is on.
    private static func place(of n: WorkspaceNumber) throws(Refusal) -> (space: SpaceID, display: Display) {
        guard let space = numbers.space(of: n), let display = model.display(containingSpace: space) else {
            throw Refusal("workspace \(n) has no Space; see `scuttle doctor`")
        }
        return (space, display)
    }

    /// `show` for the overview: workspace `n` on screen, `landed` run once it shows.
    static func showWorkspace(_ n: WorkspaceNumber, landed: @escaping () -> Void) throws(Refusal) {
        _ = try show(n, landed: landed)
    }

    /// Puts workspace `n` on screen on its display and gives that display focus. `landed` runs once it shows, in
    /// place of focusing the workspace's window.
    @discardableResult
    private static func show(_ n: WorkspaceNumber, landed: (() -> Void)? = nil) throws(Refusal) -> String {
        let (space, display) = try place(of: n)
        // On screen and staying there; a switch still on its way is not, and takes `arrive` for when it lands.
        let showing = display.currentSpaceID == space && targetSpaceID(on: display) == space
        let elsewhere = model.focusedDisplay()?.uuid != display.uuid
        if showing, !elsewhere, landed == nil { return "already on workspace \(n)" }
        // Arriving on a Space, macOS activates an app, which can be one whose window is on another Space when the
        // workspace has no window of the app that had focus. Focus moves to this Space.
        let arrive = landed ?? {
            model.reconcile()
            guard let shown = model.display(display.uuid) else { return }
            if !elsewhere, frontWindowID().flatMap(windowSpace) == shown.currentSpaceID { return }
            _ = try? focus(shown, window: coordinator?.workspace(on: shown)?.focused)
        }
        if showing {
            arrive()
            return "workspace \(n)"
        }
        // Workspaces are stacked top to bottom: a higher number is further down.
        let downward = numbers.number(of: targetSpaceID(on: display)).map { n > $0 } ?? true
        guard WorkspaceSlide.shared.switchSpace(to: space, on: display, downward: downward, landed: arrive) else {
            throw Refusal("switch to workspace \(n) failed")
        }
        return "workspace \(n)"
    }

    private static func moveWindowToWorkspace(_ target: WorkspaceTarget, follow: Bool, window wid: WindowID?) throws(Refusal) -> String {
        guard let wid else { throw Refusal("no focused window") }
        let n = try resolve(target)
        let (space, to) = try place(of: n)
        let moved = try relocate(wid, to: space, on: to, destination: "workspace \(n)", follow: follow)
        // macOS activates another app when the Space left behind loses the active app's window, so focus the
        // moved window once its workspace shows. Following goes there even when the window already was.
        if follow {
            _ = try? show(n) { coordinator?.focus(wid) }
        } else if !moved {
            return "window \(wid) is already on workspace \(n)"
        }
        return "moved window \(wid) to workspace \(n)"
    }

    // MARK: Workspace changes

    /// Runs a change on the workspace of `window`, a rule's, or of the focused window; `change` returns false when
    /// there was nothing to do, which succeeds like `workspace N` on the workspace showing: the window is already
    /// where it was asked to go.
    private static func onWorkspace(_ name: String, window: WindowID?, _ change: (inout Workspace) -> Bool) throws(Refusal) -> String {
        switch try tiling().command(on: window, change) {
        case .notTiled: throw Refusal("\(name): \(window.map { "window \($0)" } ?? "the focused window") is not tiled")
        case .ran(false): return "\(name): nothing to do"
        case .ran(true): return name
        }
    }

    /// Floats or tiles the window: the one of `names` after the one that describes it now (see `nextLayout`).
    private static func layout(_ names: [LayoutName], window: WindowID?) throws(Refusal) -> String {
        let coordinator = try tiling()
        guard let id = window ?? coordinator.focusedWindow, let current = coordinator.layout(of: id) else {
            throw Refusal("layout: no window scuttle manages is focused")
        }
        let name = nextLayout(in: names, current: [current])
        coordinator.setLayout(id, name)
        return "layout \(name.rawValue)"
    }

    // MARK: Windows

    /// Moves a window to the current Space of the next or previous display (wrapping around), into that
    /// Space's workspace. A floating window keeps its offset from the display's corner. Untested with two displays.
    private static func moveWindowToDisplay(_ target: DisplayTarget, follow: Bool, window wid: WindowID?) throws(Refusal) -> String {
        model.reconcile()
        guard let wid, let from = model.display(ofWindow: wid) else { throw Refusal("no focused window") }
        let displays = model.displays
        guard displays.count > 1, let i = displays.firstIndex(of: from) else { throw Refusal("no other display") }
        let n = (i + (target == .next ? 1 : -1) + displays.count) % displays.count
        let to = displays[n]
        let moved = try relocate(wid, to: to.currentSpaceID, on: to, destination: "display \(n + 1)", follow: follow)
        // The Space is on screen, so there is nothing to show first.
        if follow {
            coordinator?.focus(wid)
        } else if !moved {
            return "window \(wid) is already on display \(n + 1)"
        }
        return "moved window \(wid) to display \(n + 1)"
    }

    /// Moves a new window to the current Space of `display`, without telling the coordinator, which is holding it
    /// out of the workspaces.
    static func adopt(_ wid: WindowID, onto display: Display) throws(Refusal) {
        let from = model.display(ofWindow: wid)
        try move(wid, to: display.currentSpaceID, arriving: "display \(display.id)")
        if let from { keepOffset(of: wid, from: from, to: display) }
    }

    /// Moves a window to a Space on display `to` and tells the coordinator. Only a focused window needs a
    /// focus handoff on the Space left behind, and only when not following it. False when the window was already
    /// there and nothing moved.
    private static func relocate(_ wid: WindowID, to space: SpaceID, on to: Display, destination: String,
                                 follow: Bool) throws(Refusal) -> Bool {
        let source = windowSpace(wid)
        if source == space { return false }
        let refocusFrom: SpaceID? = !follow && wid == coordinator?.focusedWindow ? source : nil
        let from = model.display(ofWindow: wid)
        try move(wid, to: space, arriving: destination)
        if let from { keepOffset(of: wid, from: from, to: to) }
        coordinator?.windowMoved(wid, refocusFrom: refocusFrom)
        // The images a slide has of the two workspaces are from before the move. The one left is on screen, and
        // is taken again as it is left, unless it is left now, with its columns still closing up.
        WorkspaceSlide.shared.changed(space)
        if follow, let source, from?.uuid == to.uuid { WorkspaceSlide.shared.changed(source) }
        return true
    }

    /// A floating window moved to another display keeps its offset from the display's corner; the workspace places a
    /// tiled one.
    private static func keepOffset(of wid: WindowID, from: Display, to: Display) {
        guard from.uuid != to.uuid, coordinator?.layout(of: wid) != .tiling,
              let pid = windowPID(wid), let element = axWindow(pid: pid, wid: wid, timeout: FrameApplier.timeout) else { return }
        let frame = windowInfo(wid).frame
        var origin = CGPoint(x: to.frame.minX + max(0, frame.minX - from.frame.minX),
                             y: to.frame.minY + max(0, frame.minY - from.frame.minY))
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    }

    /// Moves a window to a Space and waits for it to arrive: the bridged move is asynchronous, and callers
    /// act on the window's new place.
    private static func move(_ wid: WindowID, to space: SpaceID, arriving destination: String) throws(Refusal) {
        guard moveWindows([wid], to: space) else { throw Refusal("move failed") }
        guard waitUntil(0.5, { windowSpace(wid) == space }) else {
            throw Refusal("window \(wid) did not arrive on \(destination)")
        }
    }
}
