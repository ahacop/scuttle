/// Dirty workspaces coalesce while macOS presents an overview. Hidden workspaces wait for their Space.
public struct PendingLayouts {
    public var dirty: Set<SpaceID> = []
    private var paused = false

    public init() {}

    public mutating func pause(_ interrupted: Set<SpaceID>) {
        paused = true
        dirty.formUnion(interrupted)
    }

    /// Workspaces to snap on exit, including workspaces first changed while the overview was open.
    @discardableResult
    public mutating func resume() -> Set<SpaceID> {
        paused = false
        return dirty
    }

    public mutating func take(visible: Set<SpaceID>, existing: Set<SpaceID>) -> Set<SpaceID> {
        guard !paused else { return [] }
        let ready = dirty.intersection(visible).intersection(existing)
        dirty.formIntersection(existing.subtracting(visible))
        return ready
    }
}
