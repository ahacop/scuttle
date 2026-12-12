import Foundation
import ScuttleLayout

/// What the coordinator knows of one window, from the first time it shows until it is gone: one entry per
/// window, so forgetting a window is forgetting its entry.
struct TrackedWindow {
    /// Where the window stands. A window is in exactly one of these.
    enum Stage: Equatable {
        /// Seen, not classified yet: Accessibility only reaches windows on a Space that is on screen, and a
        /// window that is opening takes a moment to give the facts it is classified by.
        case unclassified(Opening = Opening())
        /// Left where it is.
        case floating
        /// A tiling window with no column now: minimized, ordered out, on a native full-screen Space or on a
        /// workspace that is not tiled.
        case untiled
        /// A newly shown window at the exact frame of a tile of its app, held out of the workspaces for a
        /// moment in case it is the next tab of that tile's window. See Tabs.swift.
        case heldAsTab(of: WindowID)
        /// A new window on its way to the focused display, kept out of the workspaces until it arrives.
        /// `floating` is what it is once there. See Adoption.swift.
        case adopting(floating: Bool)
        /// In a column of the workspace of this Space.
        case tiled(SpaceID)

        var isClassified: Bool {
            if case .unclassified = self { false } else { true }
        }

        /// What is known of the window before it is classified, nil once it is.
        var opening: Opening? {
            get { if case .unclassified(let opening) = self { opening } else { nil } }
            set { if case .unclassified = self, let newValue { self = .unclassified(newValue) } }
        }

        /// The Space of the workspace the window has a column in.
        var space: SpaceID? {
            if case .tiled(let space) = self { space } else { nil }
        }

        /// Whether the window floats, nil for one scuttle has not begun to classify. One that is waiting for its
        /// Accessibility facts is still floating on screen, unless a command has already asked for tiling.
        var isFloating: Bool? {
            switch self {
            case .unclassified(let opening): opening.isSettling ? opening.chosen ?? true : nil
            case .floating: true
            case .adopting(let floating): floating
            case .untiled, .heldAsTab, .tiled: false
            }
        }

        /// The stage after a `layout` command, nil for a window scuttle has not begun to classify. This and
        /// `isFloating` are the only places that say what a window is to be.
        func choosing(floating: Bool) -> Stage? {
            switch self {
            case .unclassified(var opening):
                // Remembered until Accessibility settles, and it wins over the default or a rule then.
                guard opening.isSettling else { return nil }
                opening.chosen = floating
                return .unclassified(opening)
            // A window still on its way to the focused display stays on its way, to float or tile once there.
            case .adopting: return .adopting(floating: floating)
            // Held as a possible tab, it is released, so it cannot take over a tile once floated.
            case .floating, .untiled, .heldAsTab, .tiled: return floating ? .floating : .untiled
            }
        }
    }

    /// A window between first showing and being classified.
    struct Opening: Equatable {
        /// While waiting for the window's Accessibility facts to settle: when the wait ends, by the system's
        /// uptime. A real interval, however many window events arrive during the opening animation. It also names
        /// the wait: a retry belongs to the wait whose deadline it was started with. See WindowRules.swift.
        var deadline: TimeInterval?
        /// What a `layout` command asked for meanwhile.
        var chosen: Bool?
        /// The display that had focus when the window first showed. See Adoption.swift.
        var adoptTarget: DisplayID?

        var isSettling: Bool { deadline != nil }
    }

    var stage = Stage.unclassified()
    /// Held as a possible tab once and not confirmed as one. It is tiled like any window from then on.
    var wasHeldAsTab = false
    /// When scuttle last asked the window to leave native full screen. See NativeFullscreen.swift.
    var askedToLeaveFullscreen: Date?
    /// The column the window gave up when it last left its workspace for none, to go back to if it went to native
    /// full screen. See NativeFullscreen.swift.
    var formerColumn: FormerColumn?
    var frameRecovery = FrameRecovery()

    init(_ stage: Stage = .unclassified()) {
        self.stage = stage
    }
}

/// Where a window's column was before it left its workspace, and whether it has been on a native full-screen Space
/// since.
struct FormerColumn {
    var space: SpaceID
    var place: ColumnPlace
    var wentFullscreen: Bool
}
