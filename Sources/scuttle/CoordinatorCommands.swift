import ScuttleCommands
import ScuttleConfig
import ScuttleLayout

// What commands ask of the coordinator: workspace commands on the focused window's Space, floating, and
// taking in a window scuttle moved to another Space.
/// How a window shows, for `%{window-layout}`: in a column, as scuttle's fullscreen, or neither.
enum WindowLayout: String {
    case tiling, fullscreen, floating
}

/// What a command on a window's workspace came to.
enum CommandOutcome<Result> {
    /// The window is in no workspace, so nothing was run.
    case notTiled
    /// The command ran, and answered this.
    case ran(Result)
}

extension Coordinator {
    /// Whether scuttle floats or tiles a window, nil for one it does not manage. This is what `layout` chooses
    /// between: a tiling window can be without a column for a moment, as while it is minimized. Settling windows
    /// are still floating on screen, unless a command has already requested tiling.
    func layout(of id: WindowID) -> LayoutName? {
        guard let window = tracked[id] else { return nil }
        return (window.stage.isFloating ?? window.settlement.map { $0.floating ?? true }).map { $0 ? .floating : .tiling }
    }

    /// The workspace of the display's current Space, if scuttle has one.
    func workspace(on display: Display) -> Workspace? {
        workspaces[display.currentSpaceID]
    }

    /// A queued swipe must still refer to the same focused tile in the same Space, not follow a moved window.
    func swipeTarget(on space: SpaceID, from id: WindowID, direction: Side) -> WindowID? {
        guard enabled, tiledSpace(of: id) == space, let workspace = workspaces[space],
              workspace.focused == id, let target = workspace.swipeTarget(direction),
              tiledSpace(of: target) == space else { return nil }
        return target
    }

    /// Whether the window shows whole: false only for a column scrolled partly or wholly out of view.
    func isInView(_ id: WindowID) -> Bool {
        tiledSpace(of: id).flatMap { workspaces[$0]?.isInView(id) } ?? true
    }

    /// How a window shows now: `tiling` in a column, `fullscreen` for scuttle's fullscreen, `floating` for any
    /// window that has no column, managed or not.
    func shownLayout(of id: WindowID) -> WindowLayout {
        guard let key = tiledSpace(of: id), let workspace = workspaces[key], workspace.contains(id) else { return .floating }
        return workspace.fullscreen == id ? .fullscreen : .tiling
    }

    /// The layout of the workspace on a Space, for `%{workspace-layout}`: always `scrolling`. Nil for a Space
    /// scuttle has no strip for, such as a native full-screen one.
    func layoutName(ofWorkspace space: SpaceID) -> String? {
        workspaces[space] == nil ? nil : "scrolling"
    }

    /// Runs a command on the workspace of a window (the focused one by default), focused in that workspace, and applies
    /// what changed.
    func command<T>(on id: WindowID? = nil, _ change: (inout Workspace) -> T) -> CommandOutcome<T> {
        guard let id = id ?? focusedWindow, let key = tiledSpace(of: id) else { return .notTiled }
        edit(key) { $0.focus(id) }
        guard let result = edit(key, change) else { return .notTiled }
        flush()
        return .ran(result)
    }

    /// Floats a tiled window where it stands, or tiles a floating one beside the focused tile of its Space.
    /// A window held as a possible tab is released, so it cannot take over a tile once floated.
    /// During initial classification, remember the choice until AX settles. False for an unmanaged window.
    @discardableResult
    func setLayout(_ id: WindowID, _ layout: LayoutName) -> Bool {
        let floating = layout == .floating
        if let settlement = tracked[id]?.settlement {
            settlement.floating = floating
            return true
        }
        guard let stage = tracked[id]?.stage, stage.isClassified, let window = model.windows[id] else { return false }
        if let space = stage.space { edit(space) { $0.remove(id) } }
        // A window still on its way to the focused display stays on its way, to float or tile once there.
        if case .adopting = stage {
            tracked[id]?.stage = .adopting(floating: floating)
        } else {
            tracked[id]?.stage = floating ? .floating : .untiled
        }
        track(window)
        flush()
        return true
    }

    /// Moves a window scuttle just moved to another Space into that Space's workspace now, rather than on the next event.
    /// `source` requests a focus handoff there. The caller captures it before moving, only for a focused window
    /// it isn't following; remembered workspace focus and tiled placement cannot tell us that for a floating window.
    func windowMoved(_ id: WindowID, refocusFrom source: SpaceID? = nil) {
        guard model.windows[id] != nil else { return }
        // Re-reads its Space; the update it publishes reaches handle, which tracks the window and flushes.
        model.refresh(id)
        guard let source, let successor = workspaces[source]?.focused, successor != id else { return }
        focus(successor)
    }
}
