import Testing
@testable import scuttle

struct DesktopCapacityTests {
    @Test func `Fewer Spaces than workspaces is not an error, since the app creates them`() {
        let message = desktopCapacityStatus(label: "display 1", spaces: 2, workspaces: [1, 2, 3])
        #expect(message == "display 1 has 2 Spaces for workspaces 1, 2, 3")
    }

    @Test func `A display without workspaces says so`() {
        let message = desktopCapacityStatus(label: "display 2", spaces: 1, workspaces: [])
        #expect(message == "display 2 has 1 Space and no workspaces")
    }
}
