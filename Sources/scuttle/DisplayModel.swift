import AppKit
import ScuttleIDs
import ScuttlePrivate

// Fans the one process-wide WindowServer callback out to every model that wants events.
// scuttle_events_start keeps a single callback, so exactly one owner may call it: this hub.
// Subscribers run on the main queue. The models subscribe here; everything else observes a model, which has
// taken the event in by the time its observers run.
final class EventHub {
    static let shared = EventHub()
    private var subscribers: [(ScuttleEvent) -> Void] = []
    private var started = false

    /// Starts the stream on first use. False if WindowServer refused the registration.
    @discardableResult
    func subscribe(_ handler: @escaping (ScuttleEvent) -> Void) -> Bool {
        subscribers.append(handler)
        guard !started else { return true }
        started = scuttle_events_start({ event, _ in
            guard EventHub.log != nil else {
                DispatchQueue.main.async {
                    FocusRead.note(event.kind)
                    EventHub.shared.subscribers.forEach { $0(event) }
                }
                return
            }
            let sent = CACurrentMediaTime()
            DispatchQueue.main.async {
                let start = CACurrentMediaTime()
                FocusRead.note(event.kind)
                EventHub.shared.subscribers.forEach { $0(event) }
                EventHub.note(event.kind.rawValue, sent: sent, start: start)
            }
        }, nil)
        return started
    }

    /// With `SCUTTLE_EVENT_LOG` set to a path, every WindowServer event's cost on the main thread is appended there,
    /// for scripts/anim: `event,<time>,<kind>,<ms it waited for the main thread>,<ms handling it took>`.
    private static let log = Trace("SCUTTLE_EVENT_LOG")

    private static func note(_ kind: UInt32, sent: CFTimeInterval, start: CFTimeInterval) {
        let line = "event,\(sent),\(kind),\((start - sent) * 1000),\((CACurrentMediaTime() - start) * 1000)\n"
        log?.write(line)
    }
}

/// One Space of a display: a desktop, which a workspace can be, or one macOS made for a window in native full
/// screen, where nothing is tiled.
struct Space: Equatable {
    enum Kind: Equatable { case desktop, fullscreen }

    let id: SpaceID
    let kind: Kind

    static func desktop(_ id: SpaceID) -> Space { Space(id: id, kind: .desktop) }
    static func fullscreen(_ id: SpaceID) -> Space { Space(id: id, kind: .fullscreen) }
}

/// One display as the model last read it.
struct Display: Equatable {
    let uuid: DisplayID
    let id: CGDirectDisplayID
    /// Global CG coordinates, top-left origin.
    let frame: CGRect
    /// The frame minus menu bar and Dock, in the same coordinates. Part of the equality, so the Dock or menu bar
    /// showing, hiding or moving is a change and the workspaces are fitted again.
    let visibleArea: CGRect
    let isMain: Bool
    /// Every Space in Mission Control order, full-screen ones included, each with its kind.
    let spaces: [Space]
    let currentSpaceID: SpaceID

    /// Every Space's id, in Mission Control order. Swipes step over all of them.
    var spaceIDs: [SpaceID] { spaces.map(\.id) }
    /// The desktops only, in Mission Control order. Which workspace each is, if any, is `WorkspaceNumbers`'s
    /// business.
    var desktops: [SpaceID] { spaces.filter { $0.kind == .desktop }.map(\.id) }

    /// What kind of Space of this display `space` is, nil if it is not one of them.
    func kind(of space: SpaceID?) -> Space.Kind? { spaces.first { $0.id == space }?.kind }
    func has(_ space: SpaceID?) -> Bool { kind(of: space) != nil }
    func isDesktop(_ space: SpaceID?) -> Bool { kind(of: space) == .desktop }
}

/// What a change to the displays was: how they were before and how they are now, and the questions observers ask
/// of the two, so none keeps a copy of the displays to compare with.
struct DisplayChange: Equatable {
    var before: [Display] = []
    var now: [Display] = []

