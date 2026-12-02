import AppKit
import ScuttleConfig
import ScuttleLayout
import Testing
@testable import scuttle

/// Established placements only: no model subscriptions, AX reads or live frame writes.
struct WindowTrackingTests {
    enum Departure: CaseIterable {
        case orderedOut, invisible, nonDocument, raisedLevel, minimized

        func apply(to window: inout Window) {
            switch self {
            case .orderedOut: window.isOrderedIn = false
            case .invisible: window.isVisible = false
            case .nonDocument: window.isDocument = false
            case .raisedLevel: window.level = 3
            case .minimized:
                window.isMinimized = true
                window.isVisible = false
            }
        }
    }

    private let sibling: WindowID = 900_081

    /// A full-screen Space: on the display, but not one of its desktops.
    private let fullscreenSpace: SpaceID = 30

    private func fixture(space: SpaceID = 10, blockNativeFullscreen: Bool? = nil) -> (Coordinator, Window) {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let display = Display(uuid: "test", id: 0, frame: bounds, visibleArea: bounds,
                              isMain: true, spaces: [.desktop(10), .desktop(20), .fullscreen(30)], currentSpaceID: 10)
        let displays = DisplayModel(readSnapshot: { [display] })
        displays.reconcile()
        var config = Config()
        if let blockNativeFullscreen { config.blockNativeFullscreen = blockNativeFullscreen }
        let owner = Coordinator(displays: displays, config: config, applier: FrameApplier())
        let window = Window(identity: .init(id: 900_079, pid: -1, firstSeen: .distantPast),
                            appName: "Editor", bundleID: "com.example.editor", spaceID: space,
                            isOrderedIn: true, isDocument: true, isVisible: true)
        var workspace = Workspace(bounds: bounds)
        workspace.insert(window.id)
        workspace.insert(sibling)
        owner.workspaces[space] = workspace
        owner.tracked[window.id] = TrackedWindow(.tiled(space))
        owner.tracked[sibling] = TrackedWindow(.tiled(space))
        return (owner, window)
    }

    @Test(arguments: Departure.allCases)
    func departingWindowReleasesItsTile(_ departure: Departure) throws {
        let (owner, original) = fixture()
        let before = try #require(owner.workspaces[10]?.layout().frames[sibling])
        var window = original
        departure.apply(to: &window)
        owner.track(window)
        #expect(owner.tiledSpace(of: window.id) == nil)
        #expect(owner.workspaces[10]?.windows == [sibling])
        #expect(owner.layouts.dirty.contains(10))
        let after = try #require(owner.workspaces[10]?.layout().frames[sibling])
        #expect(after.width > before.width)
    }

    @Test func normalWindowOnHiddenSpaceKeepsItsTile() {
        let (owner, window) = fixture(space: 20)
        owner.track(window)
        #expect(owner.tiledSpace(of: window.id) == 20)
        #expect(owner.workspaces[20]?.windows == [window.id, sibling])
        #expect(owner.layouts.dirty.isEmpty)
    }

    @Test func returningWindowAcquiresATileAgain() {
        let (owner, original) = fixture()
        var window = original
        window.isOrderedIn = false
        owner.track(window)
        #expect(owner.workspaces[10]?.windows == [sibling])
        window.isOrderedIn = true
        owner.track(window)
        #expect(owner.tiledSpace(of: window.id) == 10)
        #expect(Set(owner.workspaces[10]?.windows ?? []) == [window.id, sibling])
    }

    @Test func nativeTabTakesOverBeforeTheOldTileIsReleased() {
        let (owner, original) = fixture()
        let newcomer: WindowID = 900_080
        owner.tracked[newcomer] = TrackedWindow(.heldAsTab(of: original.id))
        var window = original
        window.isOrderedIn = false
        owner.track(window)
        #expect(owner.workspaces[10]?.windows == [newcomer, sibling])
        #expect(owner.tiledSpace(of: original.id) == nil)
        #expect(owner.tiledSpace(of: newcomer) == 10)
        #expect(!owner.tracked.values.contains { $0.stage == .heldAsTab(of: original.id) })
    }

    @Test(arguments: [nil, false])
    func windowInNativeFullScreenIsLeftThereWithoutATile(_ setting: Bool?) throws {
        let (owner, original) = fixture(blockNativeFullscreen: setting)
        let before = try #require(owner.workspaces[10]?.layout().frames[sibling])
        var window = original
        window.spaceID = fullscreenSpace
        owner.track(window)
        #expect(owner.tracked.values.allSatisfy { $0.askedToLeaveFullscreen == nil }, "it is not asked to leave full screen")
        #expect(owner.tiledSpace(of: window.id) == nil)
        #expect(owner.workspaces[10]?.windows == [sibling])
        #expect(owner.workspaces[fullscreenSpace] == nil, "nothing is tiled on a full-screen Space")
        let after = try #require(owner.workspaces[10]?.layout().frames[sibling])
        #expect(after.width > before.width)

        window.spaceID = 10
        owner.track(window)
        #expect(owner.tiledSpace(of: window.id) == 10)
        #expect(Set(owner.workspaces[10]?.windows ?? []) == [window.id, sibling])
        #expect(owner.workspaces[10]?.fullscreen == nil, "back as a column, not in scuttle's fullscreen")
    }

