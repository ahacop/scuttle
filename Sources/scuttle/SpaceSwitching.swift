import AppKit
import ScuttleIDs
import ScuttlePrivate

// Switching a display's Space with mimi's swipe. Shared by the app, the dispatcher and the activation follower.

/// Nanoseconds since boot, not counting sleep.
func uptime() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

/// Swipes the display to one of its Spaces, full-screen ones included. False if it is already there.
/// Returns once the swipe is posted; `SpaceSwitcher` confirms it and coalesces rapid requests. `landed` runs
/// once the display is on the Space, unless a newer request replaced this one first.
/// A switch to or from one of macOS's full-screen Spaces slides (`Coordinator.spaceSlide`) when the two Spaces are
/// next to each other; any other cuts.
@discardableResult
func switchSpace(toSpaceID target: SpaceID, on display: Display, landed: (() -> Void)? = nil) -> Bool {
    let slide = AppState.shared.coordinator?.spaceSlide(from: display.currentSpaceID, to: target) ?? 0
    return SpaceSwitcher.shared.request(target, on: display.uuid, slide: slide, landed: landed)
}

/// The Space the display is on, or is switching to while a switch is in flight, or a slide waits to start one.
func targetSpaceID(on display: Display) -> SpaceID {
    SpaceSwitcher.shared.destination(on: display.uuid) ?? display.currentSpaceID
}

// Native movement is not cancellable. Keep its ownership until WindowServer acknowledges the posted
// destination, even after giving up the logical request, or until it is clearly lost: the display never left the
// Space it was posted from. New requests only replace the queued target.
final class SpaceSwitcher {
    static let shared = SpaceSwitcher()

    private struct Request {
        let target: SpaceID
        /// Seconds the switch slides for; 0 cuts.
        var slide: Double
        let landed: (() -> Void)?
        let startedAt: UInt64
    }

    private struct Flight {
        var request: Request?
        var posted: SpaceID?
        /// The Space the display was on when the movement was posted.
        var postedFrom: SpaceID?
        var postedAt: UInt64 = 0
        var dockProcess: pid_t?
        /// When the slide that was posted is over, wherever it left the display.
        var slideOverAt: UInt64?
    }

    private let currentSpace: (DisplayID) -> SpaceID
    private let dockProcess: () -> pid_t?
    private let spaceIDs: (DisplayID) -> [SpaceID]
    private let swipe: (Int32, Int32, DisplayID) -> Bool
    private let slide: (Int32, Int32, DisplayID, Double) -> Bool
    private let clock: () -> UInt64
    private let pollAutomatically: Bool
    private var flights: [DisplayID: Flight] = [:]
    /// Where a display is to go once whoever holds it asks for the switch: a slide between workspaces, until its
    /// picture of the screen is up. Nothing moves and nothing is announced for it.
    private var held: [DisplayID: SpaceID] = [:]
    private var timer: Timer?
    // Cursor warping pumps the run loop. Neither polls nor reentrant requests may post inside a post.
    private var posting = false
    // Preserve the old two-second give-up budget, without treating it as native cancellation.
    private let requestTimeout: UInt64 = 2_000_000_000
    // How long after its paced time a slide may take to land before it is taken to have fallen short. The Dock
    // lands a slide within a frame or two of its end; between the Spaces of a long one it is given 20 ms each.
    private let slideSettle: UInt64 = 500_000_000
    // The Dock lands a movement within a frame or two. One that hasn't moved the display off the Space it was posted
    // from in this long was dropped, as when an app took focus meanwhile: holding it for good wedged every later
    // switch on that display. Late enough that a replay can't overshoot behind it.
    private let lostTimeout: UInt64 = 5_000_000_000

    /// Starts and retargets logical requests; intermediate native steps do not announce new targets.
    var onTarget: ((DisplayID, SpaceID) -> Void)?
    /// Logical completion, including give-up. Outstanding native movement remains owned after give-up.
    var onSettled: ((DisplayID) -> Void)?

    init(currentSpace: @escaping (DisplayID) -> SpaceID = { shownSpace(onDisplay: $0) },
         spaceIDs: @escaping (DisplayID) -> [SpaceID] = { uuid in
             scuttle_displays().first { $0.uuid == uuid.rawValue }?.spaces.map { SpaceID($0.spaceID) } ?? []
         },
         swipe: @escaping (Int32, Int32, DisplayID) -> Bool = { from, to, uuid in
             ActivationFollower.noteOwnSwitch()
             return scuttle_switch_to_space_index(from, to, uuid.rawValue as CFString)
         },
         slide: @escaping (Int32, Int32, DisplayID, Double) -> Bool = { from, to, uuid, seconds in
             ActivationFollower.noteOwnSwitch()
             return scuttle_slide_to_space_index(from, to, uuid.rawValue as CFString, seconds)
         },
         clock: @escaping () -> UInt64 = uptime, pollAutomatically: Bool = true,
         dockProcess: @escaping () -> pid_t? = {
             NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
         }) {
        self.currentSpace = currentSpace
        self.dockProcess = dockProcess
        self.spaceIDs = spaceIDs
        self.swipe = swipe
        self.slide = slide
        self.clock = clock
        self.pollAutomatically = pollAutomatically
    }

    /// The logical target; nil after give-up so workspace hooks can settle the failed request.
    func target(on uuid: DisplayID) -> SpaceID? { flights[uuid]?.request?.target }

    /// Where the display is still headed, including a destination held for a switch not asked for yet and a late
    /// native landing after logical give-up. This is the one answer to it: command resolution must not mistake the
    /// currently observed Space for a settled destination.
    func destination(on uuid: DisplayID) -> SpaceID? { held[uuid] ?? target(on: uuid) ?? flights[uuid]?.posted }

