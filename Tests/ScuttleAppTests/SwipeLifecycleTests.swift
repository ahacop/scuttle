import AppKit
import ScuttleConfig
import Testing
@testable import scuttle

// Exercises production SwipeFocus.update/handler/queued actions and AppState.setEnabled. No system event tap,
// event posting, global AppState, started models, config I/O or recovery journal is used.
private final class SwipeHarness {
    final class Events: SwipeEvents {
        var receive: ((CGEventType, CGEvent) -> Unmanaged<CGEvent>?)?
        var starts = 0
        var stops = 0
        var reenables = 0
        var listening: Bool { receive != nil }
        func start(_ receive: @escaping (CGEventType, CGEvent) -> Unmanaged<CGEvent>?) -> Bool {
            starts += 1
            self.receive = receive
            return true
        }
        func stop() { stops += 1; receive = nil }
        func reenable() { reenables += 1 }
        func send(_ event: CGEvent, type: CGEventType = .null) -> Bool {
            guard let receive else { return true } // With no tap, the system receives the event unchanged.
            return receive(type, event) != nil
        }
    }

    final class State {
        var snapshot: SwipeSession.Snapshot? = .init(display: "A", space: 10)
        var edge = false
        var claims = 0
        var focuses = 0
        var pending: [() -> Void] = []

        func flush() {
            let actions = pending
            pending.removeAll()
            actions.forEach { $0() }
        }
    }

    let events = Events()
    let state = State()
    let focus: SwipeFocus
    var config = Swipe()

    init() {
        let state = self.state
        focus = SwipeFocus(events: events, context: .init(
            begin: { _ in state.snapshot },
            snapshot: { _ in state.snapshot },
            focus: { _, _ in
                state.claims += 1
                return state.edge ? nil : { state.focuses += 1 }
            }
        ), enqueue: { state.pending.append($0) })
        config.enabled = true
        focus.update(config: config)
    }

    /// Sends a Dock swipe event and says whether the tap passed it on.
    @discardableResult
    func send(_ phase: Int64, way: Double = 0, vertical: Bool = false, pid: pid_t = 0) -> Bool {
        let event = CGEvent(source: nil)!
        for (field, value) in [(55, Int64(30)), (110, 23), (123, vertical ? 2 : 1), (132, phase)] {
            event.setIntegerValueField(CGEventField(rawValue: UInt32(field))!, value: value)
        }
        event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(pid))
        event.setDoubleValueField(CGEventField(rawValue: 124)!, value: way)
        return events.send(event)
    }

    /// A whole sideways swipe: began, moved, ended. True if every event of it was passed on.
    @discardableResult
    func swipe(way: Double = 1) -> Bool {
        [send(1), send(2, way: way), send(2, way: way), send(4, way: way)].allSatisfy { $0 }
    }
}

struct SwipeLifecycleTests {
    @Test func everyEventPassesThroughAndASidewaysSwipeFocusesOnce() {
        let h = SwipeHarness()
        #expect(h.swipe())
        h.state.flush()
        #expect(h.state.claims == 1)
        #expect(h.state.focuses == 1)
    }

    @Test func aSwipeWithNoColumnThatWayOnlyGoesToMacOS() {
        let h = SwipeHarness()
        h.state.edge = true
        #expect(h.swipe())
        #expect(h.state.claims == 1)
        #expect(h.state.pending.isEmpty)
    }

    @Test func verticalAndOwnSwipesAreNotClaimed() {
        let h = SwipeHarness()
        #expect(h.send(1, vertical: true))
        #expect(h.send(2, way: 1, vertical: true))
        #expect(h.send(4, way: 1, vertical: true))
        #expect(h.send(1, pid: getpid()))
        #expect(h.send(2, way: 1, pid: getpid()))
        #expect(h.send(4, way: 1, pid: getpid()))
        h.state.flush()
        #expect(h.state.claims == 0)
    }

    @Test(arguments: [false, true])
    func configReloadCancelsTheGestureAndTheNextUsesTheNewConfig(disable: Bool) {
        let h = SwipeHarness()
        #expect(h.send(1))
        if disable { h.config.enabled = false }
        h.focus.update(config: h.config)
        #expect(h.events.listening == !disable) // Nothing is held, so disabling stops the tap at once.
        #expect(h.send(2, way: 1))
        #expect(h.send(4, way: 1))
        h.state.flush()
        #expect(h.state.claims == 0)
        #expect(h.swipe())
        h.state.flush()
        #expect(h.state.focuses == (disable ? 0 : 1))
    }

    @Test func appDisableEnableBetweenCallbacksDoesNotReviveGesture() {
        let h = SwipeHarness()
        let app = AppState(swipeFocus: h.focus)
        h.send(1)
        app.setEnabled(false)
        app.setEnabled(true) // No callback or disabled snapshot occurs between these transitions.
        h.send(2, way: 1)
        h.send(4, way: 1)
        h.state.flush()
        #expect(h.state.claims == 0)
        #expect(h.state.focuses == 0)
        h.swipe()
        h.state.flush()
        #expect(h.state.focuses == 1)
    }

    @Test func appDisableEnableCancelsAlreadyQueuedFocus() {
        let h = SwipeHarness()
        let app = AppState(swipeFocus: h.focus)
        h.send(1)
        h.send(2, way: 1)
        #expect(h.state.pending.count == 1)
        app.setEnabled(false)
        app.setEnabled(true)
        h.state.flush() // State snapshot has stayed enabled and on Space 10 throughout the test.
        #expect(h.state.focuses == 0)
        #expect(h.send(4, way: 1))
    }

    @Test func configReloadCancelsQueuedFocus() {
        let h = SwipeHarness()
        h.send(1)
        h.send(2, way: 1)
        h.focus.update(config: h.config)
        h.state.flush()
        #expect(h.state.focuses == 0)
        #expect(h.send(4, way: 1))
    }

    @Test func actualHandlerCancelsSpaceLandingAndPendingActions() {
        let h = SwipeHarness()
        h.send(1)
        h.state.snapshot = .init(display: "A", space: 11)
        #expect(h.send(2, way: 1))
        #expect(h.send(4, way: 1))
        h.state.flush()
        #expect(h.state.claims == 0)
        h.send(1)
        h.send(2, way: 1)
        h.state.snapshot?.missionControl = true
        h.state.flush()
        #expect(h.state.focuses == 0)
    }

    @Test func tapInterruptionCancelsQueuedFocus() {
        let h = SwipeHarness()
        h.send(1)
        h.send(2, way: 1)
        let event = CGEvent(source: nil)!
        #expect(h.events.send(event, type: .tapDisabledByTimeout))
        h.state.flush()
        #expect(h.state.focuses == 0)
        #expect(h.events.reenables == 1)
        #expect(h.send(1))
    }
}
