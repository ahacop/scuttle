import ApplicationServices
import Testing
@testable import scuttle

struct AXReadsTests {
    /// A clock the test moves by hand.
    private final class Clock {
        var now: TimeInterval = 100
    }

    // Our own process: setting a messaging timeout on it needs no Accessibility grant.
    private let element = AXUIElementCreateApplication(getpid())

    @Test func eachReadGetsOnlyWhatIsLeftOfTheTime() {
        let clock = Clock()
        let reads = AXReads(within: 0.5, now: { clock.now })
        #expect(reads.deadline == 100.5)
        #expect(reads.arm(element))
        clock.now = 100.4
        #expect(reads.arm(element))
        #expect(!reads.incomplete)
    }

    @Test func noReadIsMadeOnceTheTimeIsUp() {
        let clock = Clock()
        let reads = AXReads(within: 0.5, now: { clock.now })
        clock.now = 100.5
        // Arming with 0 would give AX's 6 s default, so the read is skipped and the facts marked incomplete.
        #expect(!reads.arm(element))
        #expect(reads.incomplete)
        #expect(reads.string(element, "AXTitle") == nil)
        #expect(!reads.isSettable(element, "AXSize"))
    }
}
