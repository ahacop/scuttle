import CoreGraphics
import Foundation
import ScuttleLayout
import ScuttlePrivate

// The window server's answers about windows and Spaces, in scuttle's own types. The private calls deal in bare
// integers, with 0 for "none"; here that becomes nil, and nothing past this file sees a bare id.

/// The Space a window is on, nil for a window on none: minimized, or gone.
func windowSpace(_ id: WindowID) -> SpaceID? {
    SpaceID(nonZero: scuttle_window_space_id(id.rawValue))
}

/// The windows on a Space.
func spaceWindows(_ space: SpaceID, includingMinimized: Bool) -> [WindowID] {
    scuttle_space_window_ids(space.rawValue, includingMinimized).compactMap { WindowID(nonZero: $0.uint32Value) }
}

/// The Space a display shows now, read afresh.
func shownSpace(onDisplay uuid: DisplayID) -> SpaceID {
    SpaceID(scuttle_current_space_id(uuid.rawValue as CFString))
}

/// Asks for windows to be moved to a Space. The move is asynchronous: true says only that it was asked.
func moveWindows(_ ids: [WindowID], to space: SpaceID) -> Bool {
    var ids = ids.map(\.rawValue)
    return scuttle_move_windows_to_space(&ids, Int32(ids.count), space.rawValue)
}

/// The windows that are on the Space they were sent to, of `targets`. A move is asynchronous, so this is what to
/// wait on after `moveWindows`.
func windowsArrived(_ targets: [WindowID: SpaceID]) -> Set<WindowID> {
    Set(targets.filter { windowSpace($0.key) == $0.value }.keys)
}

/// What the window server knows of a window. `exists` is false for one that is gone.
func windowInfo(_ id: WindowID) -> ScuttleWindowInfo {
    scuttle_window_info(id.rawValue)
}

/// A window's frame alone, one round trip. Null for a window that is gone.
func windowFrame(_ id: WindowID) -> CGRect {
    scuttle_window_frame(id.rawValue)
}

/// How opaque each window is drawn now, 0 to 1, in one round trip. A window that is gone has none. No event says
/// that it changed.
func windowAlphas(_ ids: some Sequence<WindowID>) -> [WindowID: Double] {
    let alphas = scuttle_window_alphas(ids.map { NSNumber(value: $0.rawValue) })
    return Dictionary(uniqueKeysWithValues: alphas.compactMap { id, alpha in
        WindowID(nonZero: id.uint32Value).map { ($0, alpha.doubleValue) }
    })
}

/// Every window the window server lists.
func allWindowIDs() -> [WindowID] {
    scuttle_all_window_ids().compactMap { WindowID(nonZero: $0.uint32Value) }
}

/// The front app's frontmost document window on a current Space, nil if there is none. While scuttle has made
/// itself the front app to resize a window whose app locks its size, the window that had focus then still has it:
/// see SizeLock.swift. Main thread.
func frontDocumentWindow() -> WindowID? {
    if let held = SizeLock.heldFocus() { return held.window }
    return WindowID(nonZero: scuttle_border_focused_window())
}

/// The window server's list of windows, front to back, one dictionary of `kCGWindow…` keys each. With `window`,
/// what `options` says of that window alone.
func windowListing(_ options: CGWindowListOption, relativeTo window: WindowID? = nil) -> [[String: Any]] {
    CGWindowListCopyWindowInfo(options, window?.rawValue ?? kCGNullWindowID) as? [[String: Any]] ?? []
}

/// The window an entry of `windowListing` is about.
func listedID(_ entry: [String: Any]) -> WindowID? {
    (entry[kCGWindowNumber as String] as? UInt32).flatMap(WindowID.init(nonZero:))
}

/// The frame of an entry of `windowListing`.
func listedFrame(_ entry: [String: Any]) -> CGRect? {
    (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
}

/// The owner of an entry of `windowListing`.
func listedPID(_ entry: [String: Any]) -> pid_t? {
    entry[kCGWindowOwnerPID as String] as? pid_t
}

/// The level of an entry of `windowListing`: 0 for an app's ordinary windows.
func listedLayer(_ entry: [String: Any]) -> Int? {
    entry[kCGWindowLayer as String] as? Int
}

/// Whether an entry of `windowListing` can be seen at all: apps keep fully transparent windows around.
func listedIsOpaque(_ entry: [String: Any]) -> Bool {
    (entry[kCGWindowAlpha as String] as? Double ?? 0) > 0
}

/// Windows front to back: the on-screen ones, or with `.optionAll` every Space's.
func windowOrder(_ options: CGWindowListOption = .optionOnScreenOnly) -> [WindowID] {
    windowListing(options).compactMap(listedID)
}
