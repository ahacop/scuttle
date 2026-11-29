/// The workspaces whose layout is to be written, and how. A workspace is marked dirty when its layout changes;
/// `take` hands back the dirty ones that can be written now. Dirty workspaces coalesce while macOS presents an
/// overview or while a caller holds them, and those of hidden Spaces wait for their Space to be shown.
public struct PendingLayouts {
    /// How a workspace's windows get to their tiles.
    public enum Motion: Equatable, Sendable {
        /// They glide there, where animations are on.
        case glide
        /// They are placed at once: gliding from where they are would only show a mess.
        case snap
    }

    public private(set) var dirty: Set<SpaceID> = []
    /// Workspaces to place without gliding the next time they are written, dirty now or not.
    private var snapping: Set<SpaceID> = []
    private var paused = false
    private var holds = 0

    public init() {}

    /// The workspace's layout changed. A snap asked for stays asked for until the workspace is written.
    public mutating func mark(_ space: SpaceID, _ motion: Motion = .glide) {
        dirty.insert(space)
        if motion == .snap { snapping.insert(space) }
    }

    public mutating func markAll(_ spaces: some Sequence<SpaceID>, _ motion: Motion = .glide) {
        for space in spaces { mark(space, motion) }
    }

    /// Has the workspaces placed without gliding the next time they are written, without marking them dirty.
    public mutating func snapNext(_ spaces: some Sequence<SpaceID>) {
        snapping.formUnion(spaces)
    }

    public func isDirty(_ space: SpaceID) -> Bool { dirty.contains(space) }

    /// An overview opened: nothing is written until `resume`, and the interrupted workspaces are dirty.
    public mutating func pause(_ interrupted: Set<SpaceID>) {
        paused = true
        dirty.formUnion(interrupted)
    }

    /// The overview closed. Every dirty workspace, those first changed while it was open too, is snapped: their
    /// interrupted animations are not replayed. Returns them.
    @discardableResult
    public mutating func resume() -> Set<SpaceID> {
        paused = false
        snapping.formUnion(dirty)
        return dirty
    }

    /// Keeps `take` from handing anything back until the matching `release`, so several changes are written as
    /// one. Holds nest.
    public mutating func hold() { holds += 1 }

    public mutating func release() { holds = max(holds - 1, 0) }

    /// The dirty workspaces to write now, each with how: those on a visible Space. Workspaces that no longer
    /// exist are dropped, and those of hidden Spaces stay dirty. Nothing while paused or held.
    public mutating func take(visible: Set<SpaceID>, existing: Set<SpaceID>) -> [SpaceID: Motion] {
        guard !paused, holds == 0 else { return [:] }
        let ready = dirty.intersection(visible).intersection(existing)
        dirty.formIntersection(existing.subtracting(visible))
        var motions: [SpaceID: Motion] = [:]
        for space in ready { motions[space] = snapping.remove(space) == nil ? .glide : .snap }
        snapping.formIntersection(existing)
        return motions
    }
}
