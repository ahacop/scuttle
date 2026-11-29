import AppKit
import ScuttleIDs

/// One time limit for all the Accessibility reads one step makes on the main thread. AX timeouts are per message,
/// so a step of ten reads, each allowed a second, could hold the main thread, and with it the key tap, for ten
/// seconds while an app hangs. Each read here gets only what is left of the step's time.
final class AXReads {
    let deadline: TimeInterval
    /// A read was skipped for want of time or ran out of it. What was read may be missing facts the app would
    /// give, and is no basis for a decision that sticks.
    private(set) var incomplete = false
    private let now: () -> TimeInterval

    init(within seconds: TimeInterval, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        deadline = now() + seconds
    }

    /// Bounds the element's next message by what is left. False, and the read is to be skipped, once nothing is:
    /// a timeout of 0 would be AX's 6 s default.
    func arm(_ element: AXUIElement) -> Bool {
        let left = deadline - now()
        guard left > 0 else {
            incomplete = true
            return false
        }
        AXUIElementSetMessagingTimeout(element, Float(left))
        return true
    }

    func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        guard arm(element) else { return nil }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return note(error) == .success ? value : nil
    }

    func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        guard arm(element) else { return false }
        var settable: DarwinBoolean = false
        return note(AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)) == .success
            && settable.boolValue
    }

    /// The window's element, its reads bounded by this step's time.
    func window(pid: pid_t, wid: WindowID) -> AXUIElement? {
        findAXWindow(wid, of: AXUIElementCreateApplication(pid), copy: value)
    }

    /// AX reports a message that timed out as one it cannot complete.
    private func note(_ error: AXError) -> AXError {
        if error == .cannotComplete { incomplete = true }
        return error
    }
}
