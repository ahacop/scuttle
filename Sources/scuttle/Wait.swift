import Foundation
import QuartzCore

/// Polls every 10 ms until the condition holds or the time is up. True if it held.
func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while Date() < deadline {
        if condition() { return true }
        usleep(10_000)
    }
    return condition()
}

/// Runs a question to the window server on the main thread, from a frame or raise queue. Asked from another thread
/// while the main thread has drawing to commit (a border redrawn, as at the start and end of every animated
/// pass), the window server call waits half a second for that commit while holding the lock the commit needs:
/// the main thread stood still that long, borders and commands with it (scripts/anim, `sample`).
func onMain<T>(_ body: () -> T) -> T {
    Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
}

/// One piece of work due later on the main queue: what waits for things to go quiet before it acts. Scheduling it
/// again puts off and replaces the work still waiting, so of a burst of calls only the last one's runs. Main thread
/// only.
final class Delayed {
    private var work: DispatchWorkItem?

    /// Runs `body` after `seconds`, in place of any work still waiting.
    func schedule(after seconds: Double, _ body: @escaping () -> Void) {
        work?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.work = nil
            body()
        }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Drops the work still waiting, if any.
    func cancel() {
        work?.cancel()
        work = nil
    }

    /// Whether work is waiting to run.
    var isWaiting: Bool { work != nil }
}

/// `Delayed` for each of several things, such as windows: work for one replaces only that one's.
final class DelayedEach<Key: Hashable> {
    private var work: [Key: DispatchWorkItem] = [:]

    /// Runs `body` after `seconds`, in place of any work still waiting for `key`.
    func schedule(_ key: Key, after seconds: Double, _ body: @escaping () -> Void) {
        work[key]?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.work[key] = nil
            body()
        }
        work[key] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Drops the work still waiting for `key`, if any.
    func cancel(_ key: Key) {
        work.removeValue(forKey: key)?.cancel()
    }
}

/// A look owed a moment after each of a run of events, for what they changed to settle: once `seconds` after the
/// first, and, if more came meanwhile, once more `seconds` after the last. However many events a run has, it is
/// looked at twice at most, and no event is looked at sooner than `seconds` after it. Main thread only.
final class Settling {
    private let seconds: Double
    private var waiting = false
    private var latest: CFTimeInterval = 0

    init(after seconds: Double) {
        self.seconds = seconds
    }

    /// An event arrived. `look` runs once what it changed has had its moment.
    func note(_ look: @escaping () -> Void) {
        latest = CACurrentMediaTime()
        guard !waiting else { return }
        wait(seconds, look)
    }

    private func wait(_ delay: Double, _ look: @escaping () -> Void) {
        waiting = true
        let began = CACurrentMediaTime()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            waiting = false
            look()
            // An event since this wait began has not had its moment yet.
            if latest > began { wait(max(0, latest + seconds - CACurrentMediaTime()), look) }
        }
    }
}
