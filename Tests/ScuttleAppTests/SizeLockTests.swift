import Foundation
import Testing
@testable import scuttle

/// What can be said of the size lock without an app that has one: who it applies to, and that nothing is held or
/// taken for scuttle's own while scuttle has not stepped aside.
struct SizeLockTests {
    @Test func `It applies to VMware Fusion and to nothing unnamed`() {
        #expect(SizeLock.applies(toBundleID: "com.vmware.fusion"))
        #expect(!SizeLock.applies(toBundleID: "com.apple.Safari"))
        #expect(!SizeLock.applies(toBundleID: nil))
        #expect(!SizeLock.applies(to: getpid()), "this process is not one of them")
    }

    @Test func `With scuttle not aside, focus is read as usual and every activation is someone's`() {
        #expect(SizeLock.heldFocus() == nil)
        #expect(!SizeLock.causedActivation(of: getpid()))
        #expect(!SizeLock.causedActivation(of: 1))
    }

    /// A window is resizable when its app locks its size, whatever Accessibility says while the app is active,
    /// so it is neither waited on as unsettled nor floated.
    @Test func `A window that reports no settable size is tiled when its app only locks it`() {
        let locked = false || SizeLock.applies(toBundleID: "com.vmware.fusion")
        #expect(!Coordinator.isUnsettled(subrole: "AXStandardWindow", kind: .normal, resizable: locked, minimized: false))
        let fixed = false || SizeLock.applies(toBundleID: "com.apple.calculator")
        #expect(Coordinator.isUnsettled(subrole: "AXStandardWindow", kind: .normal, resizable: fixed, minimized: false))
    }
}
