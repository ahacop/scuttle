import ScuttleIDs
import Foundation
import Testing
@testable import scuttle

struct SpaceSwitcherTests {
    private final class World {
        var now: UInt64 = 0
        var current: [DisplayID: SpaceID] = ["A": 1, "B": 101]
        // Noncontiguous IDs include a full-screen Space between ordinary desktops.
        var spaces: [DisplayID: [SpaceID]] = ["A": [1, 13, 99, 15, 16, 17], "B": [101, 113, 114]]
        var posts: [String] = []
        var slides: [String] = []
        var settlements: [DisplayID] = []
        var targets: [SpaceID] = []
        var duringPost: (() -> Void)?
        var ok = true
        var dock: pid_t? = 42
        lazy var switcher = SpaceSwitcher(currentSpace: { [unowned self] in current[$0] ?? 0 },
                                         spaceIDs: { [unowned self] in spaces[$0] ?? [] },
                                         swipe: { [unowned self] from, to, uuid in
                                             posts.append("\(uuid):\(from)->\(to)")
                                             let action = duringPost
                                             duringPost = nil
                                             action?()
                                             return ok
                                         },
                                         slide: { [unowned self] from, to, uuid, seconds in
                                             slides.append("\(uuid):\(from)->\(to) \(Int((seconds * 1000).rounded())) ms")
                                             return ok
                                         }, clock: { [unowned self] in now },
                                         pollAutomatically: false,
                                         dockProcess: { [unowned self] in dock })
        init() {
            switcher.onSettled = { [unowned self] in settlements.append($0) }
            switcher.onTarget = { [unowned self] _, target in targets.append(target) }
        }
        func observe(_ id: SpaceID, on uuid: DisplayID = "A") {
            current[uuid] = id
            switcher.poll()
        }
    }

    @Test func aHeldDestinationIsWhereTheDisplayIsHeadedUntilItsSwitchIsAskedForOrGivenUp() {
        let w = World()
        w.switcher.hold(15, on: "A")
        #expect(w.switcher.destination(on: "A") == 15)
        #expect(w.switcher.destination(on: "B") == nil)
        // Nothing moves and nothing is announced: the slide's picture is not up yet.
        #expect(!w.switcher.switching && !w.switcher.isMoving("A"))
        #expect(w.switcher.target(on: "A") == nil)
        #expect(w.posts.isEmpty && w.targets.isEmpty)

        w.switcher.release(on: "A")
        #expect(w.switcher.destination(on: "A") == nil)

        // The request takes the hold's place, and a landing leaves nothing behind.
        w.switcher.hold(15, on: "A")
        #expect(w.switcher.request(16, on: "A"))
        #expect(w.switcher.destination(on: "A") == 16)
        w.observe(16)
        #expect(w.switcher.destination(on: "A") == nil)
    }

    @Test func stalledMovementIsNeverRetriedAndSpacesOnTheWayAreNotLandings() {
        let w = World()
        var landed = 0
        #expect(w.switcher.request(15, on: "A", landed: { landed += 1 }))
        w.now = 1_200_000_000
        w.switcher.poll()
        #expect(w.posts == ["A:1->4"])
        w.observe(13)
        w.observe(99) // full-screen Space is an actual native ordinal, not a numbered workspace
        #expect(w.posts == ["A:1->4"])
        #expect(landed == 0)
        w.observe(15)
        #expect(landed == 1)
        #expect(w.settlements == ["A"])
        #expect(!w.switcher.switching)
    }

    @Test func retargetToObservedOriginCannotReversePendingMovement() {
        let w = World()
        var oldArrival = false
        var latestArrival = false
        _ = w.switcher.request(15, on: "A", landed: { oldArrival = true })
        _ = w.switcher.request(1, on: "A", landed: { latestArrival = true })
        w.now = 1_500_000_000
        w.switcher.poll()
        #expect(w.posts.count == 1)
        #expect(!latestArrival)
        w.observe(15)
        #expect(w.posts.last == "A:4->1")
        w.observe(1)
        #expect(!oldArrival)
        #expect(latestArrival)
    }

