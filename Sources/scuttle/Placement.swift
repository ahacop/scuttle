import ScuttleIDs

/// Where a classified window's column goes next. `facts` is everything the answer depends on, read once from the
/// window, the workspaces and the config; `step` is the one thing to do about it. Deciding touches nothing, so
/// every case is a unit test; `Coordinator.place` carries the step out.
enum Placement {
    struct Facts: Equatable {
        var stage: TrackedWindow.Stage
        /// The window as the window server has it.
        var isNormal = true
        var isMinimized = false
        var isOrderedIn = true
        /// Whether the window is on one of macOS's full-screen Spaces.
        var onFullscreenSpace = false
        /// `block-native-fullscreen`.
        var blocksNativeFullscreen = false
        /// Whether scuttle asked the window to leave native full screen and has not seen it back yet.
        var leavingFullscreen = false
        /// The Space whose workspace takes the window while it is normal: a desktop on a display, tiled by the
        /// config. Nil on a full-screen Space, a Space on no display, or an untiled workspace.
        var home: SpaceID?
        /// Whether a newly shown window is held as the next tab of this one's tile.
        var tileIsClaimedByTab = false
        /// Whether the window, not held before, sits at the exact frame of a tile of its app in `home`.
        var mayBeTab = false
        /// Whether neither the Space of its column nor the Space it is on is on any display, as for a moment when
        /// macOS swaps the displays out and back on waking.
        var offEveryDisplay = false
    }

    enum Step: Equatable {
        /// The window stays as it is.
        case nothing
        /// Blocked from native full screen: it keeps its tile and is asked back.
        case askOutOfFullscreen
        /// Back from the full screen scuttle asked it out of. `rejoining`: the full-screen Space took its column,
        /// and it gets one in `home` again before it is shown with scuttle's own fullscreen.
        case backFromFullscreen(home: SpaceID?, rejoining: Bool)
        /// Its window went away just as a new one of its app came in at its frame: that was a tab switch, and the
        /// newcomer takes the tile over.
        case giveTileToTab(in: SpaceID)
        /// It leaves the workspace of `from` and joins that of `to`, either of which can be none. `asTab`: it is held
        /// out of `to` for a moment instead, in case it is the next tab of a tile there.
        case move(from: SpaceID?, to: SpaceID?, asTab: Bool)
    }

    /// Whether the window's former column is to remember that the window has been to a full-screen Space: for a
    /// tiling window found on one that is let stay there.
    static func notesFullscreen(_ facts: Facts) -> Bool {
        if case .adopting = facts.stage { return false }
        return facts.onFullscreenSpace && !facts.blocksNativeFullscreen && facts.stage.isFloating == false
    }

    static func step(_ facts: Facts) -> Step {
        let stage = facts.stage
        // Unclassified, there is nothing to place yet; on its way to the focused display, it is left until it arrives.
        guard stage.isClassified else { return .nothing }
        if case .adopting = stage { return .nothing }
        // Blocked from native full screen, the window keeps its tile until scuttle has brought it back. Not
        // blocked, it gives its tile up below: a full-screen Space has no workspace.
        if facts.blocksNativeFullscreen, facts.onFullscreenSpace { return .askOutOfFullscreen }
        // Back from it: into its workspace if the full-screen Space took it out, then scuttle's fullscreen.
        // Still on its way (not yet ordered in), it is looked at again on its next event.
        if facts.leavingFullscreen, !facts.onFullscreenSpace, facts.isNormal {
            let rejoining = facts.home != nil && stage.space != facts.home && stage.isFloating == false
            return .backFromFullscreen(home: facts.home, rejoining: rejoining)
        }
        guard stage.isFloating == false else { return .nothing }
        let old = stage.space
        if let old, facts.isMinimized || !facts.isOrderedIn, facts.tileIsClaimedByTab { return .giveTileToTab(in: old) }
        if case .heldAsTab = stage { return .nothing }
        let new = facts.isNormal ? facts.home : nil
        // Waking, macOS can swap the displays out and back with a moment between when there are none. A window whose
        // Space is on no display for now keeps its column, place and width, or it would come back as a new column.
        if new == nil, old != nil, facts.isNormal, facts.offEveryDisplay { return .nothing }
        guard old != new else { return .nothing }
        // A window coming from another Space's workspace is moving, not switching tabs: tabs share a Space.
        return .move(from: old, to: new, asTab: new != nil && old == nil && facts.mayBeTab)
    }
}
