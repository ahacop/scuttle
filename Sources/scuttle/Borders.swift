import AppKit
import ScuttleConfig
import ScuttlePrivate

// din-nt98: focus borders. One BorderWindow per document window on a visible Space; the
// focused window's border gets the active colour, the rest the inactive one (JankyBorders'
// behaviour).
//
// The owner feeds it the WindowModel's events through handle(_:). Events only record what needs doing;
// one flush per run-loop turn does it, in a fixed order: the focus check first, so every border is drawn
// with the current focus, then the borders of the windows that changed (or all of them).
final class BorderManager {
    private var config: Borders
    private let model: WindowModel
    private var borders: [WindowID: BorderWindow] = [:]
    private var focusedID: WindowID?
    private var visibleSpaces: Set<SpaceID> = []
    /// What the next flush does: check focus, place every border, or place the borders of these windows and move
    /// those of windows that only moved.
    private var pending = (refocus: false, all: false, ids: Set<WindowID>(), moved: Set<WindowID>())
    private var flushScheduled = false
    /// Whether a delayed focus check is on its way: a burst of activations and reorders needs only one.
    private let laterRefocus = Delayed()
    /// Windows whose borders are stretched and due to be drawn for their size. See `settle`.
    private var settling: Set<WindowID> = []
    /// Windows the Dock is minimizing or restoring, by the Space it holds them on meanwhile. WindowServer calls a
    /// window minimized only once its animation ends, and visible as soon as the one back begins.
    private var inDock: [SpaceID: Set<WindowID>] = [:]
    /// Windows that are shown but too transparent to see, which have no border until they can be seen.
    private var fades = BorderFades()
    /// Reads the opacity of the ringed and the faded windows while there are any: no event tells of it.
    private var fadeWatch: Timer?
    private let decorates: (Window, Borders) -> Bool
    /// Whether scuttle is animating the window: its border is then the tracker's, which keeps it on the window
    /// from its own thread, frame by frame.
    private let isAnimating: (WindowID) -> Bool
    private let tracker = BorderTracker()

    init(config: Borders, model: WindowModel, displays: [Display], isAnimating: @escaping (WindowID) -> Bool,
         decorates: @escaping (Window, Borders) -> Bool) {
        self.config = config
        self.model = model
        self.isAnimating = isAnimating
        self.decorates = decorates
        visibleSpaces = Self.visibleSpaces(on: displays)
        focusedID = frontDocumentWindow()
        syncAll()
    }

    deinit {
        tracker.removeAll()
        fadeWatch?.invalidate()
    }

    /// The display model changed. It also hears of Space changes WindowServer sends no event for (a swipe posted
    /// by another process, caught by its poll or an NSWorkspace notification), so borders follow it rather than
    /// the raw events, which would leave them drawn for the Space just left.
    func spacesChanged(_ displays: [Display]) {
        let fresh = Self.visibleSpaces(on: displays)
        guard fresh != visibleSpaces else { return }
        visibleSpaces = fresh
        pending.refocus = true
        pending.all = true
        scheduleFlush()
        // With no front-app event to follow, the arriving Space's front window may still be settling.
        scheduleRefocus()
    }

    func update(config: Borders) {
        guard config != self.config else { return }
        self.config = config
        syncAll()
    }

    /// Whether a window id is one of the border windows scuttle draws.
    func isBorder(_ id: WindowID) -> Bool { borders.values.contains { $0.owns(id) } }

