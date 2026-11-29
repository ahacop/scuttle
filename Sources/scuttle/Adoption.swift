import AppKit
import ScuttleLayout
import ScuttlePrivate

// A new window opens on the display that had focus when it first showed, whatever display the app picked: a
// saved frame, or the app's key window on another display. AeroSpace does the same.

extension Coordinator {
    /// Records the display that had focus as a new window's, the first time it shows: the focused display, or the
    /// one focused before the window if it already took focus. Windows open before scuttle started, or that opened
    /// while it was disabled, stay where they are.
    func noteFirstShowing(_ window: Window) {
        guard window.identity.firstSeen > max(model.seededAt, enabledSince) else { return }
        guard let target = lastFocused == window.id ? displayBeforeFocus : displays.focusedDisplay(window: lastFocused)?.uuid else { return }
        tracked[window.id, default: TrackedWindow()].adoptTarget = target
    }

    /// Starts moving a just-classified new window to `target`, the display that had focus when it first showed,
    /// holding it out of the workspaces meanwhile. False if it stays where the app put it.
    func adopt(_ window: Window, onto target: DisplayID) -> Bool {
        guard let floating = tracked[window.id]?.stage.isFloating,
              let display = displays.displays.first(where: { $0.uuid == target }),
              let space = window.spaceID,
              let current = displays.display(containingSpace: space), current.uuid != display.uuid,
              current.userSpaces.contains(space), display.userSpaces.contains(display.currentSpaceID)
        else { return false }
        tracked[window.id]?.stage = .adopting(floating: floating)
        // Out of the event handler: the move waits for the window to arrive, and its events re-enter `track`.
        DispatchQueue.main.async { [weak self] in
            guard let self, case .adopting = tracked[window.id]?.stage else { return }
            let refusal: Refusal?
            do throws(Refusal) {
                try Dispatcher.adopt(window.id, onto: display)
                refusal = nil
            } catch {
                refusal = error
            }
            // Read again: a `layout` command may have come in while the move waited for the window to arrive.
            if case .adopting(let floating) = tracked[window.id]?.stage {
                tracked[window.id]?.stage = floating ? .floating : .untiled
            }
            if let refusal {
                print("\(stamp()) adopt: window \(window.id) stays put, \(refusal.text)")
            } else {
                print("\(stamp()) adopt: moved new window \(window.id) of \(window.appName ?? "?") from display \(current.id) to the focused display \(display.id)")
            }
            fflush(stdout)
            // Re-reads its Space and tracks it there, or where it was if the move failed.
            windowMoved(window.id)
            if refusal == nil { focus(window.id) }
        }
        return true
    }
}
