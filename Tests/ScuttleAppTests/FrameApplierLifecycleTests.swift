import Foundation
import Testing
@testable import scuttle

struct FrameApplierLifecycleTests {
    /// Construct the production writer, but never look up an AX element, submit a PID, or touch user storage.
    @Test func disableOrQuitInOverviewAdmitsRestorationButNotStaleLayoutWork() throws {
        let applier = FrameApplier()
        let oldLayout = try #require(applier.permit)
        applier.enter(.overview)
        #expect(applier.permit == nil)
        applier.enter(.restoration)
        let restoration = try #require(applier.permit)
        #expect(applier.allows(restoration))
        #expect(!applier.allows(oldLayout), "queued layout/animation/raise work must not revive")
        applier.enter(.restoration)
        #expect(applier.allows(restoration), "native exit must not interrupt explicit restoration")
        applier.enter(.restoration)
        #expect(applier.allows(restoration), "disabled overview entry is not layout suspension")
        applier.enter(.overview)
        #expect(applier.permit == nil)
        #expect(!applier.allows(restoration))
        applier.enter(.layout)
        #expect(applier.allows(try #require(applier.permit)))
        #expect(!applier.allows(oldLayout))
        #expect(!applier.allows(restoration))
    }

    @Test func repeatedEnabledStatePropagationDoesNotCancelCurrentLayout() throws {
        let applier = FrameApplier()
        let current = try #require(applier.permit)
        applier.enter(.layout)
        #expect(applier.allows(current))
    }
}
