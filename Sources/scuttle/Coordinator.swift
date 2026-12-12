import AppKit
import ScuttleCommands
import ScuttleConfig
import ScuttleLayout
import ScuttlePrivate

// The serialized owner of layout state: one Workspace per Space, keyed by Space ID, fed by the window and
// display models, applied through the frame applier. Every change marks the workspaces it touched dirty; `flush` applies the
// dirty workspaces that are on screen. Main thread only.
final class Coordinator {
    let model: WindowModel
    var enabled = true {
        didSet {
            applier.enter(mode)
            if !enabled { animator.cancel(); cancelDrag(); cancelRefocus() }
            if enabled != oldValue { updateBorders() }
            if enabled, !oldValue {
                enabledSince = Date()
                reconcile()
            }
        }
    }
    /// Whose windows are to write now: the layout's, nobody's while macOS presents an overview (Mission Control, App
    /// Exposé, Show Desktop), or, disabled, only those being put back where scuttle found them. The applier is told
    /// of every change, and drops the writes of the mode before.
    var mode: FrameWrites.State {
        !enabled ? .restoration : MissionControl.shared.active ? .overview : .layout
    }

    /// Whether scuttle lays windows out now: it is enabled and macOS presents no overview. What acts on windows on
    /// its own, rather than at a command, asks this.
    var laysOut: Bool { mode == .layout }

    /// When tiling last came back on. Windows that first showed while it was off are left where they are, as
    /// windows open before scuttle started are.
    private(set) var enabledSince = Date.distantPast

    let displays: DisplayModel
    private(set) var config: Config
    let applier: FrameApplier
    private lazy var animator = Animator(applier: applier)
    private var borders: BorderManager?
    func isBorderWindow(_ id: WindowID) -> Bool { borders?.isBorder(id) ?? false }
    var workspaces: [SpaceID: Workspace] = [:]
    /// Every window the coordinator has taken note of, classified or not. See TrackedWindow.swift.
    var tracked: [WindowID: TrackedWindow] = [:]
    var enqueueWindowRule: (Command, WindowID) -> Void = enqueueRule
    let windowFacts: WindowFactsCache
    /// The workspaces to write, and whether each glides or snaps. Every change marks the workspaces it touched.
    var layouts = PendingLayouts()
    /// Counts overlapping full writes so an older completion cannot expose a newer pass's events.
    private var applying: [SpaceID: Int] = [:]
    /// The tiled window being dragged with the mouse, until the button is released, and its tile when the drag
    /// began: a tile that changes during the drag must not make the drop look like a resize. See Drag.swift.
    var drag: (id: WindowID, start: CGRect)?
    var dragging: WindowID? { drag?.id }
    /// The tile the pointer rests on during that drag.
    lazy var placeholders = DragPlaceholders()
    /// Called when the focused window changes.
    var onFocusChange: (() -> Void)?
    private(set) var lastFocused: WindowID?
    /// The focused display just before `lastFocused` took focus.
    private(set) var displayBeforeFocus: DisplayID?
    /// A window scuttle just focused, and until when focus reads that disagree are taken as stale.
    private var focusing: (id: WindowID, until: Date)?
    /// A focus loss to no window remains attributable until another window or user input supersedes it.
    private var focusDeparture = FocusDeparture()
    /// Windows last seen minimized, so only the moment a window is minimized counts as it leaving its Space.
    /// Kept apart from `tracked`: a window can be minimized before the coordinator takes note of it.
    private var minimizedIDs: Set<WindowID> = []
    /// The check that focuses another window after the focused one closed or was minimized. See `scheduleRefocus`.
    private let refocusCheck = Delayed()
    private var refocus: FocusRepair?

    init(displays: DisplayModel, config: Config, applier: FrameApplier = FrameApplier(),
         windowFacts: WindowFactsCache = WindowFactsCache(), model: WindowModel = WindowModel()) {
        self.model = model
        self.displays = displays
        self.config = config
        self.applier = applier
        self.windowFacts = windowFacts
        windowFacts.onChange = { [weak self] id in self?.borders?.factsChanged(id) }
    }