    /// Displays that were not there before.
    var connected: Set<DisplayID> { Set(now.map(\.uuid)).subtracting(before.map(\.uuid)) }
    /// Displays that are no longer there.
    var disconnected: Set<DisplayID> { Set(before.map(\.uuid)).subtracting(now.map(\.uuid)) }
    /// Whether a display came or went.
    var displaysChanged: Bool { !connected.isEmpty || !disconnected.isEmpty }
    /// Whether another display is the main one now.
    var mainChanged: Bool { before.first(where: \.isMain)?.uuid != now.first(where: \.isMain)?.uuid }
    /// Whether the same displays are where they were, showing the Spaces they showed. Their visible areas and the
    /// Spaces not on screen may still differ: minimizing can change the Dock's area and nothing else.
    var keepsWhatIsShown: Bool {
        before.map(\.uuid) == now.map(\.uuid) && before.map(\.frame) == now.map(\.frame)
            && before.map(\.currentSpaceID) == now.map(\.currentSpaceID)
    }
    /// Whether the displays differ only in the Space each shows: the same displays, frames and Spaces.
    var onlySwitchedSpaces: Bool {
        before.count == now.count && zip(before, now).allSatisfy { a, b in
            a.uuid == b.uuid && a.id == b.id && a.frame == b.frame && a.isMain == b.isMain && a.spaces == b.spaces
        }
    }
    /// The Spaces on screen now that were not before.
    var shown: [SpaceID] {
        let wasShown = Set(before.map(\.currentSpaceID))
        return now.map(\.currentSpaceID).filter { !wasShown.contains($0) }
    }
}

// Displays, their Spaces, the current and previous Space per display, and which display has focus.
// Refreshed from WindowServer Space events, screen reconfiguration, a poll and `reconcile()`. Main thread only.
final class DisplayModel {
    private(set) var displays: [Display] = []
    /// What changed for the observer being called: the displays as it last saw them, and as they are now. An
    /// observer whose own work re-reads the displays has the rest called from within, so each has its own.
    private(set) var change = DisplayChange()
    private let readSnapshot: (() -> [Display])?
    /// The Space a switch scuttle asked for is taking a display to, nil when none is under way: the Spaces it
    /// passes on the way are not ones it settled on.
    private let switchTarget: (DisplayID) -> SpaceID?
    /// The Space each display was on before its current one, by display UUID, for back-and-forth.
    private var previousSpaceIDs: [DisplayID: SpaceID] = [:]
    /// The Space each display last settled on: a swipe passes through the Spaces between, which don't count.
    private var settledSpaceIDs: [DisplayID: SpaceID] = [:]
    private struct Observer {
        /// The displays when the observer was last called.
        var seen: [Display]
        let handler: (DisplayModel) -> Void
    }

    private var observers: [Observer] = []
    private var settledObservers: [Observer] = []
    /// The UUID of a display `focus-monitor` focused without a window to focus there. It stands in for the
    /// focused window's display until focus next changes.
    var focusOverride: DisplayID?

    init(readSnapshot: (() -> [Display])? = nil,
         switchTarget: @escaping (DisplayID) -> SpaceID? = { SpaceSwitcher.shared.target(on: $0) }) {
        self.readSnapshot = readSnapshot
        self.switchTarget = switchTarget
    }

