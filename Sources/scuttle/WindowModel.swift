import AppKit
import ScuttleIDs
import ScuttlePrivate

// A window as WindowServer sees it. Identity includes the owner pid and when scuttle first saw
// the window, so a window ID reused by WindowServer is never mistaken for the old window.
struct Window {
    struct Identity: Hashable {
        let id: WindowID
        let pid: pid_t
        let firstSeen: Date  // model start for windows that existed before it
    }

    let identity: Identity
    let appName: String?
    let bundleID: String?
    var frame: CGRect = .zero
    var level = 0
    var spaceID: SpaceID?
    var isOrderedIn = false
    var isDocument = false
    var isVisible = false
    var isMinimized = false
    var cornerRadius = 0

    var id: WindowID { identity.id }
    var pid: pid_t { identity.pid }

    // Tileable: normal layer, on screen, visible (not minimized), a document window rather than a sheet,
    // panel or popup.
    var isNormal: Bool { level == 0 && isOrderedIn && isVisible && isDocument }

    /// On screen for certain, whatever kind of window it is: ordered in, visible and not minimized. The window
    /// server can still call a window visible for a moment after it is minimized.
    var isShown: Bool { isOrderedIn && isVisible && !isMinimized }
}

struct WindowEvent {
    /// What the event did to a window the model keeps, with the window it did it to.
    enum Subject {
        /// No window the model keeps: a Space or front app event, or one about a window it does not track.
        case none
        case added(Window)
        /// The window after the change. `frameOnly`: only its frame was read and can have changed, as on one
        /// frame of a drag, a resize or a glide.
        case updated(Window, frameOnly: Bool)
        /// The window's last known state.
        case removed(Window)
    }

    let kind: ScuttleEventKind
    let subject: Subject
    let pid: pid_t       // window owner, or the new front app for .frontApp
    let spaceID: SpaceID?  // from the payload, when it carries one
    let time: Date

    /// The window the event is about, if the model keeps it.
    var window: Window? {
        switch subject {
        case .none: nil
        case .added(let window), .updated(let window, _), .removed(let window): window
        }
    }

    var isRemoval: Bool {
        if case .removed = subject { true } else { false }
    }

    var frameOnly: Bool {
        if case .updated(_, frameOnly: true) = subject { true } else { false }
    }

    /// The change in a word, for `scuttle debug events`.
    var changeName: String {
        switch subject {
        case .none: "none"
        case .added: "added"
        case .updated: "updated"
        case .removed: "removed"
        }
    }
}

// The window table, seeded from WindowServer and kept current by its notifications.
// Main thread only: SkyLight's callbacks are hopped to the main queue before they touch it.
final class WindowModel {
    private(set) var windows: [WindowID: Window] = [:]
    /// When the table was seeded. Windows first seen after it were created while scuttle ran.
    private(set) var seededAt = Date.distantFuture
    private var observers: [(WindowEvent) -> Void] = []
    /// Windows that moved lately, by the full re-read each gets once it has been still for a moment. See `moved`.
    private var settling: [WindowID: DispatchWorkItem] = [:]

    private let ownPID = getpid()

    init(windows: [Window] = []) {
        self.windows = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
    }

    /// Subscribes to the shared WindowServer stream and seeds the table. False if WindowServer refused.
    /// Call once.
    func start() -> Bool {
        guard EventHub.shared.subscribe({ [weak self] event in self?.handle(event) }) else { return false }
        seed()
        return true
    }

    /// Calls `handler` with every change once the model has taken it in, in the order observers were added.
    func observe(_ handler: @escaping (WindowEvent) -> Void) {
        observers.append(handler)
    }

    // Sanity pass for callers that suspect drift: drops windows that no longer exist,
    // adds any the events missed, refreshes the rest. Publishes what changed.
    func reconcile() {
        for window in windows.values where !windowInfo(window.id).exists {
            remove(window.id, kind: .windowDestroy)
        }
        reconcile(allWindowIDs())
    }

    /// The sanity pass for some windows only: adds those the events missed, refreshes the rest and drops those that
    /// no longer exist. Publishes what changed.
    func reconcile(_ ids: [WindowID]) {
        for id in ids {
            if windows[id] == nil {
                add(id, spaceID: nil, kind: .windowCreate)
            } else {
                refresh(id, kind: .windowUpdate)
            }
        }
    }

    private func seed() {
        let now = Date()
        seededAt = now
        for id in allWindowIDs() {
            if let window = makeWindow(id, spaceID: nil, firstSeen: now) { windows[id] = window }
        }
        watch()
    }

