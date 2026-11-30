import Foundation
import ScuttleLayout

/// What the coordinator knows of one window, from the first time it shows until it is gone: one entry per
/// window, so forgetting a window is forgetting its entry.
struct TrackedWindow {
    /// Where the window stands. A window is in exactly one of these.
    enum Stage: Equatable {
        /// Seen, not classified yet: Accessibility only reaches windows on a Space that is on screen, and a
        /// window that is opening takes a moment to give the facts it is classified by.
        case unclassified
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

        var isClassified: Bool { self != .unclassified }

        /// The Space of the workspace the window has a column in.
        var space: SpaceID? {
            if case .tiled(let space) = self { space } else { nil }
        }

        /// Whether the window floats, nil until it is classified.
        var isFloating: Bool? {
            switch self {
            case .unclassified: nil
            case .floating: true
            case .adopting(let floating): floating
            case .untiled, .heldAsTab, .tiled: false
            }
        }
    }

    var stage = Stage.unclassified
    /// While unclassified and waiting for the window's Accessibility state to settle. See WindowRules.swift.
    var settlement: ClassificationSettlement?
    /// While unclassified: the display that had focus when the window first showed. See Adoption.swift.
    var adoptTarget: DisplayID?
    /// Held as a possible tab once and not confirmed as one. It is tiled like any window from then on.
    var wasHeldAsTab = false
    /// When scuttle last asked the window to leave native full screen. See NativeFullscreen.swift.
    var askedToLeaveFullscreen: Date?
    /// The column the window gave up when it last left its workspace for none, to go back to if it went to native
    /// full screen. See NativeFullscreen.swift.
    var formerColumn: FormerColumn?
    var frameRecovery = FrameRecovery()

    init(_ stage: Stage = .unclassified) {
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
