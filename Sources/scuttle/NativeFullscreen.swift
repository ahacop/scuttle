import AppKit
import ScuttleLayout
import ScuttlePrivate

// A window that enters macOS's native full screen (the green button, Control-Command-F, View > Enter Full Screen)
// lands on a full-screen Space of its own. By default that Space is left alone: `track` gives up the window's
// column, as for any window that leaves its workspace, and gives it a new one when it comes back. Switching
// between that Space and a workspace next to it slides, as macOS shows it; see `spaceSlide`.
//
// With `block-native-fullscreen = true`, windows are kept out of native full screen instead, so every window lives
// on a scuttle workspace: scuttle asks the window to leave through Accessibility, keeps its column meanwhile, and
// once it is back on its workspace shows it with scuttle's own `fullscreen`.
//
// Not blocked, a window back from native full screen goes back into the column it left, at its width, between the
// neighbours it had, rather than into a new column beside the focused one: `noteColumnLeft` remembers the column
// and `returnToFormerColumn` puts it back.

extension Coordinator {
    /// Whether the Space is one of macOS's full-screen Spaces rather than a desktop.
    func isNativeFullscreenSpace(_ space: SpaceID?) -> Bool {
        displays.isFullscreenSpace(space)
    }

    /// How long a switch between two Spaces slides for, in seconds: `[animations] duration-ms` when either is a
    /// full-screen Space, and 0, a cut, between workspaces. A workspace switch is a cut because its windows are
    /// where they were left and nothing on screen says which way it lies. A full-screen Space has no such place
    /// among the workspaces, and a whole screen replaced in one frame, by a different app, reads as a glitch.
    /// `SpaceSwitcher` only slides between Spaces next to each other, and cuts across any others.
    func spaceSlide(from: SpaceID, to: SpaceID) -> Double {
        guard animates, isNativeFullscreenSpace(from) || isNativeFullscreenSpace(to) else { return 0 }
        return Double(config.animations.durationMs) / 1000
    }

    /// Called by `track` for a managed window. True while the window is on a full-screen Space and scuttle is
    /// bringing it back, so its tile is kept rather than given up.
    func holdOutOfNativeFullscreen(_ window: Window) -> Bool {
        guard config.blockNativeFullscreen, isNativeFullscreenSpace(window.spaceID) else { return false }
        askToLeaveNativeFullscreen(window.id, pid: window.pid)
        return true
    }

    /// Asks every window on a full-screen Space shown now to leave it: one that was in full screen before scuttle
    /// started, or that scuttle never took on, has no event of its own to catch it by. Run when the Spaces change.
    func sweepNativeFullscreen() {
        guard enabled, config.blockNativeFullscreen else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        for display in displays.displays where isNativeFullscreenSpace(display.currentSpaceID) {
            for id in spaceWindows(display.currentSpaceID, includingMinimized: false) where !isBorderWindow(id) {
                if let window = model.windows[id], window.level != 0 { continue }
                guard let pid = model.windows[id]?.pid ?? windowPID(id), pid != own else { continue }
                askToLeaveNativeFullscreen(id, pid: pid)
            }
        }
    }

    /// Turns the window's full screen off through Accessibility, at most every couple of seconds: leaving full
    /// screen takes macOS most of a second.
    private func askToLeaveNativeFullscreen(_ wid: WindowID, pid: pid_t) {
        if let asked = tracked[wid]?.askedToLeaveFullscreen, Date().timeIntervalSince(asked) < 2 { return }
        tracked[wid, default: TrackedWindow()].askedToLeaveFullscreen = Date()
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        DispatchQueue.global(qos: .userInitiated).async {
            let element = axWindow(pid: pid, wid: wid, timeout: 0.5)
            let left = element.map {
                AXUIElementSetAttributeValue($0, "AXFullScreen" as CFString, kCFBooleanFalse) == .success
            } ?? false
            log("fullscreen: \(app) window \(wid) " + (left ? "asked to leave native full screen"
                : element == nil ? "not reachable through Accessibility, left in full screen" : "refused to leave native full screen"))
            fflush(stdout)
        }
    }

    /// Called by `track` once a window scuttle brought out of full screen is back on a workspace: shows it
    /// with scuttle's `fullscreen` there, as it asked for. A floating window, or one on an untiled workspace, is
    /// only let go.
    func finishLeavingNativeFullscreen(_ id: WindowID, in key: SpaceID?) {
        guard tracked[id]?.askedToLeaveFullscreen != nil else { return }
        tracked[id]?.askedToLeaveFullscreen = nil
        if let key, workspaces[key]?.contains(id) == true {
            edit(key) {
                $0.focus(id)
                if $0.fullscreen != id { $0.toggleFullscreen() }
            }
        }
    }

    /// Called by `track` as a window gives up its column with no workspace to go to: remembers where the column
    /// was, so a window that went to native full screen comes back to it.
    func noteColumnLeft(_ window: Window, in key: SpaceID) {
        tracked[window.id]?.formerColumn = workspaces[key]?.place(of: window.id).map {
            FormerColumn(space: key, place: $0, wentFullscreen: isNativeFullscreenSpace(window.spaceID))
        }
    }

    /// Called by `track` as a window gets a column again: puts a window back from native full screen into the
    /// place its column had, if it is back on that workspace. False when it gets a new column as any window does.
    /// The column is forgotten either way.
    func returnToFormerColumn(_ id: WindowID, in key: SpaceID) -> Bool {
        guard let former = tracked[id]?.formerColumn else { return false }
        tracked[id]?.formerColumn = nil
        guard former.wentFullscreen, former.space == key else { return false }
        edit(key) { $0.insert(id, at: former.place) }
        return true
    }
}
