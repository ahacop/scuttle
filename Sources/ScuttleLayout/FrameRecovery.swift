import CoreGraphics

/// Bounds event-driven corrections without fighting an app that insists on its own frame.
public struct FrameRecovery {
    private var tile: CGRect?
    private var attempts = 0

    public init() {}

    /// Resting includes the caller's grid and minimum-size tolerance. The caller leaves out scuttle's own writes and
    /// user drags, which must neither spend nor replenish the correction budget.
    public mutating func shouldReapply(tile: CGRect, resting: Bool) -> Bool {
        if self.tile != tile || resting {
            self.tile = tile
            attempts = 0
        }
        guard !resting, attempts < 3 else { return false }
        attempts += 1
        return true
    }
}
