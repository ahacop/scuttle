import Foundation
import Testing
import ScuttleConfig
@testable import scuttle

struct ClassificationSettlementTests {
    private func coordinator() -> Coordinator {
        Coordinator(displays: DisplayModel(), config: Config(),
                    applier: FrameApplier())
    }

    @Test func eventBurstCannotConsumeTheSettlingInterval() {
        let owner = coordinator()
        for index in 0..<1000 {
            #expect(owner.awaitClassification(67, unsettled: true, now: 100 + Double(index) / 1000))
        }
        #expect(owner.tracked[67]?.settlement?.deadline == 101)
        #expect(!owner.awaitClassification(67, unsettled: true, now: 101))
        #expect(owner.tracked.values.allSatisfy { $0.settlement == nil })
    }

    @Test func readyWindowDoesNotWaitAndCancelsAnyRetry() {
        let owner = coordinator()
        #expect(!owner.awaitClassification(67, unsettled: false, now: 100))
        #expect(owner.tracked.values.allSatisfy { $0.settlement == nil })
        #expect(owner.awaitClassification(67, unsettled: true, now: 100))
        #expect(!owner.awaitClassification(67, unsettled: false, now: 100.2))
        #expect(owner.tracked.values.allSatisfy { $0.settlement == nil })
    }

    @Test func missingAXAndResizeSettlingShareOneDeadline() {
        let owner = coordinator()
        // AX is missing at first; when it appears, resizing is still unavailable.
        #expect(owner.awaitClassification(67, unsettled: true, now: 100))
        let original = owner.tracked[67]?.settlement
        #expect(owner.awaitClassification(67, unsettled: true, now: 100.8))
        #expect(owner.tracked[67]?.settlement === original)
        #expect(!owner.awaitClassification(67, unsettled: true, now: 101.01))
    }

    @Test func forgettingWindowInvalidatesItsRetryAndReusedIDStartsFresh() {
        let owner = coordinator()
        #expect(owner.awaitClassification(67, unsettled: true, now: 100))
        let original = owner.tracked[67]?.settlement
        owner.forget(67)
        #expect(owner.tracked.values.allSatisfy { $0.settlement == nil })
        #expect(owner.awaitClassification(67, unsettled: true, now: 100.1))
        #expect(owner.tracked[67]?.settlement !== original)
        #expect(owner.tracked[67]?.settlement?.deadline == 101.1)
    }

    @Test func windowsHaveIndependentDeadlines() {
        let owner = coordinator()
        #expect(owner.awaitClassification(67, unsettled: true, now: 100))
        #expect(owner.awaitClassification(68, unsettled: true, now: 100.8))
        #expect(!owner.awaitClassification(67, unsettled: true, now: 101))
        #expect(owner.awaitClassification(68, unsettled: true, now: 101))
    }

    @Test func explicitLayoutChoiceIsRememberedWhileSettling() {
        let owner = coordinator()
        #expect(owner.layout(of: 67) == nil)
        #expect(!owner.setLayout(67, .floating))
        #expect(owner.awaitClassification(67, unsettled: true, now: 100))
        #expect(owner.layout(of: 67) == .floating)
        #expect(owner.setLayout(67, .tiling))
        #expect(owner.layout(of: 67) == .tiling)
        #expect(owner.setLayout(67, .floating))
        let settlement = owner.tracked[67]?.settlement
        #expect(!owner.awaitClassification(67, unsettled: false, now: 100.2))
        // track retains this snapshot while classification clears the pending entry.
        #expect(settlement?.floating == true)
        #expect(owner.tracked.values.allSatisfy { $0.settlement == nil })
    }

    @Test func aWindowStillComingOutOfTheDockIsNotClassifiedYet() {
        // As Accessibility reports VMware's window for a quarter of a second after it is restored.
        #expect(Coordinator.isUnsettled(subrole: "AXDialog", kind: .dialog, resizable: true, minimized: true))
        #expect(!Coordinator.isUnsettled(subrole: "AXDialog", kind: .dialog, resizable: true, minimized: false))
        #expect(!Coordinator.isUnsettled(subrole: "AXStandardWindow", kind: .normal, resizable: true, minimized: false))
        #expect(Coordinator.isUnsettled(subrole: "AXStandardWindow", kind: .normal, resizable: false, minimized: false))
        #expect(Coordinator.isUnsettled(subrole: nil, kind: .panel, resizable: true, minimized: false))
    }
}
