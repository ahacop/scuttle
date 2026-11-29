import CoreGraphics
import Foundation

/// One event tap on the login session, served by the main run loop: the hotkeys, hover focus and the swipe
/// each have one. Making a tap needs Accessibility.
///
/// macOS disables a tap whose handler is slow, or on some user input, and says so with an event of its own.
/// Those reach the handler like any other, which calls `reenable()`: what else a disabled tap means differs by
/// who owns it.
final class EventTap {
    typealias Handler = (CGEventType, CGEvent) -> Unmanaged<CGEvent>?

    private let name: String?
    private let mask: CGEventMask
    private let listenOnly: Bool
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    fileprivate var handler: Handler?

    /// `name` starts the line logged when the tap cannot be made; nil leaves reporting to the caller.
    /// A `listenOnly` tap sees events after everyone else and cannot swallow them.
    init(name: String? = nil, mask: CGEventMask, listenOnly: Bool = false) {
        self.name = name
        self.mask = mask
        self.listenOnly = listenOnly
    }

    deinit { stop() }

    var isRunning: Bool { tap != nil }

    /// Makes the tap and starts handing its events to `handler`, on the main thread. What the handler returns
    /// is what the tap passes on: the event to let it through, nil to swallow it. False if the tap could not be
    /// made. A tap already running only takes the new handler.
    func start(_ handler: @escaping Handler) -> Bool {
        self.handler = handler
        guard tap == nil else { return true }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: listenOnly ? .tailAppendEventTap : .headInsertEventTap,
                                          options: listenOnly ? .listenOnly : .defaultTap, eventsOfInterest: mask,
                                          callback: eventTapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            if let name { fputs("\(name): could not create event tap (Accessibility?)\n", stderr) }
            self.handler = nil
            return false
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        reenable()
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        CFMachPortInvalidate(tap)
        (self.tap, source) = (nil, nil)
        handler = nil
    }

    /// Turns the tap back on after macOS disabled it.
    func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }
}

private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon, let handler = Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue().handler else {
        return Unmanaged.passUnretained(event)
    }
    return handler(type, event)
}
