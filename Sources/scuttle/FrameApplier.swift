import AppKit
import ScuttleLayout
import ScuttlePrivate

// Applies a layout through Accessibility. Scheduling (a queue per app, newest frame wins, one retry)
// lives in FrameScheduler; this file is only the AX side: element lookup, writes, readback, raises.
final class FrameApplier {
    /// A window by its owner too: window ids are reused, so an id alone can name another app's window.
    private struct Key: Hashable {
        let pid: pid_t
        let id: WindowID
    }

    /// How long one AX call to an app may block before giving up, so a hung app only stalls its own queue.
    static let timeout: Float = 1

    private var scheduler: FrameScheduler!
    private let lock = NSLock()
    private var elements: [Key: AXUIElement] = [:]
    /// Windows written but not read back, already logged, so a window that stays unreadable is logged once.
    private var unreadable: Set<WindowID> = []
    private let raiseQueue = DispatchQueue(label: "scuttle.frames.raise")
    /// A pass's raise waits for its slowest app, so a newer pass can raise first; the older one is then skipped.
    private let passes = LatestPasses()
    private let writes = FrameWrites()

    init(supportURL: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("scuttle")) {
        // Minimum sizes were once saved by app and given to every window of it in every session. A minimum is one
        // window's, and can be a passing state of it: VMware once held a window at 3774 points wide, and every
        // VMware window was laid out that wide from then on, since nothing asks a window for less than its minimum.
        for name in ["minimum-sizes.json", "learned-minimum-sizes.json"] {
            try? FileManager.default.removeItem(at: supportURL.appendingPathComponent(name))
        }
        scheduler = FrameScheduler(
            beforeBatch: { pid in Self.suppressEnhancedUI(pid) },
            // All zeros: the app has not told the window server its windows' limits yet.
            unsure: { id in
                scuttle_window_size_limits([NSNumber(value: id)])[NSNumber(value: id)]?.allSatisfy { $0.doubleValue == 0 } ?? false
            },
            read: { [unowned self] job in withElement(pid: job.pid, id: job.id, frame) ?? nil },
            write: { [unowned self] job in
                guard let permit = writes.permit else { return }
                withElement(pid: job.pid, id: job.id) { write(job.frame, to: $0, pid: job.pid, permit: permit) }
            },
            move: { [unowned self] job in
                guard let permit = writes.permit else { return }
                withElement(pid: job.pid, id: job.id) { move(job.frame.origin, to: $0, permit: permit) }
            },
            resize: { [unowned self] job in
                guard let permit = writes.permit else { return }
                withElement(pid: job.pid, id: job.id) { resize(job.frame.size, of: $0, permit: permit) }
            },
            stepsWriteChanges: AnimationTuning.shared.stepsWriteChanges
        )
    }