    /// Whether a switch has been asked for on the display and is not over, a held destination aside.
    func isMoving(_ uuid: DisplayID) -> Bool { flights[uuid] != nil }

    /// Holds `target` as the display's destination until a switch is requested on it or the hold is released.
    func hold(_ target: SpaceID, on uuid: DisplayID) { held[uuid] = target }

    /// Gives up a held destination: the display stays where it is headed otherwise.
    func release(on uuid: DisplayID) { held[uuid] = nil }

    /// Includes unacknowledged native movement whose logical request has timed out.
    var switching: Bool { !flights.isEmpty }

    /// `slide`: the seconds to slide to the Space for, where it is the next one along; 0 cuts to the Space.
    func request(_ target: SpaceID, on uuid: DisplayID, slide: Double = 0, landed: (() -> Void)? = nil) -> Bool {
        held[uuid] = nil
        let previous = flights[uuid]?.request?.target
        if flights[uuid] == nil {
            guard currentSpace(uuid) != target else { return false }
            flights[uuid] = Flight()
        }
        flights[uuid]!.request = Request(target: target, slide: slide, landed: landed, startedAt: clock())
        if previous != target { onTarget?(uuid, target) }
        if !posting, flights[uuid]?.posted == nil { post(on: uuid) }
        startPolling()
        return true
    }

    private func post(on uuid: DisplayID) {
        guard var flight = flights[uuid], flight.posted == nil, let request = flight.request else { return }
        let spaces = spaceIDs(uuid)
        let current = currentSpace(uuid)
        guard let from = spaces.firstIndex(of: current), let target = spaces.firstIndex(of: request.target) else {
            return finish(uuid, "switch: Space \(request.target) is not on display \(uuid)")
        }
        guard from != target else { return finish(uuid, "switch: display \(uuid) reached Space \(current)", landed: true) }
        // The whole movement goes in one batch, redrawn only at the end. It may not be replayed or retargeted
        // while outstanding.
        // Only to the Space next door. The Dock draws every Space on the way, so a slide across several showed
        // each workspace in between flying past; macOS's own switch shows only the two. Further away is a cut.
        let seconds = abs(target - from) == 1 ? request.slide : 0
        flight.posted = spaces[target]
        flight.postedFrom = current
        flight.postedAt = clock()
        flight.dockProcess = dockProcess()
        flight.slideOverAt = seconds > 0 ? flight.postedAt + UInt64(seconds * 1e9) + slideSettle : nil
        flights[uuid] = flight
        posting = true
        let ok = seconds > 0 ? slide(Int32(from + 1), Int32(target + 1), uuid, seconds) : swipe(Int32(from + 1), Int32(target + 1), uuid)
        posting = false
        if !ok { finish(uuid, "switch: posting the swipe to Space \(target + 1) failed") }
    }

    func poll() {
        guard !posting else { return }
        // A native post pumps the run loop, so read each flight afresh.
        let dock = dockProcess()
        for uuid in Array(flights.keys) {
            guard var flight = flights[uuid] else { continue }
            if let posted = flight.posted {
                // A native endpoint is meaningful only in the context it was posted into. Never carry
                // its relative intent over to replacement Spaces, a reconnected display or a new Dock.
                // This invalidates the request, rather than claiming the old movement succeeded.
                guard dock == flight.dockProcess, spaceIDs(uuid).contains(posted) else {
                    finish(uuid, "switch: native context changed while waiting for Space \(posted) on display \(uuid)")
                    continue
                }
            }
            if let posted = flight.posted {
                let current = currentSpace(uuid)
                // Unlike a batch, a slide is over at a known time: every event of it has been posted, and the Dock
                // has settled wherever they took it. Short of the destination, nothing native is outstanding, so
                // the rest of the way is posted anew, without a slide.
                let lost = current == flight.postedFrom && clock() - flight.postedAt > lostTimeout
                let stopped = !lost && flight.slideOverAt.map { clock() > $0 } == true
                if current == posted {
                    flight.posted = nil
                    flights[uuid] = flight
                } else if lost || stopped {
                    warn(lost
                        ? "switch: the move to Space \(posted) on display \(uuid) never left Space \(current); taking it as lost"
                        : "switch: the slide to Space \(posted) on display \(uuid) stopped on Space \(current)")
                    flight.posted = nil
                    flight.postedFrom = nil
                    flight.slideOverAt = nil
                    flight.request?.slide = 0
                    flights[uuid] = flight
                }
            }
            if flight.posted == nil {
                if flight.request == nil {
                    flights.removeValue(forKey: uuid) // late acknowledgment of an abandoned request
                } else {
                    post(on: uuid)
                }
            } else if let posted = flight.posted, let request = flight.request,
                      clock() - max(flight.postedAt, request.startedAt) > requestTimeout {
                // A timeout cannot revoke an event already sent to Dock. Retire only the logical request;
                // keep the pending destination, so neither a new request nor a late landing can replay it.
                flights[uuid]!.request = nil
                warn("switch: gave up on Space \(request.target); waiting for pending Space \(posted) on display \(uuid)")
                onSettled?(uuid)
            }
        }
        if flights.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    private func finish(_ uuid: DisplayID, _ message: String, landed: Bool = false) {
        guard let flight = flights.removeValue(forKey: uuid) else { return }
        log("\(message)")
        if flight.request != nil { onSettled?(uuid) }
        if landed { flight.request?.landed?() }
    }

    private func startPolling() {
        guard pollAutomatically, timer == nil, !flights.isEmpty else { return }
        let timer = Timer(timeInterval: 0.01, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