    /// Waking, macOS can swap the displays out and back with a moment between when there are none, every Space on
    /// no display. The windows keep their columns, in their places and at their widths.
    @Test func windowsKeepTheirColumnsWhileNoDisplayShowsTheirSpace() throws {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let display = Display(uuid: "test", id: 0, frame: bounds, visibleArea: bounds,
                              isMain: true, spaces: [.desktop(10)], currentSpaceID: 10)
        nonisolated(unsafe) var shown = [display]
        let displays = DisplayModel(readSnapshot: { shown })
        displays.reconcile()
        let owner = Coordinator(displays: displays, config: Config(), applier: FrameApplier())
        let window = Window(identity: .init(id: 900_079, pid: -1, firstSeen: .distantPast),
                            appName: "Editor", bundleID: "com.example.editor", spaceID: 10,
                            isOrderedIn: true, isDocument: true, isVisible: true)
        var workspace = Workspace(bounds: bounds)
        workspace.insert(sibling)
        workspace.insert(window.id)
        workspace.focus(window.id)
        _ = workspace.toggleMaximizedColumn()
        owner.workspaces[10] = workspace
        owner.tracked[window.id] = TrackedWindow(.tiled(10))
        owner.tracked[sibling] = TrackedWindow(.tiled(10))

        shown = []
        displays.reconcile()
        owner.track(window)
        #expect(owner.tiledSpace(of: window.id) == 10)

        shown = [display]
        displays.reconcile()
        owner.track(window)
        #expect(owner.workspaces[10]?.windows == [sibling, window.id])
        #expect(owner.workspaces[10]?.column(of: window.id)?.width == 1)
    }

    @Test func windowBackFromNativeFullScreenGoesBackToItsColumnAtItsWidth() throws {
        let (owner, original) = fixture()
        owner.edit(10) { $0.focus(original.id); _ = $0.switchPresetColumnWidth() }
        let width = try #require(owner.workspaces[10]?.column(of: original.id)?.width)
        var window = original
        window.spaceID = fullscreenSpace
        owner.track(window)
        #expect(owner.workspaces[10]?.windows == [sibling])

        window.spaceID = 10
        owner.track(window)
        #expect(owner.workspaces[10]?.windows == [window.id, sibling], "left of its neighbour, where it was")
        #expect(owner.workspaces[10]?.column(of: window.id)?.width == width)
        #expect(owner.workspaces[10]?.focused == window.id)
        #expect(owner.tracked[window.id]?.formerColumn == nil)
    }

    @Test func onlyASwitchToOrFromAFullScreenSpaceSlides() {
        let (owner, _) = fixture()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        #expect(owner.spaceSlide(from: 10, to: fullscreenSpace) == 0.2)
        #expect(owner.spaceSlide(from: fullscreenSpace, to: 20) == 0.2)
        #expect(owner.spaceSlide(from: 10, to: 20) == 0, "between workspaces it is a cut")
    }

    @Test func windowBlockedFromNativeFullScreenKeepsItsTileAndComesBackFullscreen() {
        let (owner, original) = fixture(blockNativeFullscreen: true)
        // Already asked to leave a moment ago, so tracking it does not go to Accessibility again.
        owner.tracked[original.id, default: TrackedWindow()].askedToLeaveFullscreen = Date()
        var window = original
        window.spaceID = fullscreenSpace
        owner.track(window)
        #expect(owner.tiledSpace(of: window.id) == 10)
        #expect(owner.workspaces[10]?.windows == [window.id, sibling])
        #expect(owner.layouts.dirty.isEmpty)

        window.spaceID = 10
        owner.track(window)
        #expect(owner.tracked.values.allSatisfy { $0.askedToLeaveFullscreen == nil })
        #expect(owner.workspaces[10]?.windows == [window.id, sibling])
        #expect(owner.workspaces[10]?.fullscreen == window.id)
    }

    @Test func aFloatingWindowNeverAcquiresATile() {
        let (owner, window) = fixture()
        owner.workspaces[10]?.remove(window.id)
        owner.tracked[window.id] = TrackedWindow(.floating)
        owner.track(window)
        #expect(owner.workspaces[10]?.windows == [sibling])
        #expect(owner.tracked[window.id]?.stage.isFloating == true)
        #expect(owner.tiledSpace(of: window.id) == nil)
    }
}
