import AppKit
import ScuttleLayout
import ScuttlePrivate

// Apps whose windows take no size while the app is active, and everything scuttle does differently for them, so
// that their windows tile like any other.
//
// VMware Fusion makes its window fixed while its guest has the keyboard: Accessibility then calls the size not
// settable, and macOS has no other way to resize another app's window. The window takes a size again as soon as
// another app is active. So to resize one, scuttle activates itself for a moment, resizes the window and
// activates the app again. What follows from that is all here:
//
// - Such a window is resizable, whatever Accessibility says while its app is active: `applies` is asked when a
//   window is classified, or one opened or found while its app had the keyboard would float.
// - Every write of a new size steps aside first, an animation's too: `resizing`. A glide gives such a window its
//   size once, at the start, since stepping aside on every frame would trade the keyboard back and forth.
// - While scuttle is aside, the focused window is still the one it stepped aside from: `heldFocus`. Otherwise a
//   command arriving in those milliseconds would find no focused window, and the borders and the
//   `focus-changed` hook would see focus leave and come back.
// - The two activations it causes are scuttle's own, not the user's: `causedActivation`.
// - A size such a window refuses says nothing of how small it goes: the lock refuses every size. Its minimum is
//   the one its app declares.
enum SizeLock {
    static let apps: Set<String> = ["com.vmware.fusion"]

    /// How long such an app is given to unlock its window once it is no longer active. It took VMware about 65 ms.
    private static let unlockTimeout: CFTimeInterval = 0.4
    /// How long after stepping back the app may take to be active again, and its activation to be reported.
    private static let returnWindow: CFTimeInterval = 0.5

    /// Whether the app with this bundle ID locks its windows' sizes while it is active.
    static func applies(toBundleID bundleID: String?) -> Bool {
        bundleID.map(apps.contains) ?? false
    }

    /// Whether the process is one of `apps`, asked once per process: this is on the way of every write, and a
    /// glide that resizes a window writes it on every frame. Any thread.
    static func applies(to pid: pid_t) -> Bool {
        if let known = lock.withLock({ byPid[pid] }) { return known }
        let locks = applies(toBundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        lock.withLock { byPid[pid] = locks }
        return locks
    }

    /// Forgets a process that quit, so a new process given its pid is asked afresh.
    static func forget(pid: pid_t) {
        lock.withLock { byPid[pid] = nil }
    }

    /// Runs `write`, which gives the window `size`, with the window's app out of the way if it has the window
    /// locked: scuttle is activated in its place, the window is waited on to take sizes, and the app is activated
    /// again after. Nothing but `write` runs for an app that locks no sizes, or a window already that size or
    /// taking sizes. Not on the main thread: it waits.
    static func resizing<T>(_ element: AXUIElement, of pid: pid_t, to size: CGSize, _ write: () -> T) -> T {
        let steppedAside = stepAside(from: pid, element, toResizeTo: size)
        defer { if steppedAside { stepBack(to: pid) } }
        return write()
    }

    /// The window that had focus when scuttle stepped aside, while it is aside.
    struct HeldFocus {
        let window: WindowID?
    }

    /// The focus to go by in place of asking the window server, while scuttle has stepped aside and until the
    /// app it left is active again. Nil the rest of the time. Main thread.
    static func heldFocus() -> HeldFocus? {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return lock.withLock {
            guard let aside = away else { return nil }
            if let returned = aside.returnedAt, front == aside.pid || CACurrentMediaTime() - returned > returnWindow {
                away = nil
                return nil
            }
            return HeldFocus(window: aside.focused)
        }
    }

    /// Whether an activation of this process is one stepping aside caused: scuttle's own while it is aside, or the
    /// app's as scuttle steps back. Hover focus and the activation follower take these for no one's.
    static func causedActivation(of pid: pid_t) -> Bool {
        lock.withLock {
            if pid == getpid() { return away != nil }
            guard let last = lastReturn, last.pid == pid else { return false }
            return CACurrentMediaTime() - last.at <= returnWindow
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var byPid: [pid_t: Bool] = [:]
    /// The app scuttle stepped aside from and the window that had focus then; `returnedAt` once it has stepped back.
    nonisolated(unsafe) private static var away: (pid: pid_t, focused: WindowID?, returnedAt: CFTimeInterval?)?
    nonisolated(unsafe) private static var lastReturn: (pid: pid_t, at: CFTimeInterval)?

    /// Activates scuttle in place of such an app when its window needs another size and will not take one, and
    /// waits for the window to take sizes. True when the app is to be activated again after the write.
    private static func stepAside(from pid: pid_t, _ element: AXUIElement, toResizeTo size: CGSize) -> Bool {
        guard applies(to: pid), !sizeSettable(element) else { return false }
        var value: CFTypeRef?
        var current = CGSize.zero
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &value) == .success, let value,
              AXValueGetValue(value as! AXValue, .cgSize, &current),
              abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1 else { return false }
        // Only from an app that is active, and with the focus as it is now kept for `heldFocus`.
        let wasActive = onMain { () -> Bool in
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            let focused = WindowID(nonZero: scuttle_border_focused_window())
            lock.withLock { away = (pid, focused, nil) }
            return true
        }
        guard wasActive else { return false }
        // Not AppKit's activation: macOS declines that for an app the user is not interacting with, as when the
        // write comes from a command sent to the socket or from scuttle starting, and the window stayed locked.
        _ = scuttle_make_self_front()
        let start = CACurrentMediaTime()
        while !sizeSettable(element), CACurrentMediaTime() - start < unlockTimeout { usleep(5_000) }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "pid \(pid)"
        log("frames: \(name) locks its window's size while active; left it for "
            + "\(Int((CACurrentMediaTime() - start) * 1000)) ms to resize it" + (sizeSettable(element) ? "" : ", and it stayed locked"))
        return true
    }

    private static func stepBack(to pid: pid_t) {
        let now = CACurrentMediaTime()
        lock.withLock {
            if away?.pid == pid { away?.returnedAt = now }
            lastReturn = (pid, now)
        }
        onMain { _ = NSRunningApplication(processIdentifier: pid)?.activate() }
    }

    private static func sizeSettable(_ element: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success && settable.boolValue
    }

    /// Asks the main thread, from an app's frame queue. See `FrameApplier.onMain` for why not from here.
    private static func onMain<T>(_ body: () -> T) -> T {
        Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
    }
}
