import Foundation

/// The `SCUTTLE_*` switches that put one part of scuttle back to how it was before a change, so that scripts/anim can
/// record the two against each other (its README lists them). Each is read once, at launch. How animation steps are
/// timed and written is `AnimationTuning`'s, and where the traces go is `Trace`'s.
enum Comparison {
    private static let environment = ProcessInfo.processInfo.environment

    /// Whether moving windows' borders are tracked frame by frame. `SCUTTLE_NO_BORDER_TRACKING` turns it off.
    static let tracksBorders = environment["SCUTTLE_NO_BORDER_TRACKING"] == nil
    /// `SCUTTLE_TRACK_DELAY`: how far into a display frame tracked borders are placed, as a share of the frame, 0 for
    /// its start. See `BorderTracker.delay` for why it is half a frame.
    static let borderTrackDelay = min(max(environment["SCUTTLE_TRACK_DELAY"].flatMap(Double.init) ?? 0.5, 0), 0.85)
    /// `SCUTTLE_BORDER_STRETCH=0` redraws a border for every new size of its window, as before.
    static let stretchesBorders = environment["SCUTTLE_BORDER_STRETCH"] != "0"
    /// `SCUTTLE_BORDER_RECOLOR=0` reshapes and places a border for a new colour as for a new size, as before.
    static let recolorsBorders = environment["SCUTTLE_BORDER_RECOLOR"] != "0"
    /// `SCUTTLE_FOCUS_SHARE=0` has the workspaces and the borders each ask the window server for the focused window,
    /// as before. See `FocusRead`.
    static let sharesFocusReads = environment["SCUTTLE_FOCUS_SHARE"] != "0"
    /// `SCUTTLE_SLIDE_CAPTURE=filter` takes a slide's images of the display through a content filter, as before.
    static let capturesSlidesThroughFilter = environment["SCUTTLE_SLIDE_CAPTURE"] == "filter"
}
