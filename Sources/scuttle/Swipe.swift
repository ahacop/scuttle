import AppKit
import ScuttleConfig
import ScuttleLayout
import ScuttlePrivate

// Main thread only. Watches the Dock's swipe and never changes or drops any of it: macOS switches Space as it
// always does, and a sideways swipe on a workspace with a column to that side also focuses that column.
final class SwipeFocus {
    struct Context {
        var begin: (CGPoint) -> SwipeSession.Snapshot?
        var snapshot: (SwipeSession.Token) -> SwipeSession.Snapshot?
        var focus: (SwipeSession.Token, Side) -> (() -> Void)?
    }

    private let events: SwipeEvents
    private let context: Context
    private let enqueue: (@escaping () -> Void) -> Void
    private var config = Swipe()
    private var enabled = true
    private var listening = false
    private var tracker = SwipeTracker()
    private var session = SwipeSession()

    init(events: SwipeEvents = EventTap(name: "swipe", mask: scuttle_dock_swipe_event_mask()), context: Context = .live,
         enqueue: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }) {
        self.events = events
        self.context = context
        self.enqueue = enqueue
    }

    func update(config: Swipe) {
        self.config = config
        cancelActions()
        listen()
    }

    /// Called synchronously at the app's enable boundary, before tiling/restoration can pump the run loop.
    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if !on { cancelActions() }
        listen()
    }

    private func cancelActions() {
        session.cancel()
        tracker.cancel()
    }

    /// The tap runs only while swipes may focus. Stopping it mid-gesture loses nothing, since it holds none of it.
    private func listen() {
        let needed = config.enabled && enabled
        if needed, !listening {
            listening = events.start { [weak self] type, event in
                guard let self else { return Unmanaged.passUnretained(event) }
                self.handle(type, event)
                return Unmanaged.passUnretained(event)
            }
        } else if !needed, listening {
            events.stop()
            listening = false
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            cancelActions()
            if listening { events.reenable() }
            return
        }
        if scuttle_is_own_dock_swipe(event) { return }
        var phase = ScuttleSwipePhase.began, vertical = false, way: Int32 = 0
        guard scuttle_read_dock_swipe(event, &phase, &vertical, &way) else { return }
        if phase == .cancelled { session.cancel() }
        let valid = phase == .began || session.validate(snapshot())
        tracker.handle(phase, Int(way), valid: valid,
                       start: { begin(at: event.location, vertical: vertical) },
                       claim: { claim($0) })
    }

    private func snapshot() -> SwipeSession.Snapshot? {
        guard config.enabled, enabled, let token = session.token else { return nil }
        return context.snapshot(token)
    }

    /// Starts a sideways swipe. Swipes up and down are always macOS's: a column holds one window, so there is
    /// nothing above or below to focus.
    private func begin(at point: CGPoint, vertical: Bool) -> Bool {
        session.cancel()
        guard !vertical, config.enabled, enabled,
              let snapshot = context.begin(point), snapshot.enabled,
              !snapshot.missionControl, !snapshot.switching else { return false }
        session.begin(display: snapshot.display, space: snapshot.space)
        return true
    }

    private func claim(_ way: Int) {
        guard session.validate(snapshot()), let token = session.token,
              let action = context.focus(token, swipeDirection(way)) else { return }
        deferAction(token, action)
    }

    private func deferAction(_ token: SwipeSession.Token, _ action: @escaping () -> Void) {
        enqueue { [weak self] in
            guard let self, self.session.accepts(token, self.snapshot()) else { return }
            action()
        }
    }
}

private func swipeDirection(_ way: Int) -> Side {
    way > 0 ? .right : .left
}

extension SwipeFocus.Context {
    static let live = Self(
        begin: { point in
            guard AppState.shared.enabled, !MissionControl.shared.active,
                  let display = AppState.shared.displays.displays.first(where: { $0.frame.contains(point) }),
                  SpaceSwitcher.shared.target(on: display.uuid) == nil,
                  shownSpace(onDisplay: display.uuid) == display.currentSpaceID,
                  let workspace = AppState.shared.coordinator?.workspace(on: display),
                  [-1, 1].contains(where: { workspace.swipeTarget(swipeDirection($0)) != nil }) else { return nil }
            return .init(display: display.uuid, space: display.currentSpaceID)
        },
        snapshot: { token in
            guard AppState.shared.displays.displays.contains(where: { $0.uuid == token.display }) else { return nil }
            return .init(display: token.display, space: shownSpace(onDisplay: token.display),
                         switching: SpaceSwitcher.shared.target(on: token.display) != nil,
                         enabled: AppState.shared.enabled, missionControl: MissionControl.shared.active)
        },
        focus: { token, direction in
            guard let coordinator = AppState.shared.coordinator,
                  let from = coordinator.workspaces[token.space]?.focused,
                  coordinator.swipeTarget(on: token.space, from: from, direction: direction) != nil else { return nil }
            return { [weak coordinator] in
                guard let coordinator,
                      let id = coordinator.swipeTarget(on: token.space, from: from, direction: direction),
                      case .ran(let focused?) = coordinator.command(on: from, { $0.focus(id); return $0.focused }) else { return }
                coordinator.focus(focused)
            }
        }
    )
}

/// Transport only. Injection lets lifecycle tests use the actual handler without installing a system tap.
protocol SwipeEvents: AnyObject {
    func start(_ receive: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?) -> Bool
    func stop()
    func reenable()
}

/// The real transport: a tap on the Dock's swipe events.
extension EventTap: SwipeEvents {}

/// Identity and lifetime of a gesture, including its queued action. A new begin or config update supersedes it.
struct SwipeSession {
    struct Token: Equatable {
        let generation: UInt64
        let display: DisplayID
        let space: SpaceID
    }
    struct Snapshot {
        let display: DisplayID
        let space: SpaceID
        var switching = false
        var enabled = true
        var missionControl = false
    }
    private var generation: UInt64 = 0
    private(set) var token: Token?

    mutating func cancel() { generation &+= 1; token = nil }
    mutating func begin(display: DisplayID, space: SpaceID) {
        cancel()
        token = Token(generation: generation, display: display, space: space)
    }
    mutating func validate(_ snapshot: Snapshot?) -> Bool {
        guard let token, accepts(token, snapshot) else { cancel(); return false }
        return true
    }
    func accepts(_ expected: Token, _ snapshot: Snapshot?) -> Bool {
        guard token == expected, let snapshot else { return false }
        return snapshot.display == expected.display && snapshot.space == expected.space
            && !snapshot.switching && snapshot.enabled && !snapshot.missionControl
    }
}

/// One claim per gesture: the first sideways movement of a swipe that began where it may focus. A swipe that
/// went stale or was cancelled claims nothing more until the next one begins.
struct SwipeTracker {
    private var undecided = false

    mutating func cancel() { undecided = false }

    /// `start` says whether the swipe that is beginning may focus; `claim` is given the way it first moves.
    mutating func handle(_ phase: ScuttleSwipePhase, _ way: Int, valid: Bool = true, start: () -> Bool, claim: (Int) -> Void) {
        if phase == .began {
            undecided = start()
        } else if !valid || phase == .cancelled {
            undecided = false
        } else if undecided, way != 0 {
            undecided = false
            claim(way)
        }
        if phase == .ended { undecided = false }
    }
}
