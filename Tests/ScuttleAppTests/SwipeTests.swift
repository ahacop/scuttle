import AppKit
import Testing
import ScuttleConfig
import ScuttleLayout
import ScuttlePrivate
@testable import scuttle

struct SwipeTrackerTests {
    @Test func claimsOnlyTheFirstMovement() {
        var tracker = SwipeTracker(), claims: [Int] = []
        for (phase, way): (ScuttleSwipePhase, Int) in [(.began, 0), (.changed, 0), (.changed, -1), (.changed, 1), (.ended, 1)] {
            tracker.handle(phase, way, start: { true }, claim: { claims.append($0) })
        }
        #expect(claims == [-1])
    }

    @Test func cancelledFlickDoesNotClaim() {
        var tracker = SwipeTracker(), claims = 0
        tracker.handle(.began, 0, start: { true }, claim: { _ in claims += 1 })
        tracker.handle(.cancelled, 1, start: { false }, claim: { _ in claims += 1 })
        tracker.handle(.ended, 1, start: { false }, claim: { _ in claims += 1 })
        #expect(claims == 0)
    }

    @Test func staleGestureCannotClaimEvenIfValidityReturns() {
        var tracker = SwipeTracker(), claims = 0
        tracker.handle(.began, 0, start: { true }, claim: { _ in claims += 1 })
        tracker.handle(.changed, 1, valid: false, start: { false }, claim: { _ in claims += 1 })
        tracker.handle(.ended, 1, start: { false }, claim: { _ in claims += 1 })
        #expect(claims == 0)
    }

    @Test func cancelStopsTheGestureFromClaiming() {
        var tracker = SwipeTracker(), claims = 0
        tracker.handle(.began, 0, start: { true }, claim: { _ in claims += 1 })
        tracker.cancel()
        tracker.handle(.changed, 1, start: { false }, claim: { _ in claims += 1 })
        #expect(claims == 0)
    }

    @Test func missedBeginAndIneligibleWorkspaceNeverClaim() {
        var tracker = SwipeTracker()
        for phase: ScuttleSwipePhase in [.changed, .ended, .began, .changed, .ended] {
            tracker.handle(phase, 1, start: { false }, claim: { _ in Issue.record("must not claim") })
        }
    }

    @Test func endOnlyVelocityCanClaimAndANewBeginStartsAfresh() {
        var tracker = SwipeTracker(), claims = 0
        tracker.handle(.began, 0, start: { true }, claim: { _ in claims += 1 })
        tracker.handle(.ended, 1, start: { false }, claim: { _ in claims += 1 })
        #expect(claims == 1)
        tracker.handle(.began, 0, start: { true }, claim: { _ in claims += 1 })
        tracker.handle(.changed, -1, start: { false }, claim: { _ in claims += 1 })
        #expect(claims == 2)
    }
}

struct SwipeSessionTests {
    @Test func spaceLandingBetweenEventsInvalidatesCapturedDisplay() throws {
        var session = SwipeSession()
        session.begin(display: "A", space: 10)
        let queued = try #require(session.token)
        let before = session.validate(.init(display: "A", space: 10))
        let after = session.validate(.init(display: "A", space: 11))
        #expect(before)
        #expect(!after)
        let accepts = session.accepts(queued, .init(display: "A", space: 10))
        #expect(!accepts)
    }

    @Test func deferredActionRechecksEnabledMissionControlAndDisplayRemoval() throws {
        var session = SwipeSession()
        session.begin(display: "A", space: 10)
        let queued = try #require(session.token)
        // The runtime supplies live enabled/Mission Control state, or nil when the display disappears.
        let results = [
            session.accepts(queued, nil),
            session.accepts(queued, .init(display: "B", space: 10)),
            session.accepts(queued, .init(display: "A", space: 11)),
            session.accepts(queued, .init(display: "A", space: 10, switching: true)),
            session.accepts(queued, .init(display: "A", space: 10, enabled: false)),
            session.accepts(queued, .init(display: "A", space: 10, missionControl: true)),
            session.accepts(queued, .init(display: "A", space: 10)),
        ]
        #expect(results == [false, false, false, false, false, false, true])
    }

    @Test func rapidGestureAndConfigReloadSupersedeQueuedActions() throws {
        var session = SwipeSession()
        session.begin(display: "A", space: 10)
        let old = try #require(session.token)
        session.begin(display: "A", space: 10)
        let new = try #require(session.token)
        let oldAccepted = session.accepts(old, .init(display: "A", space: 10))
        let newAccepted = session.accepts(new, .init(display: "A", space: 10))
        #expect(!oldAccepted)
        #expect(newAccepted)
        session.cancel()
        let afterCancel = session.accepts(new, .init(display: "A", space: 10))
        #expect(!afterCancel)
    }
}

