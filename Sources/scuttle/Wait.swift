import Foundation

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
