import AppKit
import ScuttleCommands
import ScuttleConfig

// Window classification for the coordinator: the AX window kind, its fullscreen button and the config's `[[rules]]`.

/// A real settling interval, independent of how many window events arrive during the opening animation.
final class ClassificationSettlement {
    let deadline: TimeInterval
    /// An explicit layout command while AX is settling takes precedence over the eventual default or rule.
    var floating: Bool?
    init(now: TimeInterval) { deadline = now + 1 }
    func isWaiting(at now: TimeInterval) -> Bool { now < deadline }
}

extension Coordinator {
    /// Classify only once AX is usable or its settling interval expires. Rules run only on the final snapshot.
    func classify(_ window: Window) -> (floating: Bool, runsRules: Bool)? {
        guard let element = axWindow(pid: window.pid, wid: window.id, timeout: FrameApplier.timeout) else {
            return awaitClassification(window.id, unsettled: true) ? nil : (true, false)
        }
        let subrole = axString(element, kAXSubroleAttribute)
        let kind = windowKind(subrole: subrole) ?? .panel
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable)
        // A window whose app locks its size while active can be resized all the same. See SizeLock.swift.
        let resizable = settable.boolValue || SizeLock.applies(toBundleID: window.bundleID)
        let title = axString(element, kAXTitleAttribute) ?? ""
        let identifier = axString(element, "AXIdentifier").flatMap { $0.isEmpty ? nil : $0 }
        var minimized: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
        let unsettled = Self.isUnsettled(subrole: subrole, kind: kind, resizable: resizable,
                                         minimized: (minimized as? NSNumber)?.boolValue ?? false)
        if awaitClassification(window.id, unsettled: unsettled) { return nil }
        return classify(window, kind: kind, resizable: resizable, title: title, identifier: identifier,
                        lacksFullscreen: lacksFullscreen(element, bundleID: window.bundleID))
    }

    /// Whether a window's Accessibility facts are not yet the ones to classify it by. Standard windows can
    /// briefly refuse resizing while opening; known dialogs and panels need no wait. A window coming out of the
    /// Dock is still called minimized for a quarter of a second after the window server shows it, and until
    /// then Accessibility gives its subrole as a dialog's: a window minimized when scuttle started was floated
    /// for good when it was read in that time.
    static func isUnsettled(subrole: String?, kind: WindowKind, resizable: Bool, minimized: Bool) -> Bool {
        subrole == nil || minimized || (kind == .normal && !resizable)
    }

    /// One deadline and one retry chain per window, shared by missing AX and incomplete AX facts.
    func awaitClassification(_ id: WindowID, unsettled: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard unsettled else {
            tracked[id]?.settlement = nil
            return false
        }
        let settlement: ClassificationSettlement
        if let pending = tracked[id]?.settlement {
            settlement = pending
        } else {
            settlement = ClassificationSettlement(now: now)
            tracked[id, default: TrackedWindow()].settlement = settlement
            retryClassification(id, settlement: settlement)
        }
        guard settlement.isWaiting(at: now) else {
            tracked[id]?.settlement = nil
            return false
        }
        return true
    }

    private func retryClassification(_ id: WindowID, settlement: ClassificationSettlement) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self, weak settlement] in
            guard let self, let settlement, tracked[id]?.settlement === settlement,
                  let window = model.windows[id] else { return }
            track(window)
            flush()
            if tracked[id]?.settlement === settlement, settlement.isWaiting(at: ProcessInfo.processInfo.systemUptime) {
                retryClassification(id, settlement: settlement)
            }
        }
    }

    /// Applies the AX facts read above. Keep command scheduling separate from execution: a window must be
    /// placed before its workspace commands run. The fullscreen heuristic stays lazy and cannot override rules.
    func classify(_ window: Window, kind: WindowKind, resizable: Bool, title: String, identifier: String?,
                  lacksFullscreen: @autoclosure () -> Bool,
                  enqueue: ((Command, WindowID) -> Void)? = nil) -> (floating: Bool, runsRules: Bool) {
        windowFacts.record(window, facts: WindowFacts(title: title, kind: kind, identifier: identifier))
        // `layout floating` and `layout tiling` decide here, the last one wins. Other rule commands, such as
        // move-window-to-workspace, run for this window once it is placed.
        let enqueue = enqueue ?? enqueueWindowRule
        var floats: Bool?
        var runsRules = false
        for command in config.commands(for: window, kind: kind, title: title, identifier: identifier) {
            switch command {
            case .layout([.floating]): floats = true
            case .layout([.tiling]): floats = false
            default:
                runsRules = true
                enqueue(command, window.id)
            }
        }
        let floating = kind != .normal || !resizable
            || (floats ?? (config.floatWindowsWithoutFullscreen && lacksFullscreen()))
        return (floating, runsRules)
    }
}

func enqueueRule(_ command: Command, _ window: WindowID) {
    DispatchQueue.main.async {
        let reply = Dispatcher.run(command, window: window)
        if !reply.ok { fputs("rule: \(reply.text)\n", stderr) }
    }
}

/// AeroSpace's heuristic: a standard window whose fullscreen button is missing or disabled was not made to be
/// big, such as Finder's copy progress, About This Mac or Calculator. Apps that can hide their title bar, and
/// Chrome, whose torn-off tab enables its button a moment late, are left to tile.
private func lacksFullscreen(_ element: AXUIElement, bundleID: String?) -> Bool {
    if let bundleID, titleBarOptional.contains(bundleID) { return false }
    let fullscreen = buttonEnabled(element, kAXFullScreenButtonAttribute)
    // Ghostty with its title bar hidden has no close button either.
    if bundleID == "com.mitchellh.ghostty" { return !fullscreen && buttonEnabled(element, kAXCloseButtonAttribute) }
    return !fullscreen
}

private let titleBarOptional: Set<String> = [
    "com.google.Chrome", "com.apple.ActivityMonitor", "org.gimp.gimp-2.10", "com.valvesoftware.steam.helper",
    "org.alacritty", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.googlecode.iterm2",
    "org.qutebrowser.qutebrowser", "org.gnu.Emacs", "com.microsoft.VSCode", "com.vscodium",
]

private func buttonEnabled(_ element: AXUIElement, _ attribute: String) -> Bool {
    var button: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &button) == .success,
          let button, CFGetTypeID(button) == AXUIElementGetTypeID() else { return false }
    // The timeout is per element, and the button's would otherwise be the 6 s default, on the main thread.
    let buttonElement = button as! AXUIElement
    AXUIElementSetMessagingTimeout(buttonElement, FrameApplier.timeout)
    var enabled: CFTypeRef?
    AXUIElementCopyAttributeValue(buttonElement, kAXEnabledAttribute as CFString, &enabled)
    return enabled as? Bool == true
}

extension Config {
    /// The commands of every rule that matches, in order.
    func commands(for window: Window, kind: WindowKind, title: String, identifier: String?) -> [Command] {
        rules.filter { $0.match.matches(appId: window.bundleID, appName: window.appName, title: title, kind: kind, windowIdentifier: identifier) }
            .flatMap { $0.run.map(\.command) }
    }
}
