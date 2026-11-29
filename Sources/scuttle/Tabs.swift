import Foundation
import ScuttleLayout

// Native tabs: a newly shown window at the exact frame of a tile of its app is held out of the workspaces until
// it turns out to be the next tab of that tile (the tile's window is ordered out) or a window of its own.
extension Coordinator {
    /// Holds a newly shown window out of the workspace if it may be the next tab of a tile of its app, and has not been
    /// held before. `settleTab` tiles it after 250 ms if the tile's window is still there.
    func holdAsTab(_ window: Window, in key: SpaceID) -> Bool {
        guard tracked[window.id]?.wasHeldAsTab != true, let tab = tab(replacedBy: window, in: key) else { return false }
        tracked[window.id]?.stage = .heldAsTab(of: tab)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.settleTab(window.id) }
        return true
    }

    /// A tile a newly shown window may be taking over as the next tab of a native tab group: a window of the same
    /// app at exactly the tile's frame. AppKit shows a new tab by giving it the group's frame and ordering it in,
    /// then orders the previous tab out. But some apps (Ghostty, for one) open every new window at the previous
    /// window's frame, so the newcomer is held out of the workspace until the tile's window is ordered out or
    /// `settleTab` gives up on it.
    private func tab(replacedBy window: Window, in key: SpaceID) -> WindowID? {
        workspaces[key]?.windows.first { id in
            guard id != window.id, let other = model.windows[id] else { return false }
            return other.pid == window.pid && other.frame.isClose(to: window.frame, within: 1)
        }
    }

    /// When a tile's window is ordered out or closed just after a window of its app came in at its frame, that was
    /// a tab switch: the held new tab takes over the tile. False if no newcomer is held for this tile.
    func takeOverTile(of id: WindowID, in key: SpaceID) -> Bool {
        guard let newcomer = tracked.first(where: { $0.value.stage == .heldAsTab(of: id) })?.key else { return false }
        edit(key) { $0.replace(id, with: newcomer) }
        tracked[newcomer]?.stage = .tiled(key)
        return true
    }

    /// The tile's window stayed: the held newcomer was a window of its own, so it is tiled like any other.
    private func settleTab(_ id: WindowID) {
        guard case .heldAsTab = tracked[id]?.stage else { return }
        tracked[id]?.stage = .untiled
        guard let window = model.windows[id] else { return }
        tracked[id]?.wasHeldAsTab = true
        track(window)
        flush()
    }
}