    @Test func giveUpRetainsNativeOwnershipAndLateLandingDoesNotActivate() {
        let w = World()
        var arrived = false
        _ = w.switcher.request(15, on: "A", landed: { arrived = true })
        w.now = 2_000_000_001
        w.switcher.poll()
        #expect(w.switcher.target(on: "A") == nil)
        #expect(w.switcher.destination(on: "A") == 15)
        #expect(w.switcher.switching)
        #expect(w.settlements == ["A"])
        w.now = 4_000_000_000 // within the time a movement may take to land
        w.switcher.poll()
        #expect(w.switcher.switching)
        #expect(w.posts.count == 1)
        w.observe(15)
        #expect(!arrived)
        #expect(!w.switcher.switching)
        #expect(w.switcher.destination(on: "A") == nil)
        #expect(w.settlements == ["A"])
        #expect(w.posts.count == 1)
    }

    @Test func movementThatNeverLeavesItsSpaceIsLostAndNoLongerBlocksSwitching() {
        let w = World()
        var arrived = false
        _ = w.switcher.request(15, on: "A", landed: { arrived = true })
        w.now = 2_500_000_000
        w.switcher.poll()
        _ = w.switcher.request(13, on: "A") // the user tries again, behind the movement macOS dropped
        #expect(w.posts == ["A:1->4"])
        w.now = 5_000_000_001
        w.switcher.poll()
        #expect(w.posts == ["A:1->4", "A:1->2"], "posted anew from where the display still is")
        w.observe(13)
        #expect(!arrived)
        #expect(!w.switcher.switching)
    }

    @Test func lostMovementWithNoRequestLeftReleasesTheDisplay() {
        let w = World()
        _ = w.switcher.request(15, on: "A")
        w.now = 2_500_000_000
        w.switcher.poll() // the request is given up first
        w.now = 5_000_000_001
        w.switcher.poll()
        #expect(!w.switcher.switching)
        #expect(w.switcher.destination(on: "A") == nil)
        #expect(w.settlements == ["A"])
        _ = w.switcher.request(17, on: "A")
        #expect(w.posts == ["A:1->4", "A:1->6"])
    }

    @Test func newRequestsAfterGiveUpCoalesceBehindUnresolvedNativeMovement() {
        let w = World()
        _ = w.switcher.request(15, on: "A")
        w.now = 2_000_000_001
        w.switcher.poll()
        _ = w.switcher.request(1, on: "A")
        _ = w.switcher.request(17, on: "A")
        w.switcher.poll()
        #expect(w.posts == ["A:1->4"])
        w.observe(15)
        #expect(w.posts == ["A:1->4", "A:4->6"])
        #expect(w.switcher.target(on: "A") == 17)
    }

    @Test func retargetBackToThePostedEndpointCompletesWithoutAnotherPost() {
        let w = World()
        var arrived = false
        _ = w.switcher.request(17, on: "A")
        _ = w.switcher.request(13, on: "A")
        _ = w.switcher.request(17, on: "A", landed: { arrived = true })
        w.switcher.poll()
        #expect(w.posts == ["A:1->6"])
        #expect(!arrived)
        w.observe(17)
        #expect(w.posts == ["A:1->6"])
        #expect(arrived)
    }

    @Test func reentrantRequestsAndOtherDisplaysDoNotPostInsideCursorWarp() {
        let w = World()
        w.duringPost = {
            _ = w.switcher.request(1, on: "A")
            _ = w.switcher.request(114, on: "B")
            w.switcher.poll()
            #expect(w.posts == ["A:1->4"])
        }
        _ = w.switcher.request(15, on: "A")
        w.switcher.poll()
        #expect(w.posts == ["A:1->4", "B:1->3"])
        w.observe(15)
        #expect(w.posts.last == "A:4->1")
        w.observe(114, on: "B")
        w.observe(1)
        #expect(Set(w.settlements) == ["A", "B"])
        #expect(!w.switcher.switching)
    }

