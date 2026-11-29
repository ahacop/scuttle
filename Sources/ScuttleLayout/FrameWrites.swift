import Foundation

/// Invalidates work across cancellation, including work already waiting on an app or a raise queue.
/// Check the permit immediately before each system call. A call already in progress may finish.
public final class FrameWrites: @unchecked Sendable {
    public enum State { case layout, overview, restoration }

    /// Leave to write, good until the next transition. Only `permit` hands one out.
    public struct Permit: Equatable, Sendable {
        fileprivate let generation: Int
    }

    private let lock = NSLock()
    private var generation = 0
    private var state = State.layout

    public init() {}

    public var permit: Permit? { lock.withLock { state == .overview ? nil : Permit(generation: generation) } }

    public func allows(_ permit: Permit) -> Bool {
        lock.withLock { state != .overview && generation == permit.generation }
    }

    /// Disabled tiling gives restoration a fresh permit, even in overview. Overview changes while disabled
    /// leave that restoration alone; re-enabling invalidates it before automatic layout work can resume.
    @discardableResult
    public func transition(to state: State) -> Bool {
        lock.withLock {
            guard self.state != state else { return false }
            generation += 1
            self.state = state
            return true
        }
    }
}
