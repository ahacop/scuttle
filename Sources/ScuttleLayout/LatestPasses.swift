import Foundation

/// Numbers passes as they are queued and remembers the newest to include each window, so work a pass finishes
/// late, such as raising windows into its stacking order, can be skipped once a newer pass covers the same
/// windows. Passes finish out of order: one waits for its slowest app. Thread-safe.
public final class LatestPasses: @unchecked Sendable {
    /// One pass, by the order it began in. Only `begin` hands one out.
    public struct Pass: Equatable, Sendable {
        fileprivate let number: Int
    }

    private let lock = NSLock()
    private var count = 0
    private var newest: [WindowID: Int] = [:]

    public init() {}

    /// Starts a pass over `ids` and returns it.
    public func begin(_ ids: [WindowID]) -> Pass {
        lock.withLock {
            count += 1
            for id in ids { newest[id] = count }
            return Pass(number: count)
        }
    }

    /// Whether no pass begun after `pass` includes any of `ids`.
    public func isLatest(_ pass: Pass, for ids: [WindowID]) -> Bool {
        lock.withLock { ids.allSatisfy { (newest[$0] ?? 0) <= pass.number } }
    }

    /// Forgets a window that is gone, so its id, once reused, starts afresh.
    public func forget(_ id: WindowID) {
        lock.withLock { newest[id] = nil }
    }
}
