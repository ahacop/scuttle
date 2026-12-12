import AppKit
import ScuttleIDs
import ScuttlePrivate

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: UnsafeMutablePointer<CGWindowID>) -> AXError

/// An app's Accessibility element, each call to it bounded by `timeout` seconds. There is no default, as for
/// `axWindow`.
func axApp(_ pid: pid_t, timeout: Float) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, timeout)
    return app
}

/// Makes a window its app's main and key window and raises it: what focusing a window asks of its app. Raise alone
/// makes the window main; the app's key window can stay one on another Space, and the next command would then act
/// on that one. `.invalidUIElement` when the app no longer knows the element, and nothing was asked of it.
@discardableResult
func axTakeFocus(_ element: AXUIElement) -> AXError {
    let error = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
    if error == .invalidUIElement { return error }
    AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    return .success
}

func windowPID(_ wid: WindowID) -> pid_t? {
    windowListing(.optionIncludingWindow, relativeTo: wid).first?[kCGWindowOwnerPID as String] as? pid_t
}

// `timeout` (seconds) bounds how long AX calls on the app and the window may block. There is no default:
// unbounded, a hung app holds the main thread, and with it the key tap, for AX's 6 s default per call.
// Electron apps like Obsidian can answer AXWindows with an empty list while still naming the window
// as their main or focused one, so those are asked too.
func axWindow(pid: pid_t, wid: WindowID, timeout: Float) -> AXUIElement? {
    let app = axApp(pid, timeout: timeout)
    guard let window = findAXWindow(wid, of: app, copy: { element, attribute in
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }) else { return nil }
    AXUIElementSetMessagingTimeout(window, timeout)
    return window
}

/// The app's window with this ID, by the app's window list, else its main or focused window. `copy` reads an
/// attribute, under whatever time limit the caller keeps.
func findAXWindow(_ wid: WindowID, of app: AXUIElement,
                  copy: (AXUIElement, String) -> CFTypeRef?) -> AXUIElement? {
    let windows = copy(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    if let window = windows.first(where: { axWindowID($0) == wid }) { return window }
    for attribute in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        if let window = axElement(copy(app, attribute)), axWindowID(window) == wid { return window }
    }
    return nil
}

private func axElement(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}

private func axElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return axElement(value)
}

private func axWindowID(_ element: AXUIElement) -> WindowID? {
    var wid: CGWindowID = 0
    return _AXUIElementGetWindow(element, &wid) == .success ? WindowID(nonZero: wid) : nil
}

/// The app's main window, wherever it is: the one activating the app brings forward. Nil if it has none.
func mainWindowID(of pid: pid_t) -> WindowID? {
    axElement(axApp(pid, timeout: 0.25), kAXMainWindowAttribute).flatMap(axWindowID)
}

/// The frontmost app's focused window, nil if none or unknown. Asked on the main thread every half second, so
/// bounded as `mainWindowID` is: a hung app must not stall the key tap.
func frontWindowID() -> WindowID? {
    keyWindow().id
}

/// What Accessibility says of the frontmost app's focused window.
enum KeyWindow: Equatable {
    /// The read failed. Not the same as no key window, and not permission to activate another app.
    case unknown
    /// The app has no focused window.
    case none
    case window(WindowID)

    var id: WindowID? {
        if case .window(let id) = self { id } else { nil }
    }
}

/// Unlike the query convenience above, a focus repair must distinguish no key window from a failed AX read.
func keyWindow() -> KeyWindow {
    guard let app = NSWorkspace.shared.frontmostApplication else { return .unknown }
    let element = axApp(app.processIdentifier, timeout: 0.25)
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &value)
    if error == .noValue { return .none }
    guard error == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unknown }
    var id: UInt32 = 0
    guard _AXUIElementGetWindow(value as! AXUIElement, &id) == .success else { return .unknown }
    return WindowID(nonZero: id).map { .window($0) } ?? .none
}

/// Focuses a window on a Space that is on screen: AX raise, then activate its app. Never switches Spaces:
/// the activation is scuttle's own, so the activation follower is told not to chase the app's frontmost
/// window, which can still be one on another Space when the activation lands. This is the primitive for windows
/// no workspace models (e.g. `focusOnScreen` when the coordinator is not running); a window the coordinator models is
/// focused through `Coordinator.focus(_:)`, which also arms the grace against stale focus reads.
///
/// `raise` does the Accessibility part for a caller that already holds the window's element; it answers false when
/// it could not, and the window is then looked up afresh.
func focusWindow(pid: pid_t, id: WindowID, raise: ((pid_t, WindowID) -> Bool)? = nil) {
    // Focus is on a window again, even when it is the one that had it before a `focus-monitor`.
    AppState.shared.displays.focusOverride = nil
    if AppState.shared.displays.display(ofWindow: id) != nil {
        ActivationFollower.noteOwnSwitch()
    }
    if raise?(pid, id) == true {
        // Raised through the caller's element.
    } else if let element = axWindow(pid: pid, wid: id, timeout: FrameApplier.timeout) {
        axTakeFocus(element)
    }
    NSRunningApplication(processIdentifier: pid)?.activate()
}

/// Activates Finder when `display` has no window to focus, as macOS does on an empty Space with the desktop shown.
/// Without the desktop, or with separate Spaces per display, macOS can leave active an app whose window is on another
/// Space. Left alone when activating Finder would bring one of its windows forward: one on screen, or one anywhere
/// when macOS switches to a Space with the app's windows.
func focusDesktop(of display: Display) {
    guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
          let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != finder.processIdentifier,
          frontWindowID().flatMap(windowSpace) != display.currentSpaceID else { return }
    let app = front.localizedName ?? "the front app"
    let swoosh = dockSetting("workspaces-auto-swoosh") ?? true
    guard normalWindows(of: finder.processIdentifier, swoosh ? [.optionAll] : [.optionOnScreenOnly]).isEmpty else {
        log("focus: left the keyboard with \(app), activating Finder would show its window")
        return
    }
    log("focus: activated Finder in place of \(app), which has no window here")
    ActivationFollower.noteOwnSwitch()
    finder.activate()
}