struct SwipeCoordinatorTests {
    private func coordinator() -> Coordinator {
        // No start(), subscriptions, AX calls, frame writes or global AppState.
        let coordinator = Coordinator(displays: DisplayModel(), config: Config(), applier: FrameApplier())
        var workspace = Workspace(bounds: CGRect(x: 0, y: 0, width: 1000, height: 600))
        workspace.insert(1); workspace.insert(2); workspace.focus(1)
        coordinator.workspaces[10] = workspace
        coordinator.tracked[1] = TrackedWindow(.tiled(10))
        coordinator.tracked[2] = TrackedWindow(.tiled(10))
        return coordinator
    }

    @Test func queuedSwipeDoesNotFollowWindowToAnotherSpace() {
        let coordinator = coordinator()
        #expect(coordinator.swipeTarget(on: 10, from: 1, direction: .right) == 2)
        coordinator.tracked[1]?.stage = .tiled(11)
        #expect(coordinator.swipeTarget(on: 10, from: 1, direction: .right) == nil)
        coordinator.tracked[1]?.stage = .tiled(10)
        coordinator.tracked[2]?.stage = .tiled(11)
        #expect(coordinator.swipeTarget(on: 10, from: 1, direction: .right) == nil)
    }

    @Test func queuedSwipeDoesNotOverrideNewFocusOrRemovedTile() {
        let coordinator = coordinator()
        coordinator.edit(10) { $0.focus(2) }
        #expect(coordinator.swipeTarget(on: 10, from: 1, direction: .right) == nil)
        coordinator.edit(10) { $0.focus(1); $0.remove(2) }
        #expect(coordinator.swipeTarget(on: 10, from: 1, direction: .right) == nil)
    }
}

struct SwipeEventReaderTests {
    private func event(motion: Int64 = 1, phase: Int64 = 2, progress: Double = 0) -> CGEvent {
        let event = CGEvent(source: nil)!
        for (field, value) in [(55, Int64(30)), (110, 23), (123, motion), (132, phase)] {
            event.setIntegerValueField(CGEventField(rawValue: UInt32(field))!, value: value)
        }
        event.setDoubleValueField(CGEventField(rawValue: 124)!, value: progress)
        return event
    }
    private func read(_ event: CGEvent) -> (Bool, ScuttleSwipePhase, Bool, Int32) {
        var phase = ScuttleSwipePhase.began, vertical = false, way: Int32 = 0
        let read = scuttle_read_dock_swipe(event, &phase, &vertical, &way)
        return (read, phase, vertical, way)
    }

    @Test func validatesTypeMotionAndPhase() {
        #expect(read(event(motion: 3)).0 == false)
        #expect(read(event(phase: 0)).0 == false)
        #expect(read(event(phase: 16)).0 == false)
        let wrongType = event()
        wrongType.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)
        #expect(!read(wrongType).0)
        for phase: Int64 in [1, 2, 4, 8] { #expect(read(event(phase: phase)).0) }
    }

    @Test func progressAndEndVelocityUseAxisAndOppositeSigns() {
        let positive = read(event(progress: 0.5))
        let negative = read(event(progress: -0.5))
        #expect(positive.3 != 0 && positive.3 == -negative.3)
        #expect(read(event(motion: 2, progress: 0.5)).3 == -positive.3)
        let flick = event(phase: 4)
        flick.setDoubleValueField(CGEventField(rawValue: 129)!, value: 500)
        #expect(read(flick).3 == positive.3)
        let vertical = event(motion: 2, phase: 4)
        vertical.setDoubleValueField(CGEventField(rawValue: 130)!, value: 500)
        #expect(read(vertical).3 == -positive.3)
        #expect(read(event()).3 == 0)
    }

    @Test func syntheticIdentityIsPerEventAndSurvivesSerialization() throws {
        let synthetic = event(progress: 1)
        synthetic.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let tag = (Int64(0x44494E4B) << 32) | Int64(getpid())
        synthetic.setIntegerValueField(.eventSourceUserData, value: tag)
        let physical = event(progress: 1)
        physical.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        #expect(scuttle_is_own_dock_swipe(synthetic))
        #expect(!scuttle_is_own_dock_swipe(physical))
        #expect(scuttle_is_own_dock_swipe(synthetic))
        let data = try #require(synthetic.data)
        let copy = try #require(CGEvent(withDataAllocator: nil, data: data))
        #expect(scuttle_is_own_dock_swipe(copy))
        #expect(!scuttle_is_own_dock_swipe(physical))
        synthetic.setIntegerValueField(.eventSourceUserData, value: 0)
        synthetic.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
        #expect(scuttle_is_own_dock_swipe(synthetic)) // Source-PID fallback, independent of the tag.
    }
}