    /// Utilities and apps can re-enable Enhanced UI, making apps animate and fight frame writes.
    /// Leave it alone when built-in assistive technology depends on it. Checked at most once a second per app:
    /// it runs before every batch, an animation step is a batch every frame, and the check is a round trip to
    /// the app on the same queue as the step's write.
    private static func suppressEnhancedUI(_ pid: pid_t) {
        let now = CACurrentMediaTime()
        let due = enhancedUILock.withLock { () -> Bool in
            guard now - (enhancedUIChecked[pid] ?? -.infinity) >= 1 else { return false }
            enhancedUIChecked[pid] = now
            return true
        }
        guard due else { return }
        guard !NSWorkspace.shared.isVoiceOverEnabled, !NSWorkspace.shared.isSwitchControlEnabled else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &value) == .success,
              (value as? NSNumber)?.boolValue == true else { return }
        let error = AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
        print("\(stamp()) frames: pid \(pid) Enhanced UI re-enabled; disabling (error \(error.rawValue))")
    }

    private static let enhancedUILock = NSLock()
    nonisolated(unsafe) private static var enhancedUIChecked: [pid_t: CFTimeInterval] = [:]

    /// Sizes windows refused to shrink below, from readback.
    var minimumSizes: [WindowID: CGSize] { scheduler.minimumSizes }

    /// Forgets a window that is gone: its element and what the scheduler learned about it.
    func forget(_ id: WindowID) {
        lock.withLock {
            elements = elements.filter { $0.key.id != id }
            unreadable.remove(id)
        }
        scheduler.forget(id)
        passes.forget(id)
    }

    /// Forgets a process that quit: its elements and its queue, so a new process given the same pid starts afresh.
    func forget(pid: pid_t) {
        lock.withLock { elements = elements.filter { $0.key.pid != pid } }
        Self.locksSizeLock.withLock { Self.locksSizeByPid[pid] = nil }
        scheduler.forget(pid: pid)
    }

    /// Forgets every minimum size learned.
    func forgetMinimums() { scheduler.forgetMinimums() }

    /// A completion holds the permit of its pass, so canceled readbacks cannot revive an old layout.
    var permit: Int? { writes.permit }
    func allows(_ permit: Int) -> Bool { writes.allows(permit) }

    /// One lifecycle decision for the shared layout/restoration writer. Disabling invalidates automatic work
    /// and permits intentional restoration; enabled overview rejects all new layout work. Calls already
    /// admitted may finish, but no old frame, completion or raise permit revives across a transition.
    func updateLayoutState(enabled: Bool, overview: Bool) {
        let state: FrameWrites.State = !enabled ? .restoration : overview ? .overview : .layout
        if writes.transition(to: state) { scheduler.cancel() }
    }

    /// Writes one step of an animation: no readback, no retry, no raising.
    /// `known`: where the windows starting to move are now.
    func step(_ jobs: [FrameJob], known: [WindowID: CGRect] = [:]) {
        guard writes.permit != nil else { return }
        scheduler.step(jobs, known: known)
    }

    /// Write every frame in `layout`, then raise overlapping windows into the layout's order if they are not,
    /// unless that would move focus away from a window other than `front`, the one the layout puts on top.
    /// `completion` runs on a background queue with the readback of every app touched, once written: it does
    /// not wait for the raises, which queue behind earlier passes' and can block on a hung app for seconds.
    /// `progress` gets each app's readback as soon as that app is done, also on a background queue, so a caller
    /// that stops waiting for a hung app still has the others.
    func apply(_ layout: Layout, pids: [WindowID: pid_t], front: WindowID? = nil,
               progress: @escaping FrameScheduler.Completion = { _ in }, completion: @escaping ([FrameResult]) -> Void) {
        guard let permit = writes.permit else { completion([]); return }
        let jobs = layout.order.compactMap { id in
            pids[id].map { FrameJob(pid: $0, id: id, frame: layout.frames[id]!) }
        }
        let pass = passes.begin(layout.order)
        scheduler.submit(jobs, progress: progress) { [unowned self] results in
            logUnreadable(results)
            // A window that could not be read back is not raised: each lookup of it would block the raise queue
            // for a second.
            let unreadable = results.unreadable
            raiseIntoOrder(layout, pids: pids.filter { !unreadable.contains($0.key) }, front: front,
                           pass: pass, permit: permit)
            completion(results)
        }
    }

    /// Raise overlapping windows into the layout's order if they are not, as `apply` does after writing. Skipped
    /// when a newer pass includes any of the layout's windows, or overview/cancellation interrupted it.
    func raiseIntoOrder(_ layout: Layout, pids: [WindowID: pid_t], front: WindowID?) {
        guard let permit = writes.permit else { return }
        raiseIntoOrder(layout, pids: pids, front: front, pass: passes.begin(layout.order), permit: permit)
    }

    private func raiseIntoOrder(_ layout: Layout, pids: [WindowID: pid_t], front: WindowID?, pass: Int, permit: Int) {
        raiseQueue.async { [passes] in
            // Columns side by side overlap nowhere and have no stacking to restore: nothing to ask or raise.
            guard self.writes.allows(permit), passes.isLatest(pass, for: layout.order), layout.hasOverlaps else { return }
            var ids = layout.raises(current: Self.onMain { onScreenOrder() })
            guard !ids.isEmpty else { return }
            // Raising makes a window its app's key window, so the front window goes last when its app had another
            // raised: it overlaps nothing (a column in view of a scrolling strip) and would lose focus otherwise.
            if let front, ids.last != front, let pid = pids[front], ids.contains(where: { pids[$0] == pid }) {
                ids = ids.filter { $0 != front } + [front]
            }
            if Self.raisingKeepsFocus(ids, front: front, pids: pids) { self.raise(ids, pids: pids, permit: permit) }
        }
    }

    /// The scheduler gives up on a window it wrote but cannot read back, so say so, once per window until it answers.
    private func logUnreadable(_ results: [FrameResult]) {
        let fresh = lock.withLock {
            unreadable.subtract(results.filter { $0.got != nil }.map(\.job.id))
            return results.filter { $0.written && $0.got == nil && unreadable.insert($0.job.id).inserted }
        }
        for result in fresh {
            print("\(stamp()) frames: wrote window \(result.job.id) of pid \(result.job.pid) but could not read it back, not retrying")
        }
    }

    /// Raising a window of the frontmost app makes it that app's key window. So windows are raised only when
    /// that cannot move focus: the focused window is the layout's front one, or its app owns none of them.
    /// Otherwise the layout is older than the focus, say right after Cmd-` or while a pass that started before
    /// a newer one finishes, and raising would take focus back. The next pass raises once the workspace has caught up.
    private static func raisingKeepsFocus(_ ids: [WindowID], front: WindowID?, pids: [WindowID: pid_t]) -> Bool {
        let (focused, owner) = onMain { () -> (WindowID, pid_t) in
            let focused = scuttle_border_focused_window()
            return (focused, focused != 0 && focused != front ? scuttle_window_info(focused).pid : 0)
        }
        guard focused != 0, focused != front else { return true }
        return !ids.contains { pids[$0] == owner }
    }

    /// Runs a question to the window server on the main thread, from the raise queue. Asked from another thread
    /// while the main thread has drawing to commit (a border redrawn, as at the start and end of every animated
    /// pass), the window server call waits half a second for that commit while holding the lock the commit needs:
    /// the main thread stood still that long, borders and commands with it (scripts/anim, `sample`).
    private static func onMain<T>(_ body: () -> T) -> T {
        Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
    }

    /// A pass can outlive native minimization: AXRaise would undo it, even before WindowServer updates its tags.
    static func mayRaise(minimized: Bool?) -> Bool { minimized != true }

    /// Raise back to front, so the last raised ends up frontmost. AXRaise does not activate the app.
    private func raise(_ ids: [WindowID], pids: [WindowID: pid_t], permit: Int) {
        for id in ids {
            guard writes.allows(permit) else { return }
            guard let pid = pids[id] else { continue }
            withElement(pid: pid, id: id) { element in
                guard self.writes.allows(permit) else { return AXError.success }
                var minimized: CFTypeRef?
                let error = AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
                if error == .invalidUIElement { return error }
                let isMinimized = error == .success ? (minimized as? NSNumber)?.boolValue : nil
                guard Self.mayRaise(minimized: isMinimized) else { return .success }
                return AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }
        }
    }

    /// The window's Accessibility title, nil when it has no element or the app does not answer. Through the cached
    /// element, so a window laid out on another Space still answers, which a fresh lookup there would not.
    func title(pid: pid_t, id: WindowID) -> String? {
        withElement(pid: pid, id: id) { element -> (String?, AXError) in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
            return (value as? String, error)
        } ?? nil
    }

    /// Makes the window its app's main and key window and raises it, through the cached element: what focusing a
    /// window asks of its app. A fresh lookup lists every window of the app first, one more round trip to it on
    /// the main thread with every focus command. False when the window has no element.
    func raiseForFocus(pid: pid_t, id: WindowID) -> Bool {
        withElement(pid: pid, id: id) { element -> (Bool, AXError) in
            // Raise alone makes the window main; the app's key window can stay one on another Space. See `focusWindow`.
            let error = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            if error == .invalidUIElement { return (false, error) }
            AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            return (true, .success)
        } ?? false
    }

    /// Runs `body` on the window's element, cached by window. An app can replace a window's element while the
    /// window lives on, same id and all: Slack hides its window on close and hands out a new element when it is
    /// reopened. So when the app calls the cached element invalid, it is looked up again and `body` runs once more.
    /// Nil when the window has no element.
    @discardableResult
    private func withElement<T>(pid: pid_t, id: WindowID, _ body: (AXUIElement) -> (T, AXError)) -> T? {
        let key = Key(pid: pid, id: id)
        let cached = lock.withLock { elements[key] }
        guard let element = cached ?? lookUp(key) else { return nil }
        let (value, error) = body(element)
        guard error == .invalidUIElement, cached != nil else { return value }
        guard let fresh = lookUp(key) else {
            print("\(stamp()) frames: window \(id) of pid \(pid) no longer has an Accessibility element")
            return nil
        }
        return body(fresh).0
    }

    /// `withElement` for a call that only reports its error.
    private func withElement(pid: pid_t, id: WindowID, _ body: (AXUIElement) -> AXError) {
        withElement(pid: pid, id: id) { ((), body($0)) }
    }

    /// Looks the window up and caches what it finds, so a failed lookup also drops a stale element.
    private func lookUp(_ key: Key) -> AXUIElement? {
        let element = axWindow(pid: key.pid, wid: key.id, timeout: Self.timeout)
        lock.withLock { elements[key] = element }
        return element
    }

    // Size, position, size: the first size lets a window near the screen edge move, the second
    // fixes the size if the move clamped it. Stops at an invalid element, which takes no writes.
    private func write(_ frame: CGRect, to element: AXUIElement, pid: pid_t, permit: Int) -> AXError {
        var size = frame.size, origin = frame.origin
        let sizeValue = AXValueCreate(.cgSize, &size)!, originValue = AXValueCreate(.cgPoint, &origin)!
        // An app that locks its window's size while it is active is left for a moment, written, and come back to.
        let steppedAside = Self.stepAside(from: pid, element, toResizeTo: frame.size)
        defer { if steppedAside { Self.stepBack(to: pid) } }
        for (attribute, value) in [(kAXSizeAttribute, sizeValue), (kAXPositionAttribute, originValue), (kAXSizeAttribute, sizeValue)] {
            guard writes.allows(permit) else { return .success }
            let start = CACurrentMediaTime()
            let error = AXUIElementSetAttributeValue(element, attribute as CFString, value)
            Self.trace(attribute == kAXSizeAttribute ? "size" : "position", start)
            if error == .invalidUIElement { return error }
        }
        return .success
    }

    /// Apps whose windows take no size while the app is active. VMware Fusion makes its window fixed while its
    /// guest has the keyboard: Accessibility then calls the size not settable, and macOS has no other way to
    /// resize another app's window. The window takes a size again as soon as another app is active.
    private static let locksSizeWhileActive: Set<String> = ["com.vmware.fusion"]
    /// How long such an app is given to unlock its window once it is no longer active. It took VMware about 65 ms.
    private static let unlockTimeout: CFTimeInterval = 0.4

    /// Activates scuttle in place of such an app when its window needs another size and will not take one, and
    /// waits for the window to take sizes. True when the app is to be activated again after the write.
    private static func stepAside(from pid: pid_t, _ element: AXUIElement, toResizeTo size: CGSize) -> Bool {
        guard locksSize(pid), !sizeSettable(element) else { return false }
        var value: CFTypeRef?
        var current = CGSize.zero
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success, let value,
              AXValueGetValue(value as! AXValue, .cgSize, &current),
              abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1,
              onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }) else { return false }
        // Not AppKit's activation: macOS declines that for an app the user is not interacting with, as when the
        // write comes from a command sent to the socket or from scuttle starting, and the window stayed locked.
        _ = scuttle_make_self_front()
        let start = CACurrentMediaTime()
        while !sizeSettable(element), CACurrentMediaTime() - start < unlockTimeout { usleep(5_000) }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        print("\(stamp()) frames: \(name) locks its window's size while active; left it for "
            + "\(Int((CACurrentMediaTime() - start) * 1000)) ms to resize it" + (sizeSettable(element) ? "" : ", and it stayed locked"))
        return true
    }

    /// Whether the process is one of `locksSizeWhileActive`, asked once per process: this is on the way of every
    /// write, and a glide that resizes a window writes it on every frame.
    private static func locksSize(_ pid: pid_t) -> Bool {
        if let known = locksSizeLock.withLock({ locksSizeByPid[pid] }) { return known }
        let locks = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(locksSizeWhileActive.contains) ?? false
        locksSizeLock.withLock { locksSizeByPid[pid] = locks }
        return locks
    }

    private static let locksSizeLock = NSLock()
    nonisolated(unsafe) private static var locksSizeByPid: [pid_t: Bool] = [:]

    private static func stepBack(to pid: pid_t) {
        onMain { _ = NSRunningApplication(processIdentifier: pid)?.activate() }
    }

    private static func sizeSettable(_ element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success && settable.boolValue
    }

    private func move(_ origin: CGPoint, to element: AXUIElement, permit: Int) -> AXError {
        guard writes.allows(permit) else { return .success }
        var origin = origin
        let start = CACurrentMediaTime()
        defer { Self.trace("move", start) }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    }

    private func resize(_ size: CGSize, of element: AXUIElement, permit: Int) -> AXError {
        guard writes.allows(permit) else { return .success }
        var size = size
        let start = CACurrentMediaTime()
        defer { Self.trace("resize", start) }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    }

    /// With `SCUTTLE_AX_LOG` set to a path, each frame write's duration is appended there, for scripts/anim:
    /// `ax,<time>,<kind>,<ms>`.
    private static let axLog: FileHandle? = ProcessInfo.processInfo.environment["SCUTTLE_AX_LOG"].flatMap { path in
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }
    private static let axLogLock = NSLock()

    private static func trace(_ kind: String, _ start: CFTimeInterval) {
        guard let axLog else { return }
        let line = "ax,\(start),\(kind),\((CACurrentMediaTime() - start) * 1000)\n"
        axLogLock.withLock { axLog.write(line.data(using: .utf8)!) }
    }

    private func frame(_ element: AXUIElement) -> (CGRect?, AXError) {
        var origin = CGPoint.zero, size = CGSize.zero
        // One variable per copy: a second copy into the same one overwrites the first without releasing it.
        var position: CFTypeRef?, extent: CFTypeRef?
        var error = AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position)
        guard error == .success, AXValueGetValue(position as! AXValue, .cgPoint, &origin) else { return (nil, error) }
        error = AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &extent)
        guard error == .success, AXValueGetValue(extent as! AXValue, .cgSize, &size) else { return (nil, error) }
        return (CGRect(origin: origin, size: size), .success)
    }
}

/// On-screen windows, front to back.
func onScreenOrder() -> [WindowID] {
    let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
    return info.compactMap { $0[kCGWindowNumber as String] as? WindowID }
}