    func handle(_ event: WindowEvent) {
        switch event.kind {
        case .spaceCreated:
            if let space = event.spaceID { dockTook(space) }
        // The flush this event asks for shows the border of a window that came back.
        case .spaceDestroyed:
            if let space = event.spaceID { inDock[space] = nil }
        default: break
        }
        switch event.kind {
        case .spaceChange, .spaceCreated, .spaceDestroyed:
            pending.refocus = true
            pending.all = true
        case .frontApp, .windowReorder:
            // Looked at again once the front window has settled: see `frontWindowSettled`.
            pending.refocus = true
        case .windowUpdate:
            // A window moving or resizing sends these every frame and its focus doesn't change: checking focus is a
            // window-server query that took up to 30 ms, a third of the main thread while windows animated.
            if let window = event.window, isAnimating(window.id) { break }
            pending.refocus = true
        case .windowCreate, .windowDestroy, .windowTitle:
            pending.refocus = true
        default:
            break
        }

        if let window = event.window {
            if event.isRemoval {
                // Released now, not at the flush: WindowServer can reuse the id before then.
                release(window.id)
            } else if event.kind == .windowReorder {
                // A border is ordered next to its target once, so a window raised later lands on top of every
                // border below it: an app's activation, or scuttle raising windows into order, buries the
                // focused border under the windows raised after it. So any reorder places every border again.
                pending.all = true
            } else if event.kind == .windowMove {
                // A window being dragged or animated moves every frame, and its border only needs moving along,
                // once for all the moves of one turn.
                pending.moved.insert(window.id)
            } else {
                // A window being animated or resized sends a resize every frame, and placing its border is a
                // WindowServer round trip, so the events of one turn share one placement.
                pending.ids.insert(window.id)
            }
        }
        scheduleFlush()
    }

    /// A Space was created. If it is the Dock's for a minimize or restore, the borders of its windows hide now,
    /// not at the flush, and stay hidden until the Space goes: the window is no longer where the border is.
    private func dockTook(_ space: SpaceID) {
        guard scuttle_space_type(space.rawValue) == ScuttleSpaceType.minimize.rawValue else { return }
        let ids = Set(spaceWindows(space, includingMinimized: true))
        guard !ids.isEmpty else { return }
        inDock[space] = ids
        ids.forEach(hide)
    }