    @Test func missingRetargetIsRejectedOnlyAfterPendingMovementLands() {
        let w = World()
        _ = w.switcher.request(15, on: "A")
        _ = w.switcher.request(999, on: "A")
        w.switcher.poll()
        #expect(w.switcher.target(on: "A") == 999)
        w.observe(15)
        #expect(!w.switcher.switching)
        #expect(w.posts.count == 1)
        #expect(w.settlements == ["A"])
    }

    @Test func reverseJourneyIsOnePostWithOnlyTheLatestArrival() {
        let w = World()
        w.current["A"] = 17
        var obsoleteArrival = false
        var latestArrivals = 0
        _ = w.switcher.request(1, on: "A", landed: { obsoleteArrival = true })
        _ = w.switcher.request(1, on: "A", landed: { latestArrivals += 1 })
        for id: SpaceID in [16, 15, 99, 13, 1] { w.observe(id) }
        #expect(w.posts == ["A:6->1"])
        #expect(w.targets == [1])
        #expect(!obsoleteArrival)
        #expect(latestArrivals == 1)
    }

    @Test func giveUpBudgetIsPerPostNotWholeJourney() {
        let w = World()
        var arrived = false
        _ = w.switcher.request(15, on: "A")
        w.now = 1_500_000_000
        _ = w.switcher.request(1, on: "A", landed: { arrived = true })
        w.now = 3_000_000_000
        w.observe(15)
        #expect(w.posts == ["A:1->4", "A:4->1"])
        w.now = 4_500_000_000
        w.observe(1)
        #expect(arrived)
        #expect(!w.switcher.switching)
        #expect(w.settlements == ["A"])
    }

    @Test func removedPendingDestinationInvalidatesRatherThanReplaysTheRequest() {
        let w = World()
        var arrived = false
        _ = w.switcher.request(15, on: "A")
        w.spaces["A"] = [1, 13, 99, 16, 17]
        _ = w.switcher.request(17, on: "A", landed: { arrived = true })
        w.switcher.poll()
        #expect(!w.switcher.switching)
        #expect(!arrived)
        #expect(w.posts == ["A:1->4"])
        #expect(w.settlements == ["A"])
    }

    @Test func disconnectReleasesOnlyThatDisplaysFlight() {
        let w = World()
        _ = w.switcher.request(15, on: "A")
        _ = w.switcher.request(114, on: "B")
        w.spaces.removeValue(forKey: "A")
        w.current.removeValue(forKey: "A")
        w.switcher.poll()
        #expect(w.switcher.target(on: "A") == nil)
        #expect(w.switcher.target(on: "B") == 114)
        #expect(w.switcher.switching)
        #expect(w.settlements == ["A"])
        w.observe(114, on: "B")
        #expect(!w.switcher.switching)
        #expect(w.posts == ["A:1->4", "B:1->3"])
    }

    @Test(arguments: [true, false]) func dockReplacementReleasesLostMovementWithoutObsoleteArrival(giveUpFirst: Bool) {
        let w = World()
        var arrived = false
        _ = w.switcher.request(15, on: "A", landed: { arrived = true })
        if giveUpFirst {
            w.now = 3_000_000_000
            w.switcher.poll()
        }
        w.dock = 43 // actual native queue owner changed, not just elapsed time
        w.observe(15) // even a coincident endpoint cannot activate the obsolete request
        #expect(!w.switcher.switching)
        #expect(!arrived)
        #expect(w.settlements == ["A"])
        #expect(w.posts == ["A:1->4"])
        _ = w.switcher.request(17, on: "A")
        #expect(w.posts == ["A:1->4", "A:4->6"])
    }