    private func handle(_ event: ScuttleEvent) {
        // Space and front app events carry no window.
        guard let id = WindowID(nonZero: event.windowID) else {
            return publish(event.kind, .none, pid: event.pid, spaceID: SpaceID(nonZero: event.spaceID))
        }
        switch event.kind {
        case .windowCreate:
            // A reused ID from another process is a new window.
            if let old = windows[id], old.pid != event.pid { remove(id, kind: .windowDestroy) }
            if windows[id] == nil {
                add(id, spaceID: SpaceID(nonZero: event.spaceID), kind: event.kind, pid: event.pid)
            } else {
                refresh(id, kind: event.kind)
            }
        case .windowDestroy:
            // JankyBorders treats 1326 as "left this Space"; the window may still exist elsewhere.
            if windowInfo(id).exists { refresh(id, kind: event.kind) } else { remove(id, kind: event.kind, pid: event.pid) }
        case .windowClose:
            remove(id, kind: event.kind, pid: event.pid)
        case .spaceChange, .spaceCreated, .spaceDestroyed, .frontApp:
            publish(event.kind, .none, pid: event.pid, spaceID: SpaceID(nonZero: event.spaceID))
        case .windowMove where windows[id] != nil, .windowResize where windows[id] != nil:
            reframed(id, kind: event.kind)
        default:
            if windows[id] != nil {
                refresh(id, kind: event.kind)
            } else {
                publish(event.kind, .none, pid: event.pid)
            }
        }
    }

    // `pid` is the raw event's, published when the window is not one the model keeps.
    private func add(_ id: WindowID, spaceID: SpaceID?, kind: ScuttleEventKind, pid: pid_t = 0) {
        guard let window = makeWindow(id, spaceID: spaceID, firstSeen: Date()) else {
            publish(kind, .none, pid: pid, spaceID: spaceID)
            return
        }
        windows[id] = window
        watch()
        publish(kind, .added(window), pid: window.pid, spaceID: spaceID)
    }

    // `pid` is the raw event's, published when the model did not know the window.
    private func remove(_ id: WindowID, kind: ScuttleEventKind, pid: pid_t = 0) {
        settling.removeValue(forKey: id)?.cancel()
        guard let window = windows.removeValue(forKey: id) else {
            publish(kind, .none, pid: pid)
            return
        }
        watch()
        publish(kind, .removed(window), pid: window.pid)
    }

    /// Re-reads a known window, its Space included, and publishes it as updated (or removed, if it is gone).
    /// Does nothing for a window the model does not know.
    func refresh(_ id: WindowID, kind: ScuttleEventKind = .windowUpdate) {
        // Any full read supersedes the one waiting for the window to settle.
        settling.removeValue(forKey: id)?.cancel()
        guard var window = windows[id] else { return }
        let info = windowInfo(id)
        guard info.exists else { return remove(id, kind: kind) }
        apply(info, to: &window)
        window.spaceID = windowSpace(id)
        windows[id] = window
        publish(kind, .updated(window, frameOnly: false), pid: window.pid)
    }

    /// A move or a resize comes on every frame of a drag or a glide, so it reads only the frame: one round trip to the
    /// window server where the full read is seven. The full re-read waits until the window has been still for a
    /// moment, for whatever changed along with it, such as its Space when it is dropped on another display.
    private func reframed(_ id: WindowID, kind: ScuttleEventKind) {
        guard var window = windows[id] else { return }
        let frame = windowFrame(id)
        guard !frame.isNull else { return refresh(id, kind: kind) }
        window.frame = frame
        windows[id] = window
        publish(kind, .updated(window, frameOnly: true), pid: window.pid)
        settling[id]?.cancel()
        let settle = DispatchWorkItem { [weak self] in self?.refresh(id) }
        settling[id] = settle
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: settle)
    }

    // nil for scuttle's own windows, windows that are already gone and child windows.
    private func makeWindow(_ id: WindowID, spaceID: SpaceID?, firstSeen: Date) -> Window? {
        let info = windowInfo(id)
        guard info.exists, info.pid != 0, info.pid != ownPID, info.parentID == 0 else { return nil }
        let app = NSRunningApplication(processIdentifier: info.pid)
        var window = Window(
            identity: .init(id: id, pid: info.pid, firstSeen: firstSeen),
            appName: app?.localizedName,
            bundleID: app?.bundleIdentifier
        )
        apply(info, to: &window)
        window.spaceID = spaceID ?? windowSpace(id)
        return window
    }

    private func apply(_ info: ScuttleWindowInfo, to window: inout Window) {
        window.frame = info.frame
        window.level = Int(info.level)
        window.isOrderedIn = info.isOrderedIn
        window.isDocument = info.isDocument
        window.isVisible = info.isVisible
        window.isMinimized = info.isMinimized
        // Read once: SkyLight leaks a radius that is not a whole number on every read. A window that reported none
        // yet, as it may while it is still being set up, is asked again; a radius of 0 never leaks.
        if window.cornerRadius == 0 { window.cornerRadius = Int(scuttle_window_corner_radius(window.id.rawValue)) }
    }

    private func watch() {
        let ids = windows.keys.map(\.rawValue)
        scuttle_events_watch_windows(ids, Int32(ids.count))
    }

    private func publish(_ kind: ScuttleEventKind, _ subject: WindowEvent.Subject, pid: pid_t, spaceID: SpaceID? = nil) {
        let event = WindowEvent(kind: kind, subject: subject, pid: pid, spaceID: spaceID, time: Date())
        observers.forEach { $0(event) }
    }
}