    /// The front window has had its moment after a change of front app or window order. This look stands for one
    /// owed later, as while borders are tracked: 100 ms was long for a border to show the wrong window focused.
    func frontWindowSettled() {
        laterRefocus.cancel()
        refocus()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flush() }
    }

    private func scheduleRefocus(after delay: Int = 20) {
        guard !laterRefocus.isWaiting else { return }
        laterRefocus.schedule(after: Double(delay) / 1000) { [weak self] in self?.refocus() }
    }

    /// Does what the events since the last flush asked for: focus first, then the borders.
    private func flush() {
        let work = pending
        pending = (refocus: false, all: false, ids: [], moved: [])
        flushScheduled = false
        let start = CACurrentMediaTime()
        // While borders are tracked, focus is checked at most every 100 ms: the check is several window-server
        // queries, and moving windows ask for one with nearly every event. Only an opening window changes focus then.
        if work.refocus { tracker.isTracking ? scheduleRefocus(after: 100) : refocus() }
        let focused = CACurrentMediaTime()
        if work.all { syncAll() } else { sync(work.ids); follow(work.moved.subtracting(work.ids)) }
        if let log = Self.log {
            let end = CACurrentMediaTime()
            let line = "border,\(start),\((end - start) * 1000),\(work.ids.count),\(work.moved.count),\(work.all),"
                + "\((focused - start) * 1000),\((end - focused) * 1000)\n"
            log.write(line)
        }
    }

    /// Logs other border work, such as a tracker tick, as `<kind>,<time>,<ms>,<count>`.
    static func note(_ kind: String, since start: CFTimeInterval, count: Int) {
        guard let log else { return }
        log.write("\(kind),\(start),\((CACurrentMediaTime() - start) * 1000),\(count)\n")
    }

    /// With `SCUTTLE_BORDER_LOG` set to a path, each flush's time is appended there, for scripts/anim:
    /// `border,<time>,<ms>,<windows placed>,<windows moved>,<all>`.
    private static let log = Trace("SCUTTLE_BORDER_LOG")

    /// Borders of windows that only moved follow them. One that needs more than a move is placed in full.
    private func follow(_ ids: Set<WindowID>) {
        for id in ids {
            guard let window = model.windows[id], !tracker.owns(id) else { continue }
            // A window that started animating is handed to the tracker by sync.
            if isAnimating(id) || borders[id]?.follow(window) != true { sync(window) }
        }
    }

    /// A classification/decoration snapshot changed; coalesce with the window events of this turn.
    func factsChanged(_ id: WindowID) {
        pending.ids.insert(id)
        scheduleFlush()
    }

    /// Windows that finished animating: their borders are placed once more at the final frame.
    func arrived(_ ids: [WindowID]) { sync(ids) }

    private func sync<S: Sequence<WindowID>>(_ ids: S) {
        for id in ids { if let window = model.windows[id] { sync(window) } }
    }

    /// Mission Control came or went: every border hides or returns.
    func missionControlChanged() { syncAll() }

    private func syncAll() {
        for id in borders.keys where model.windows[id] == nil { release(id) }
        for window in model.windows.values { sync(window) }
    }

    private func sync(_ window: Window) {
        // A moving window's border is the tracker's until it arrives, when this runs in full again; only its colour can
        // change meanwhile. The checks below cost more than that, every frame.
        if tracker.owns(window.id), isAnimating(window.id) {
            let color = window.id == focusedID ? config.activeColor : config.inactiveColor
            return tracker.restyle(window.id, color: color, config: config)
        }
        guard config.enabled, window.isDocument, decorates(window, config) else { return release(window.id) }
        // Minimized windows land here too (they are still documents, just not visible), so the border hides.
        guard window.isShown, window.spaceID.map(visibleSpaces.contains) == true,
              !MissionControl.shared.active, !inDock.values.contains(where: { $0.contains(window.id) }) else {
            fades.forget(window.id)
            return hide(window.id)
        }
        // A border about to appear is for a window that can be seen: one drawn at no opacity gets it when it is.
        // A border already up is looked after by `checkFades`.
        if borders[window.id]?.isShown != true { _ = fades.note(windowAlphas([window.id]), of: [window.id]) }
        watchFades()
        guard !fades.isFaded(window.id) else { return hide(window.id) }
        let color = window.id == focusedID ? config.activeColor : config.inactiveColor
        let border = borders[window.id] ?? BorderWindow(target: window.id)
        borders[window.id] = border
        if isAnimating(window.id) {
            // Drawn once here, where the model has the window, then kept on it by the tracker.
            border.update(window, color: color, config: config)
            return tracker.add(border, for: window, color: color, config: config)
        }
        // Done moving: the border is the main thread's again, placed where the window came to rest.
        tracker.remove(window.id)
        if !border.update(window, color: color, config: config) { settle(window.id) }
    }

    /// Lets go of a window's border for good: the window is gone, or is not one that has a border.
    private func release(_ id: WindowID) {
        tracker.remove(id)
        borders[id] = nil
        fades.forget(id)
    }

    /// Takes a window's border off the screen, to be shown again when its window is.
    private func hide(_ id: WindowID) {
        tracker.remove(id)
        borders[id]?.hide()
    }

    private func watchFades() {
        guard fadeWatch == nil else { return }
        let watch = Timer(timeInterval: BorderFades.interval, repeats: true) { [weak self] _ in self?.checkFades() }
        watch.tolerance = BorderFades.interval / 4
        RunLoop.main.add(watch, forMode: .common)
        fadeWatch = watch
    }

    /// Hides the borders of windows that have faded since the last look, moving ones too, and shows those of windows
    /// that are back. With no border up and no window faded there is nothing to read, until the next border is shown.
    private func checkFades() {
        let watched = borders.filter { $0.value.isShown }.map(\.key) + fades.faded
        guard !watched.isEmpty else {
            fadeWatch?.invalidate()
            fadeWatch = nil
            return
        }
        let changes = fades.note(windowAlphas(watched), of: watched)
        changes.faded.forEach(hide)
        sync(changes.back)
    }

    /// A border stretched for a size on its way is drawn for the size once it holds: asked again a moment later, when
    /// a size that is still changing stretches it again and comes back here. One check per window at a time.
    private func settle(_ id: WindowID) {
        guard settling.insert(id).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
            guard let self else { return }
            settling.remove(id)
            pending.ids.insert(id)
            scheduleFlush()
        }
    }

    private func refocus() {
        let id = FocusRead.window()
        guard id != focusedID else { return }
        let old = focusedID
        focusedID = id
        for id in [old, id].compactMap({ $0 }) {
            if let window = model.windows[id] { sync(window) }
        }
    }

    // The current Space of every display, full-screen Spaces left out.
    private static func visibleSpaces(on displays: [Display]) -> Set<SpaceID> {
        Set(displays.compactMap { $0.isDesktop($0.currentSpaceID) ? $0.currentSpaceID : nil })
    }
}