    /// Reads the displays and follows their changes from then on. Call once.
    func start() {
        reconcile()
        EventHub.shared.subscribe { [weak self] event in
            switch event.kind {
            case .spaceChange, .spaceCreated, .spaceDestroyed: self?.reconcile()
            default: break
            }
        }
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reconcile()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            self?.reconcile()
        }
        // Neither notification is reliable for swipes posted by other processes.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.reconcile() }
    }

    /// Re-reads every display from WindowServer. Records previous Spaces and publishes if anything changed.
    func reconcile() {
        let fresh = readSnapshot?() ?? readDisplays()
        // Also when nothing else changed: a swipe that gave up settles where it already was.
        for display in fresh {
            if let target = switchTarget(display.uuid), target != display.currentSpaceID { continue }
            if let settled = settledSpaceIDs[display.uuid], settled != display.currentSpaceID {
                previousSpaceIDs[display.uuid] = settled
            }
            settledSpaceIDs[display.uuid] = display.currentSpaceID
        }
        guard fresh != displays else { return }
        FocusRead.invalidate()
        // Displays coming and going (as around sleep) leave the focus where the windows are.
        if DisplayChange(before: displays, now: fresh).displaysChanged { focusOverride = nil }
        // A disconnected display takes its history with it.
        previousSpaceIDs = previousSpaceIDs.filter { uuid, _ in fresh.contains { $0.uuid == uuid } }
        settledSpaceIDs = settledSpaceIDs.filter { uuid, _ in fresh.contains { $0.uuid == uuid } }
        displays = fresh
        publish(to: \.observers)
        publish(to: \.settledObservers)
    }

    private func publish(to list: ReferenceWritableKeyPath<DisplayModel, [Observer]>) {
        for i in self[keyPath: list].indices {
            change = DisplayChange(before: self[keyPath: list][i].seen, now: displays)
            self[keyPath: list][i].seen = displays
            self[keyPath: list][i].handler(self)
        }
    }

    /// Calls `handler` after every change, in the order observers were added.
    func observe(_ handler: @escaping (DisplayModel) -> Void) {
        observers.append(Observer(seen: displays, handler: handler))
    }

    /// External effects consume the snapshot after derived state (including numbering) has updated,
    /// regardless of startup registration order.
    func observeAfterUpdates(_ handler: @escaping (DisplayModel) -> Void) {
        settledObservers.append(Observer(seen: displays, handler: handler))
    }

    /// The display chosen by `focus-monitor`, else that of the front app's focused window, else the one under the
    /// cursor, else the main display.
    func focusedDisplay() -> Display? {
        focusedDisplay(window: frontWindowID)
    }

    /// As `focusedDisplay()`, taking `window` for the focused one, or none: the front app is not asked.
    func focusedDisplay(window wid: WindowID?) -> Display? {
        focusedDisplay(window: { wid })
    }

    private func focusedDisplay(window: () -> WindowID?) -> Display? {
        // The only display, without asking the front app over Accessibility which window has focus.
        if displays.count == 1 { return displays[0] }
        if let chosen = display(focusOverride) { return chosen }
        if let wid = window(), let display = display(ofWindow: wid) { return display }
        if let cursor = pointerLocation, let display = displays.first(where: { $0.frame.contains(cursor) }) {
            return display
        }
        return displays.first(where: \.isMain) ?? displays.first
    }

    /// The display with this id, if it is connected.
    func display(_ id: DisplayID?) -> Display? {
        id.flatMap { id in displays.first { $0.uuid == id } }
    }

    /// The display showing the window's Space, or failing that the one containing its frame's centre.
    func display(ofWindow wid: WindowID) -> Display? {
        if let display = display(containingSpace: windowSpace(wid)) { return display }
        let info = windowInfo(wid)
        guard info.exists else { return nil }
        return display(containing: info.frame)
    }

    /// Also accepts the model's last frame when a closing window no longer has live WindowServer information.
    func display(containing frame: CGRect) -> Display? {
        displays.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
    }

    func display(containingSpace spaceID: SpaceID?) -> Display? {
        displays.first { $0.has(spaceID) }
    }

    /// Whether the Space is one of macOS's full-screen Spaces rather than a desktop. False for a Space no display
    /// has, such as one made since the last refresh.
    func isFullscreenSpace(_ spaceID: SpaceID?) -> Bool {
        displays.contains { $0.kind(of: spaceID) == .fullscreen }
    }

    /// The Space the display was on before its current one.
    func previousSpace(on display: Display) -> SpaceID? {
        previousSpaceIDs[display.uuid]
    }

    private func readDisplays() -> [Display] {
        scuttle_displays().compactMap { d in
            // Skip a display that went away between the Space query and now; its bounds would be stale.
            guard d.displayID != 0, CGDisplayIsOnline(d.displayID) != 0 else { return nil }
            let frame = CGDisplayBounds(d.displayID)
            return Display(uuid: DisplayID(d.uuid), id: d.displayID, frame: frame, visibleArea: visibleArea(of: d.displayID, frame: frame),
                           isMain: CGDisplayIsMain(d.displayID) != 0,
                           spaces: d.spaces.map { Space(id: SpaceID($0.spaceID), kind: $0.isUser ? .desktop : .fullscreen) },
                           currentSpaceID: SpaceID(d.currentSpaceID))
        }
    }
}