    @Test func missedEndpointDuringPhysicalGestureIsNotProofQueuedMovementWasCancelled() {
        let w = World()
        var arrived = false
        _ = w.switcher.request(15, on: "A", landed: { arrived = true })
        w.observe(99) // a physical gesture can move first, while our 1->15 is still pending
        w.now = 3_000_000_000
        w.switcher.poll()
        #expect(w.switcher.switching)
        #expect(!arrived)
        #expect(w.posts == ["A:1->4"])
        w.dock = nil // confirmed native owner exit is an explicit recovery boundary
        w.switcher.poll()
        #expect(!w.switcher.switching)
        #expect(w.settlements == ["A"])
    }

    @Test func batchIsAcknowledgedBeforeRetargetingWithoutIntermediateActivation() {
        let w = World()
        var obsoleteArrival = false
        var latestArrival = false
        _ = w.switcher.request(15, on: "A", landed: { obsoleteArrival = true })
        w.observe(13)
        _ = w.switcher.request(1, on: "A", landed: { latestArrival = true })
        #expect(w.posts == ["A:1->4"])
        #expect(w.settlements.isEmpty)
        w.observe(15)
        #expect(w.posts == ["A:1->4", "A:4->1"])
        #expect(!obsoleteArrival)
        #expect(!latestArrival)
        w.observe(1)
        #expect(latestArrival)
        #expect(w.settlements == ["A"])
        #expect(!w.switcher.switching)
    }

    @Test func giveUpRetainsTheWholePostedBatchEndpoint() {
        let w = World()
        var obsoleteArrival = false
        _ = w.switcher.request(15, on: "A", landed: { obsoleteArrival = true })
        w.now = 3_000_000_000
        w.switcher.poll()
        #expect(w.switcher.target(on: "A") == nil)
        #expect(w.switcher.destination(on: "A") == 15)
        _ = w.switcher.request(17, on: "A")
        w.observe(13)
        #expect(w.posts == ["A:1->4"])
        w.observe(15)
        #expect(w.posts == ["A:1->4", "A:4->6"])
        w.observe(17)
        #expect(!obsoleteArrival)
        #expect(w.settlements == ["A", "A"])
        #expect(!w.switcher.switching)
    }

    @Test func onlyASwitchToTheNextSpaceSlides() {
        let w = World()
        var landed = 0
        _ = w.switcher.request(13, on: "A", slide: 0.2, landed: { landed += 1 })
        #expect(w.slides == ["A:1->2 200 ms"])
        w.observe(13)
        #expect(landed == 1)
        _ = w.switcher.request(17, on: "A", slide: 0.2)
        #expect(w.slides.count == 1, "the Spaces in between would all be drawn passing by")
        #expect(w.posts == ["A:2->6"])
        w.observe(17)
        #expect(!w.switcher.switching)
    }

    @Test func aSlideThatStopsShortIsFinishedWithoutOne() {
        let w = World()
        var landed = 0
        _ = w.switcher.request(13, on: "A", slide: 0.2, landed: { landed += 1 })
        #expect(w.slides.count == 1)
        w.now = 500_000_000
        w.switcher.poll() // the slide and the time it has to land are not over
        #expect(w.posts.isEmpty)
        w.now = 1_200_000_000
        w.switcher.poll()
        #expect(w.posts == ["A:1->2"], "posted anew from where the slide stopped")
        #expect(w.slides.count == 1)
        w.observe(13)
        #expect(landed == 1)
        #expect(!w.switcher.switching)
    }

    @Test func failedPostReleasesOwnershipWithoutArrival() {
        let w = World()
        w.ok = false
        var arrived = false
        _ = w.switcher.request(15, on: "A", landed: { arrived = true })
        #expect(!w.switcher.switching)
        #expect(!arrived)
        #expect(w.settlements == ["A"])
    }
}
