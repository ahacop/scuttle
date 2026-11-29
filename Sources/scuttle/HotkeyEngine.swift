import AppKit
import CoreGraphics
import ScuttleCommands
import ScuttleConfig
import Foundation

/// One key-down event tap with the config's bindings. A bound key is swallowed and its command list
/// handed to `onCommands`, except in apps excluded by that binding; anything else passes through
/// untouched.
final class HotkeyEngine {
    private let onCommands: ([ParsedCommand]) -> Void
    private var bindings: [KeyPress: KeyBinding] = [:]
    private var sides = ModifierSides()
    var enabled = true
    /// While set, every other key goes here instead of to the apps, on the main queue: the overview's keys. A key bound
    /// to `overview` still runs its commands, so the overview's own key closes it, and one with Cmd held goes to macOS,
    /// so Cmd-Tab and Cmd-Q work whatever the overview is doing.
    var capture: ((CGEvent) -> Void)?
    private let tap = EventTap(mask: CGEventMask(1 << CGEventType.keyDown.rawValue))

    /// `onCommands` is called on the main queue with the binding's commands, in order.
    init(onCommands: @escaping ([ParsedCommand]) -> Void) {
        self.onCommands = onCommands
    }

    /// Replaces all bindings.
    func load(_ bindings: Bindings, sides: ModifierSides) {
        self.sides = sides
        self.bindings = Dictionary(uniqueKeysWithValues: bindings.bindings.map { (KeyPress($0.key), $0.value) })
    }

    /// Makes the tap, unless it exists. False if it could not (Accessibility missing); the caller reports that,
    /// since it tries again.
    func start() -> Bool {
        tap.isRunning || tap.start { [unowned self] type, event in handle(type, event) }
    }

    /// The commands bound to this event, if scuttle should take it.
    private func commands(for event: CGEvent) -> [ParsedCommand]? {
        guard enabled, let press = KeyPress(event, sides: sides) else { return nil }
        guard let binding = bindings[press],
              binding.applies(to: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) else { return nil }
        return binding.commands
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            tap.reenable()
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown, let capture, enabled, !event.flags.contains(.maskCommand),
           commands(for: event)?.contains(where: { $0.command == .overview }) != true {
            guard let copy = event.copy() else { return nil }
            DispatchQueue.main.async { capture(copy) }
            return nil
        }
        guard type == .keyDown, let commands = commands(for: event) else { return Unmanaged.passUnretained(event) }
        // Run the commands after the callback returns, so slow commands never time the tap out.
        DispatchQueue.main.async { self.onCommands(commands) }
        return nil
    }
}
