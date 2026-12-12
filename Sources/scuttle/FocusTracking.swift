import AppKit
import ScuttleLayout

// How the coordinator follows focus. The workspaces follow macOS's focus, so that a new window lands beside the
// focused one (`syncFocus`); a window scuttle focuses itself is taken as focused for a moment, whatever stale reads
// say (`focus`); and when the focused window closes or is minimized, the window its workspace focuses next gets the
// keyboard, unless the user or macOS chose another meanwhile (`focusRepair`, `scheduleRefocus`).

/// Where focus is, and what is owed after the focused window leaves.
struct FocusState {
    /// The window focus was last read on.
    var last: WindowID?
    /// The focused display just before `last` took focus.
    var displayBefore: DisplayID?
    /// A window scuttle just focused, and until when focus reads that disagree are taken as stale.
    var focusing: (id: WindowID, until: Date)?
    /// A focus loss to no window remains attributable until another window or user input supersedes it.
    var departure = FocusDeparture()
    /// Windows last seen minimized, so only the moment a window is minimized counts as it leaving its Space.
    /// Kept apart from `tracked`: a window can be minimized before the coordinator takes note of it.
    var minimized: Set<WindowID> = []
    /// The window that left and took focus with it, until `check` has looked into it. See `scheduleRefocus`.
    var repair: FocusRepair?
    /// The check that focuses another window after the focused one closed or was minimized.
    let check = Delayed()
    /// The front window settles a few ms after the event that changes it: Cmd-` or a click between one app's
    /// windows can report the previous window still in front, and a new app's front window can come a few ms
    /// after the app (JankyBorders waits 20 ms). The workspaces and the borders look again together, 20 ms after
    /// the last such event of a run.
    let frontWindow = Delayed()

    /// The window that has focus as far as scuttle is concerned: the one it just focused, while that stands.
    var owner: WindowID? {
        if let focusing, Date() < focusing.until { return focusing.id }
        return last
    }

    /// Forgets a window that is gone.
    mutating func forget(_ id: WindowID) {
        minimized.remove(id)
        departure.forget(id)
    }
}

extension Coordinator {
    /// The front app's frontmost document window on a current Space, if there is one.
    var focusedWindow: WindowID? { frontDocumentWindow() }

    /// The window focus was last read on.
    var lastFocused: WindowID? { focusState.last }

    /// The focused display just before `lastFocused` took focus.
    var displayBeforeFocus: DisplayID? { focusState.displayBefore }

    /// Focuses a window, raising it and activating its app. For a moment after, focus events that still
    /// report the previous window are ignored, so they do not pull the workspaces back to it.
    func focus(_ id: WindowID) {
        cancelRefocus()
        guard let window = model.windows[id] else { return }
        focusState.focusing = (id, Date() + 0.5)
        focusWindow(pid: window.pid, id: id) { [applier] pid, id in applier.raiseForFocus(pid: pid, id: id) }
    }

    /// Follows focus into the workspaces, so new windows land beside the focused one.
    func syncFocus() {
        let id = FocusRead.window()
        let previous = focusState.last
        let deferring = focusState.focusing.map { $0.id != id && Date() < $0.until } ?? false
        if id != previous {
            // Before the override goes: a new window can take focus before it shows. See Adoption.swift.
            focusState.displayBefore = displays.focusedDisplay(window: previous)?.uuid
            if !deferring {
                let input = RefocusInput.current
                let info = previous.map(windowInfo)
                focusState.departure.changed(from: previous, to: id, input: input,
                                             departed: info.map { !$0.exists || $0.isMinimized } ?? true)
                if let repair = focusState.repair, !repair.allows(keyboard: keyboardWindow(), input: input) { clearRefocus() }
            }
            focusState.last = id
            // Only a window takes focus from a display focused without one, not an app with no window here.
            if id != nil { displays.focusOverride = nil }
            onFocusChange?()
        }
        if deferring { return }
        focusState.focusing = nil
        guard let id, let key = tiledSpace(of: id), workspaces[key]?.focused != id else { return }
        edit(key) { $0.focus(id) }
    }

    // MARK: Focus after a window leaves

    /// Capture ownership and input before tracking can block on AX or remove the window's placement.
    func focusRepair(by window: Window, removed: Bool) -> FocusRepair? {
        let minimized = !removed && window.isMinimized && focusState.minimized.insert(window.id).inserted
        if removed || !window.isMinimized { focusState.minimized.remove(window.id) }
        defer { if removed || minimized { focusState.departure.forget(window.id) } }
        guard removed || minimized else { return nil }
        let current = RefocusInput.current
        guard let stage = tracked[window.id]?.stage, stage.isClassified,
              focusState.departure.hadFocus(window.id, focused: focusState.owner, input: current),
              let space = stage.space ?? window.spaceID
                ?? displays.display(containing: window.frame)?.currentSpaceID else { return nil }
        return FocusRepair(leaving: RefocusWindow(id: window.id, pid: window.pid, space: space,
                                                  display: displays.display(containingSpace: space)?.uuid), removed: removed, input: current)
    }

    /// A focus command takes precedence even when it focuses an empty display and never changes the key window.
    func cancelRefocus() {
        clearRefocus()
        focusState.departure.cancel(focused: focusState.last, input: .current)
    }

    private func clearRefocus() {
        focusState.check.cancel()
        focusState.repair = nil
    }

    private func keyboardWindow() -> RefocusWindow? {
        let id: WindowID
        switch keyWindow() {
        case .unknown: return nil
        case .none: return RefocusWindow(id: nil, pid: 0, space: nil, display: nil)
        case .window(let window): id = window
        }
        let space = windowSpace(id)
        return RefocusWindow(id: id, pid: windowInfo(id).pid, space: space,
                             display: isVisible(space) ? displays.display(containingSpace: space)?.uuid : nil)
    }

    /// Use the same successor as move-away and the layout's stacking. AX can still name the closing window when
    /// its WindowServer event arrives, so allow macOS one short settling interval. New input, an unrelated key
    /// window, a focus command or display/Space change invalidates it; this is not a delayed focus command.
    func scheduleRefocus(_ request: FocusRepair) {
        clearRefocus()
        guard let id = request.leaving.id, let space = request.leaving.space, dragging == nil, !leftMouseButtonDown,
              let successor = workspaces[space]?.focused, successor != id else { return }
        focusState.repair = request
        focusState.check.schedule(after: 0.15) { [weak self] in
            guard let self, focusState.repair == request else { return }
            focusState.repair = nil
            guard laysOut, isVisible(space), displays.focusOverride == nil,
                  !leftMouseButtonDown,
                  let target = workspaces[space]?.focused, target != id,
                  model.windows[target]?.isNormal == true else { return }
            guard request.allows(keyboard: keyboardWindow(), input: .current),
                  let pid = model.windows[target]?.pid,
                  let app = NSRunningApplication(processIdentifier: pid), !app.isHidden, !app.isTerminated else { return }
            log("focus: \(id) left Space \(space), focused \(target)")
            focus(target)
        }
    }
}