    /// `beforeTiling` runs once the model has read every window, whether or not it is subscribed to events, and
    /// before anything is tiled: the last moment the frames it holds are the ones scuttle found.
    func start(beforeTiling: () -> Void) {
        model.observe { [weak self] event in self?.handle(event) }
        animator.onArrive = { [weak self] ids in self?.borders?.arrived(ids) }
        var known = displays.displays
        displays.observe { [weak self] displays in
            guard let self else { return }
            // Minimizing can change the Dock's visible area without changing the display or Space.
            if known.map(\.uuid) != displays.displays.map(\.uuid)
                || known.map(\.frame) != displays.displays.map(\.frame)
                || known.map(\.currentSpaceID) != displays.displays.map(\.currentSpaceID) { cancelRefocus() }
            borders?.spacesChanged(displays.displays)
            let before = known
            known = displays.displays
            // After displays come or go, apps have moved the windows of Spaces that were not on screen to frames of
            // their own, and a glide from there would only show the mess.
            if Set(known.map(\.uuid)) != Set(before.map(\.uuid)) { layouts.snapNext(workspaces.keys) }
            // Switching Space is not worth re-reading every window and re-applying every workspace.
            if Self.onlySwitchedSpaces(from: before, to: known) { spacesShown(before: before) } else { reconcile() }
            sweepNativeFullscreen()
        }
        // A hidden app's windows can read as shown when their hide event arrives; re-read them once it is hidden.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.reconcile() }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.applier.forget(pid: app.processIdentifier)
        }
        let started = model.start()
        beforeTiling()
        guard started else {
            fputs("coordinator: no WindowServer events\n", stderr)
            return
        }
        update(config: config)
        reconcile()
        sweepNativeFullscreen()
    }

    /// Returns whether the caller must also arrange native Spaces. A decoration-only reload must do neither.
    @discardableResult
    func update(config: Config) -> Bool {
        let updatesWindows = config.requiresWindowUpdate(comparedTo: self.config)
        self.config = config
        if !config.borders.rules.isEmpty {
            for window in model.windows.values where window.isDocument { windowFacts.refresh(window) }
        }
        animator.setDuration(ms: config.animations.durationMs)
        animator.setResize(glides: config.animations.resize == .glide)
        updateBorders()
        guard updatesWindows else { return false }
        configureWorkspaces()
        // A workspace switched to/from floating must release/acquire its existing windows too.
        for window in model.windows.values { track(window) }
        fitToDisplays()
        layouts.markAll(workspaces.keys)
        flush()
        return true
    }

    /// Borders are drawn while scuttle is enabled and the config has them on. Otherwise their windows are released,
    /// and nothing follows windows as they move.
    private func updateBorders() {
        if enabled, config.borders.enabled {
            borders = borders ?? BorderManager(config: config.borders, model: model, displays: displays.displays,
                                               isAnimating: Comparison.tracksBorders ? { [unowned self] id in animator.isAnimating(id) } : { _ in false },
                                               decorates: { [windowFacts] window, config in windowFacts.decorates(window, config: config) })
            borders?.update(config: config.borders)
        } else {
            borders = nil
        }
    }

    // MARK: Events

    private func handle(_ event: WindowEvent) {
        // Detected here, not in the border manager, so hover focus stands down even with borders off.
        // Mission Control shows as a window of WindowManager's, so only its events, and those about no window, can
        // change the answer; every other window's are spared the look through all windows and screens.
        if event.window.map({ $0.bundleID == MissionControl.bundleID }) ?? true, MissionControl.shared.update(from: model) {
            overviewChanged()
            borders?.missionControlChanged()
        }
        borders?.handle(event)
        if let window = event.window {
            let departure = focusRepair(by: window, removed: event.isRemoval)
            event.isRemoval ? forget(window.id) : track(window)
            if !event.isRemoval, window.isDocument, !config.borders.rules.isEmpty,
               [.windowCreate, .windowTitle, .windowUpdate].contains(event.kind) {
                windowFacts.refresh(window)
            }
            if let departure { scheduleRefocus(departure) }
            if [.windowMove, .windowResize].contains(event.kind) {
                noteFrameChange(of: window.id)
                recoverFrame(of: window.id)
            }
        }
        if [.frontApp, .windowReorder, .windowCreate].contains(event.kind) { syncFocus() }
        if [.frontApp, .windowReorder].contains(event.kind) {
            // The front window settles a few ms after the event, as the border manager also knows: Cmd-` or a click
            // between one app's windows can report the previous window still in front.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
                self?.syncFocus()
                self?.flush()
                self?.restackFloating()
            }
        }
        flush()
    }

    /// Keep tracking workspaces, but let macOS alone present their windows. Entry invalidates queued writes and
    /// raises too; exit writes the final dirty workspaces once, without replaying their interrupted animations.
    private func overviewChanged() {
        applier.enter(mode)
        if MissionControl.shared.active {
            animator.cancel()
            cancelDrag()
            layouts.pause(Set(workspaces.keys))
        } else {
            syncFocus()
            layouts.resume()
        }
    }

    /// Apps can move themselves after the write and its retry have finished. Correct that event, not a timer.
    private func recoverFrame(of id: WindowID) {
        guard laysOut, let key = tiledSpace(of: id) else { return }
        // Scuttle's own writes and the user's drags neither spend nor replenish the correction budget, and come on
        // every frame while a window moves: they are told apart before the layout is worked out and the window
        // server is asked for the frame.
        let eligible = dragging == nil && !animator.isAnimating(id) && applying[key, default: 0] == 0
            && !leftMouseButtonDown
        guard eligible, isVisible(key), let tile = workspaces[key]?.layout().frames[id] else { return }
        let resting = animator.isResting(id, at: windowFrame(id), for: tile)
        if tracked[id]?.frameRecovery.shouldReapply(tile: tile, resting: resting) == true {
            layouts.mark(key, .snap)
        }
    }

    /// Re-reads every window and display, moves windows to the workspaces of the Spaces they are on now
    /// (so a window dragged to another Space stays there), and re-applies every workspace on screen. The model
    /// publishes every window it re-reads, so `handle` tracks and forgets them. Empty workspaces of Spaces that
    /// no longer exist are dropped.
    func reconcile() {
        configureWorkspaces()
        model.reconcile()
        fitToDisplays()
        workspaces = workspaces.filter { displays.display(containingSpace: $0.key) != nil || !$0.value.windows.isEmpty }
        syncFocus()
        layouts.markAll(workspaces.keys)
        flush()
    }

    /// Whether the displays differ only in the Space each shows: the same displays, frames and Spaces.
    private static func onlySwitchedSpaces(from before: [Display], to now: [Display]) -> Bool {
        before.count == now.count && zip(before, now).allSatisfy { a, b in
            a.uuid == b.uuid && a.id == b.id && a.frame == b.frame && a.isMain == b.isMain
                && a.spaces == b.spaces
        }
    }

    /// Brings the workspaces of the Spaces just switched to up to date, and nothing else. What can change unseen while a
    /// Space is hidden is re-read: its windows the model missed or never classified (AX only reaches windows on a
    /// Space on screen), windows the model places on another Space, and windows its workspace holds that have left or
    /// closed. A workspace is written only when it changed while hidden, or when a window is not resting on its tile (an
    /// app moved it), and then at once: a glide on arrival would only show the mess.
    private func spacesShown(before: [Display]) {
        let wasShown = Set(before.map(\.currentSpaceID))
        let shown = displays.displays.map(\.currentSpaceID).filter { !wasShown.contains($0) }
        // Each re-read publishes, and its event would flush: the workspaces wait until all are caught up, so each is
        // written once, and without gliding.
        layouts.hold()
        for key in shown {
            let here = spaceWindows(key, includingMinimized: false)
            // A minimized/hidden window can still have the right model Space but no tile. Re-read it on arrival.
            let stale = here.filter { id in tracked[id].map { $0.stage.isFloating == true || $0.stage.space == key } != true }
                + (workspaces[key]?.windows ?? []).filter { !here.contains($0) }
            model.reconcile(stale)
        }
        layouts.release()
        // The visible area moves with the Dock and the menu bar, which arrives as a display change that is no Space
        // switch, as well as with the Space shown.
        fitToDisplays()
        for key in shown {
            guard var workspace = workspaces[key] else { continue }
            setSizeLimits(&workspace)
            let resting = workspace.layout().frames.allSatisfy { id, tile in
                animator.isResting(id, at: windowFrame(id), for: tile)
            }
            if layouts.isDirty(key) || !resting { layouts.mark(key, .snap) }
        }
        syncFocus()
        flush()
    }

    /// Forgets every minimum size learned and re-applies every workspace, so windows are asked for their tiles again.
    func clearMinimumSizes() {
        applier.forgetMinimums()
        layouts.markAll(workspaces.keys)
        flush()
    }

    /// The frame of every workspace from the display its Space is on now, which can have moved, resized or become
    /// main, or be another display, as when macOS moves a disconnected display's Spaces. A workspace whose Space is on
    /// no display is left as it is; one whose layout this changes is marked dirty.
    private func fitToDisplays() {
        for key in workspaces.keys {
            guard let display = displays.display(containingSpace: key) else { continue }
            let frame = frame(on: display)
            edit(key) { $0.frame = frame }
        }
    }

    /// Where a workspace on the display is laid out: its tiling area, the config's gaps for it, and its walls.
    private func frame(on display: Display) -> Workspace.Frame {
        Workspace.Frame(bounds: area(of: display), gaps: ScuttleLayout.Gaps(config.gaps(for: displays.monitor(display))),
                        walls: walls(of: display))
    }

    /// The sides of a display with another display right against them, which a scrolled-out window must not
    /// hang over.
    private func walls(of display: Display) -> Set<Side> {
        let frame = display.frame
        var walls: Set<Side> = []
        for other in displays.displays where other.uuid != display.uuid
            && min(other.frame.maxY, frame.maxY) > max(other.frame.minY, frame.minY) {
            if abs(other.frame.maxX - frame.minX) < 1 { walls.insert(.left) }
            if abs(other.frame.minX - frame.maxX) < 1 { walls.insert(.right) }
        }
        return walls
    }

    /// Carries a Space's workspace to another Space, before its windows are moved there, so they arrive in the layout
    /// they had. Kept when the other Space already has a workspace with windows.
    func moveTree(from: SpaceID, to: SpaceID) {
        guard from != to, let display = displays.display(containingSpace: to), workspaces[to]?.windows.isEmpty != false,
              var workspace = workspaces.removeValue(forKey: from) else { return }
        workspace.frame = frame(on: display)
        workspaces[to] = workspace
        for (id, window) in tracked where window.stage.space == from { tracked[id]?.stage = .tiled(to) }
    }

    /// Resolve layout settings by a Space's current numbered position and display, which can change when Spaces
    /// are reordered or displays come and go.
    private func configureWorkspaces() {
        for key in workspaces.keys { workspaces[key]?.settings = Workspace.Settings(layout(for: key)) }
    }

    /// An auto-hidden Dock reserves no space, even when macOS reports its shown strip.
    private func area(of display: Display) -> CGRect {
        tilingArea(frame: display.frame, visible: display.visibleArea, dockAutohides: dockAutohides())
    }

    /// Where the workspace's tiled windows go, which for a workspace not on screen is where they will be once it is:
    /// its changes are made when it shows.
    func plannedFrames(on space: SpaceID) -> [WindowID: CGRect] {
        workspaces[space]?.layout().frames ?? [:]
    }

    /// As `plannedFrames`, with the columns out of view where the strip has them, not parked at the display's edges.
    func stripFrames(on space: SpaceID) -> [WindowID: CGRect] {
        workspaces[space]?.unparkedLayout().frames ?? [:]
    }

    /// What the config says of the Space's workspace, by its current number, on the display it is on now.
    func layout(for space: SpaceID) -> WorkspaceLayout {
        config.layout(forWorkspace: AppState.shared.numbers.number(of: space),
                      on: displays.display(containingSpace: space).map(displays.monitor))
    }

    /// The Space of the workspace the window has a column in, nil for a window that is not tiled now.
    func tiledSpace(of id: WindowID) -> SpaceID? { tracked[id]?.stage.space }

    /// Whether the window has been classified: scuttle tiles it or has decided to let it float.
    func isManaged(_ id: WindowID) -> Bool { tracked[id]?.stage.isClassified ?? false }

    /// Classifies a window the first time it is on screen, then keeps it in the workspace of its current Space
    /// while it is shown.
    func track(_ window: Window) {
        let id = window.id
        if !isManaged(id) {
            // AX only lists windows on a Space that is on screen; the rest are classified when theirs is. Off, new
            // windows are not classified at all: that runs `[[rules]]` and moves them to the focused display.
            // Turning tiling back on reconciles, which tracks them then.
            guard enabled, window.isNormal, isVisible(window.spaceID) else { return }
            // Once, on the first classification attempt, not again on its retries.
            if tracked[id]?.settlement == nil { noteFirstShowing(window) }
            let settlement = tracked[id]?.settlement
            guard let classification = classify(window) else { return }
            let target = tracked[id]?.adoptTarget
            tracked[id, default: TrackedWindow()].adoptTarget = nil
            tracked[id]?.stage = settlement?.floating ?? classification.floating ? .floating : .untiled
            if !classification.runsRules, let target, adopt(window, onto: target) { return }
        }
        guard let stage = tracked[id]?.stage else { return }
        if case .adopting = stage { return }
        // Blocked from native full screen, the window keeps its tile until scuttle has brought it back. Not
        // blocked, it gives its tile up below: a full-screen Space has no workspace.
        if holdOutOfNativeFullscreen(window) { return }
        // Back from it: into its workspace if the full-screen Space took it out, then scuttle's fullscreen.
        // Still on its way (not yet ordered in), it is looked at again on its next event.
        if tracked[id]?.askedToLeaveFullscreen != nil, !isNativeFullscreenSpace(window.spaceID), window.isNormal {
            let key = key(of: window)
            if let key, stage.space != key, stage.isFloating == false {
                if let old = stage.space { edit(old) { $0.remove(id) } }
                edit(key) { $0.insert(id) }
                tracked[id]?.stage = .tiled(key)
            }
            finishLeavingNativeFullscreen(id, in: key)
            return
        }
        guard stage.isFloating == false else { return }
        if isNativeFullscreenSpace(window.spaceID) { tracked[id]?.formerColumn?.wentFullscreen = true }
        let old = stage.space
        if let old, window.isMinimized || !window.isOrderedIn, takeOverTile(of: id, in: old) {
            tracked[id]?.stage = .untiled
            return
        }
        if case .heldAsTab = stage { return }
        let new = window.isNormal ? key(of: window) : nil
        // Waking, macOS can swap the displays out and back with a moment between when there are none. A window whose
        // Space is on no display for now keeps its column, place and width, or it would come back as a new column.
        if new == nil, let old, window.isNormal, displays.display(containingSpace: old) == nil,
           window.spaceID.map({ displays.display(containingSpace: $0) == nil }) ?? true { return }
        guard old != new else { return }
        if let old {
            if new == nil { noteColumnLeft(window, in: old) }
            edit(old) { $0.remove(id) }
        }
        // A window coming from another Space's workspace is moving, not switching tabs: tabs share a Space.
        if let new, old == nil, holdAsTab(window, in: new) { return }
        if let new, !returnToFormerColumn(id, in: new) { edit(new) { $0.insert(id) } }
        tracked[id]?.stage = new.map { .tiled($0) } ?? .untiled
    }

    func forget(_ id: WindowID) {
        windowFacts.forget(id)
        applier.forget(id)
        animator.forget(id)
        minimizedIDs.remove(id)
        focusDeparture.forget(id)
        guard let space = tracked.removeValue(forKey: id)?.stage.space, !takeOverTile(of: id, in: space) else { return }
        edit(space) { $0.remove(id) }
    }

    /// The front app's frontmost document window on a current Space, if there is one.
    var focusedWindow: WindowID? { frontDocumentWindow() }

    private var focusOwner: WindowID? {
        if let focusing, Date() < focusing.until { return focusing.id }
        return lastFocused
    }

    /// Focuses a window, raising it and activating its app. For a moment after, focus events that still
    /// report the previous window are ignored, so they do not pull the workspaces back to it.
    func focus(_ id: WindowID) {
        cancelRefocus()
        guard let window = model.windows[id] else { return }
        focusing = (id, Date() + 0.5)
        focusWindow(pid: window.pid, id: id) { [applier] pid, id in applier.raiseForFocus(pid: pid, id: id) }
    }

    /// Follows focus into the workspaces, so new windows land beside the focused one.
    private func syncFocus() {
        let id = FocusRead.window()
        let deferring = focusing.map { $0.id != id && Date() < $0.until } ?? false
        if id != lastFocused {
            // Before the override goes: a new window can take focus before it shows. See Adoption.swift.
            displayBeforeFocus = displays.focusedDisplay(window: lastFocused)?.uuid
            if !deferring {
                let input = RefocusInput.current
                let previous = lastFocused.map(windowInfo)
                focusDeparture.changed(from: lastFocused, to: id, input: input,
                                       departed: previous.map { !$0.exists || $0.isMinimized } ?? true)
                if let refocus, !refocus.allows(keyboard: keyboardWindow(), input: input) { clearRefocus() }
            }
            lastFocused = id
            // Only a window takes focus from a display focused without one, not an app with no window here.
            if id != nil { displays.focusOverride = nil }
            onFocusChange?()
        }
        if deferring { return }
        focusing = nil
        guard let id, let key = tiledSpace(of: id), workspaces[key]?.focused != id else { return }
        edit(key) { $0.focus(id) }
    }

    // MARK: Focus after a window leaves

    /// Capture ownership and input before tracking can block on AX or remove the window's placement.
    private func focusRepair(by window: Window, removed: Bool) -> FocusRepair? {
        let minimized = !removed && window.isMinimized && minimizedIDs.insert(window.id).inserted
        if removed || !window.isMinimized { minimizedIDs.remove(window.id) }
        defer { if removed || minimized { focusDeparture.forget(window.id) } }
        guard removed || minimized else { return nil }
        let current = RefocusInput.current
        guard let stage = tracked[window.id]?.stage, stage.isClassified,
              focusDeparture.hadFocus(window.id, focused: focusOwner, input: current),
              let space = stage.space ?? window.spaceID
                ?? displays.display(containing: window.frame)?.currentSpaceID else { return nil }
        return FocusRepair(leaving: RefocusWindow(id: window.id, pid: window.pid, space: space,
                                                  display: displays.display(containingSpace: space)?.uuid), removed: removed, input: current)
    }

    /// A focus command takes precedence even when it focuses an empty display and never changes the key window.
    func cancelRefocus() {
        clearRefocus()
        focusDeparture.cancel(focused: lastFocused, input: .current)
    }

    private func clearRefocus() {
        refocusCheck.cancel()
        refocus = nil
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
    private func scheduleRefocus(_ request: FocusRepair) {
        clearRefocus()
        guard let id = request.leaving.id, let space = request.leaving.space, dragging == nil, !leftMouseButtonDown,
              let successor = workspaces[space]?.focused, successor != id else { return }
        refocus = request
        refocusCheck.schedule(after: 0.15) { [weak self] in
            guard let self, refocus == request else { return }
            refocus = nil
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

    /// The workspace of a user Space, numbered or not, created on first use. Nil for full-screen Spaces.
    private func key(of window: Window) -> SpaceID? {
        guard let key = window.spaceID, let display = displays.display(containingSpace: key),
              display.isDesktop(key) else { return nil }
        let layout = layout(for: key)
        guard layout.tiling else { return nil }
        if workspaces[key] == nil {
            workspaces[key] = Workspace(frame: frame(on: display), settings: Workspace.Settings(layout))
        }
        return key
    }

    /// Runs `change` on a workspace and marks it dirty if its layout changed. Returns what `change` returned.
    @discardableResult
    func edit<T>(_ key: SpaceID, _ change: (inout Workspace) -> T) -> T? {
        guard var workspace = workspaces[key] else { return nil }
        let before = workspace.layout()
        let result = change(&workspace)
        workspaces[key] = workspace
        if workspace.layout() != before { layouts.mark(key) }
        return result
    }

    // MARK: Applying

    func flush() {
        // A workspace on a hidden Space waits for it to be shown; `spacesShown` writes it then.
        let ready = layouts.take(visible: Set(displays.displays.map(\.currentSpaceID)), existing: Set(workspaces.keys))
        guard enabled else {
            // Nothing is written while off, but a snap asked for still holds when tiling comes back.
            return layouts.snapNext(ready.filter { $0.value == .snap }.keys)
        }
        for (key, motion) in ready { apply(key, motion) }
    }

    /// Whether the Space is a display's current one.
    func isVisible(_ space: SpaceID?) -> Bool {
        displays.displays.contains { $0.currentSpaceID == space }
    }

    /// Writes the workspace's frames around the minimum sizes windows have shown, then lets the applier raise
    /// overlapping windows (a fullscreen window and the columns behind it) into the workspace's stacking, with its
    /// focused window on top.
    /// Nothing is activated: the workspace follows macOS's focus (`syncFocus`) and commands that choose a window
    /// focus it themselves, so a pass, which may have started before the latest focus change, must not.
    /// Minimum sizes found in a pass are laid out around all at once, when that moves anything.
    private func apply(_ key: SpaceID, _ motion: PendingLayouts.Motion) {
        guard var workspace = workspaces[key] else { return }
        setSizeLimits(&workspace)
        workspaces[key] = workspace
        let pass = pass(over: workspace, floating: floatingFrames(on: key))
        let (layout, pids) = (pass.layout, pass.pids)
        let write = { [weak self] in
            guard let self, self.enabled, let permit = self.applier.permit else { return }
            applying[key, default: 0] += 1
            applier.apply(layout, pids: pids, front: pass.front, floating: pass.floating) { [weak self] results in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let remaining = self.applying[key, default: 0] - 1
                    self.applying[key] = remaining > 0 ? remaining : nil
                    guard self.enabled, self.applier.allows(permit) else { return }
                    for result in results {
                        if let got = result.got, self.animator.isResting(result.job.id, at: got, for: result.job.frame) {
                            self.tracked[result.job.id]?.frameRecovery = FrameRecovery()
                        }
                    }
                    self.animator.noteLanded(results)
                    self.edit(key) { self.setSizeLimits(&$0) }
                    self.flush()
                }
            }
        }
        guard animates, motion == .glide else { return write() }
        // Stacking first, so a window coming to the front slides in on top.
        applier.raiseIntoOrder(pass)
        let starts = Dictionary(uniqueKeysWithValues: layout.order.compactMap { id in model.windows[id].map { (id, $0.frame) } })
        animator.animate(key, from: starts, to: layout.frames, pids: pids, then: write)
    }

    /// Floating windows on the Space that are kept above its tiles, at their frames: normal-level document windows
    /// on screen, which a tile can cover once it is clicked or focused. Not those of the app that has focus: raising one
    /// would make it that app's key window and take focus from the window the user just chose, and that app
    /// stacks its own windows. Nor the one being dragged, which is in front already.
    func floatingFrames(on key: SpaceID) -> [WindowID: CGRect] {
        let focusedApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var frames: [WindowID: CGRect] = [:]
        for (id, entry) in tracked where entry.stage == .floating && id != dragging {
            guard let window = model.windows[id], window.spaceID == key, window.pid != focusedApp,
                  window.level == 0, window.isDocument, window.isOrderedIn, window.isVisible, !window.isMinimized
            else { continue }
            frames[id] = window.frame
        }
        return frames
    }

    /// Raises floating windows that a tile came up over, on every visible workspace, once focus or stacking
    /// changed: a click on a tile or Cmd-Tab brings the tile to the front without a layout pass. Nothing is
    /// raised when the stacking is already right, so the reorders it causes end here.
    private func restackFloating() {
        guard laysOut else { return }
        for display in displays.displays {
            let key = display.currentSpaceID
            guard let workspace = workspaces[key] else { continue }
            let floating = floatingFrames(on: key)
            guard !floating.isEmpty else { continue }
            applier.raiseIntoOrder(pass(over: workspace, floating: floating))
        }
    }

    /// What a pass over a workspace hands the applier: the layout to write and raise into, the floating windows kept
    /// above it, and every one's owner.
    struct Pass {
        let layout: Layout
        /// The window the layout puts on top.
        let front: WindowID?
        let floating: [WindowID: CGRect]
        let pids: [WindowID: pid_t]
    }

    /// A window being dragged stays under the pointer: neither written back to its tile nor raised. With no front,
    /// the applier raises nothing of its app, which would take focus from it.
    private func pass(over workspace: Workspace, floating: [WindowID: CGRect]) -> Pass {
        let layout = workspace.layout().excluding(dragging)
        let owners = (layout.order + floating.keys).compactMap { id in model.windows[id].map { (id, $0.pid) } }
        return Pass(layout: layout, front: workspace.focused == dragging ? nil : workspace.focused, floating: floating,
                    pids: Dictionary(uniqueKeysWithValues: owners))
    }

    /// Whether passes glide windows to their tiles.
    var animates: Bool {
        config.animations.enabled && config.animations.durationMs > 0
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Whether scuttle is gliding the window to its tile right now.
    func isAnimating(_ id: WindowID) -> Bool { animator.isAnimating(id) }

    /// The windows scuttle is gliding to their tiles right now.
    var animatingWindows: [WindowID] { animator.animating }

    /// Gives the workspace the widths its windows go no narrower and no wider than: what each window's app has
    /// told the window server, which is known before the window is ever resized, so its column is the right width
    /// the first time. Most apps say. One that only refuses when asked is found out by the applier, from two sizes
    /// it would not go below, and the larger of the two minimums counts. Heights don't matter: every column is as
    /// tall as the strip.
    private func setSizeLimits(_ workspace: inout Workspace) {
        let declared = Self.declaredSizeLimits(of: workspace.windows), learned = applier.minimumSizes
        var minimums: [WindowID: CGFloat] = [:], maximums: [WindowID: CGFloat] = [:]
        for id in workspace.windows {
            let said = declared[id]
            let minimum = max(said?.minimum.width ?? 0, learned[id]?.width ?? 0)
            if minimum > 0 { minimums[id] = minimum }
            if let maximum = said?.maximum.width, maximum > 0 { maximums[id] = maximum }
        }
        guard workspace.setWidthLimits(minimum: minimums, maximum: maximums) else { return }
        // The strip was scrolled to the focused column at the width it had before: a window just opened in the
        // last column, wider than a column is, would have its right edge off the display.
        workspace.revealFocused()
    }

    /// The size limits the window server holds for windows, in one question for them all. See
    /// `scuttle_window_size_limits`.
    static func declaredSizeLimits(of ids: [WindowID]) -> [WindowID: (minimum: CGSize, maximum: CGSize)] {
        var limits: [WindowID: (minimum: CGSize, maximum: CGSize)] = [:]
        for (id, values) in scuttle_window_size_limits(ids.map { NSNumber(value: $0.rawValue) }) where values.count == 4 {
            limits[WindowID(id.uint32Value)] = (CGSize(width: values[0].doubleValue, height: values[1].doubleValue),
                                      CGSize(width: values[2].doubleValue, height: values[3].doubleValue))
        }
        return limits
    }
}
