import AppKit
import QuartzCore
import ScreenCaptureKit
import ScuttleConfig
import ScuttleIDs

// `overview`: every workspace on the focused display, zoomed out, one row each, top to bottom, as niri's overview.
// A panel over the whole display draws each workspace's desktop and its windows from scuttle's own model: tiled windows
// where their workspace's layout puts them, columns scrolled out of view included, floating ones where they are. The
// images are ScreenCaptureKit's, of each window wherever its Space is, kept between openings and taken again while the
// overview is open; without Screen Recording a window is its app's icon. While it is open the key tap hands it every
// key (HotkeyEngine.capture): arrows or h j k l move, Return or space picks, Esc closes. Picking switches to the
// window's workspace, sliding if `workspace-switch = 'slide'`, and focuses the window. Main thread only.
final class Overview {
    static let shared = Overview()

    private init() {
        // A Space that changes under it, by a swipe or another app, leaves the rows out of date: it closes.
        AppState.shared.displays.observe { [weak self] model in
            guard let self, let shown = display, model.display(shown.uuid)?.currentSpaceID != shown.currentSpaceID
            else { return }
            close()
        }
    }

    /// One workspace's layers: the row as a whole, faded with its distance from the middle; the ghosts of its
    /// columns out of view, faint beside it; its viewport, clipped; and the counts of columns out of view each side.
    private struct RowLayers {
        let group: CALayer
        let ghosts: CALayer
        let strip: CALayer
        let desktop: CALayer
        let left: CATextLayer
        let right: CATextLayer
        var windows: [WindowID: (main: CALayer, ghost: CALayer)] = [:]
    }

    private var panel: NSPanel?
    private var layout: OverviewLayout?
    private var display: Display?
    private var selected: OverviewLayout.Target?
    private var rowLayers: [RowLayers] = []
    /// How far each row's strip is scrolled sideways, to show its selected column.
    private var shifts: [CGFloat] = []
    private var selection: CALayer?
    /// The rows, scrolled to keep the selected one in the middle of the display.
    private var content: CALayer?
    private var scrolled: CGFloat = 0
    /// Each window's last image, kept for the next opening.
    private var thumbnails: [WindowID: CGImage] = [:]
    private var desktop: CGImage?
    private var refresh: Timer?

    static let background = NSColor(red: 0.05, green: 0.055, blue: 0.067, alpha: 1)
    static let ghostOpacity: Float = 0.22

    var isOpen: Bool { panel != nil }

    func toggle() -> String {
        if isOpen {
            close()
            return "overview closed"
        }
        return open()
    }

    // MARK: Opening and closing

    private func open() -> String {
        let state = AppState.shared
        guard let coordinator = state.coordinator, let display = state.displays.focusedDisplay() else {
            return "no display to show"
        }
        let rows = state.numbers.workspaces(on: display).compactMap { n -> OverviewLayout.Row? in
            guard let space = state.numbers.space(of: n) else { return nil }
            return OverviewLayout.Row(number: n, space: space, windows: windows(on: space, of: display, coordinator))
        }
        guard !rows.isEmpty else { return "no workspaces on this display" }
        let layout = OverviewLayout(rows: rows, size: display.frame.size)
        self.layout = layout
        self.display = display
        shifts = Array(repeating: 0, count: rows.count)
        let focused = coordinator.focusedWindow
        let current = layout.rows.firstIndex { $0.space == display.currentSpaceID } ?? 0
        selected = layout.tiles().contains { $0.id == focused && $0.row == current } ? focused.map { .window($0) }
            : .workspace(row: current)

        let panel = Self.panel(covering: display.frame, onPick: { [weak self] point in self?.click(at: point) })
        let base = panel.contentView!.layer!
        base.backgroundColor = Self.background.cgColor
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: layout.size)
        base.addSublayer(root)
        content = root
        let scale = panel.backingScaleFactor
        rowLayers = layout.rows.indices.map { row(at: $0, of: layout, in: root, scale: scale) }
        let ring = CALayer()
        ring.borderColor = NSColor.controlAccentColor.cgColor
        ring.borderWidth = 3
        ring.cornerRadius = 9
        root.addSublayer(ring)
        selection = ring
        Self.addFades(to: base, size: layout.size)
        Self.addHints(to: base, size: layout.size, scale: scale)
        update(animated: false)

        let fades = AppState.shared.coordinator?.animates == true
        panel.alphaValue = fades ? 0 : 1
        panel.orderFrontRegardless()
        if fades {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.fadeIn
                panel.animator().alphaValue = 1
            }
        }
        self.panel = panel
        state.hotkeys.capture = { [weak self] event in self?.key(event) }
        capture()
        refresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.capture() }
        return "overview of \(rows.count) workspaces"
    }

    private func row(at i: Int, of layout: OverviewLayout, in root: CALayer, scale: CGFloat) -> RowLayers {
        let viewport = layout.viewports[i]
        let group = CALayer()
        group.frame = CGRect(origin: .zero, size: CGSize(width: layout.size.width, height: viewport.maxY + 1))
        root.addSublayer(group)
        // Ghosts first, under the viewport: only what lies outside it shows.
        let ghosts = CALayer()
        ghosts.frame = group.bounds
        ghosts.opacity = Self.ghostOpacity
        group.addSublayer(ghosts)
        let strip = CALayer()
        strip.frame = viewport
        strip.cornerRadius = 10
        strip.masksToBounds = true
        strip.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        strip.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
        strip.borderWidth = 1
        group.addSublayer(strip)
        let desktop = CALayer()
        desktop.frame = strip.bounds
        desktop.contents = self.desktop
        strip.addSublayer(desktop)
        var layers = RowLayers(group: group, ghosts: ghosts, strip: strip, desktop: desktop,
                               left: Self.chip(scale: scale), right: Self.chip(scale: scale))
        for window in layout.rows[i].windows {
            let main = tileLayer(for: window.id), ghost = tileLayer(for: window.id)
            strip.addSublayer(main)
            ghosts.addSublayer(ghost)
            layers.windows[window.id] = (main, ghost)
        }
        let label = CATextLayer()
        label.string = "\(layout.rows[i].number)"
        label.fontSize = 15
        label.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        label.foregroundColor = NSColor(white: 0.9, alpha: 1).cgColor
        label.contentsScale = scale
        label.alignmentMode = .right
        label.frame = CGRect(x: viewport.minX - 44, y: viewport.minY + 4, width: 32, height: 20)
        group.addSublayer(label)
        group.addSublayer(layers.left)
        group.addSublayer(layers.right)
        return layers
    }

    private func tileLayer(for id: WindowID) -> CALayer {
        let layer = CALayer()
        layer.cornerRadius = 6
        layer.masksToBounds = true
        layer.backgroundColor = NSColor(white: 0.24, alpha: 1).cgColor
        if let image = thumbnails[id] {
            layer.contents = image
            layer.contentsGravity = .resize
        } else if !CGPreflightScreenCaptureAccess(), let icon = icon(of: id) {
            // Only where no image is coming. With Screen Recording the tile stays plain until its image is in: the
            // icon showed for a moment the first time the overview opened, and faded into the image.
            layer.contents = icon
            layer.contentsGravity = .center
            // Drawn 64 points across, whatever size the app's icon comes in.
            layer.contentsScale = CGFloat(icon.width) / 64
        }
        return layer
    }

    /// How long the overview takes to fade in and out, when animations are on.
    static let fadeIn: TimeInterval = 0.15
    static let fadeOut: TimeInterval = 0.12

    /// Closes the overview, fading it out unless `animated` is false: a pick closes it at once, as a sliding switch
    /// captures the screen straight away.
    func close(animated: Bool = true) {
        AppState.shared.hotkeys.capture = nil
        refresh?.invalidate()
        refresh = nil
        if let panel {
            if animated, AppState.shared.coordinator?.animates == true {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = Self.fadeOut
                    panel.animator().alphaValue = 0
                }, completionHandler: { panel.orderOut(nil) })
            } else {
                panel.orderOut(nil)
            }
        }
        panel = nil
        layout = nil
        display = nil
        selected = nil
        rowLayers = []
        shifts = []
        selection = nil
        content = nil
        scrolled = 0
    }

    /// The managed windows on a Space: tiled ones where their workspace's layout puts them, then floating ones where
    /// they are, each in the display's own coordinates.
    private func windows(on space: SpaceID, of display: Display, _ coordinator: Coordinator) -> [(id: WindowID, frame: CGRect)] {
        // Out-of-view columns where the strip has them: parked at the display's edge, as on screen, they all lay on
        // top of each other there.
        let planned = coordinator.stripFrames(on: space)
        let order = coordinator.workspaces[space]?.layout().order ?? []
        let tiled = order.compactMap { id in planned[id].map { (id, $0) } }
        let floating = coordinator.model.windows.values
            .filter { $0.spaceID == space && planned[$0.id] == nil && coordinator.layout(of: $0.id) == .floating
                && !$0.isMinimized && !coordinator.isBorderWindow($0.id) }
            .map { ($0.id, $0.frame) }
        return (tiled.reversed() + floating).map { (id: $0.0, frame: $0.1.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)) }
    }

    // MARK: Keys and clicks

    private func key(_ event: CGEvent) {
        guard let layout, let selected else { return close() }
        let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let named = { (names: String...) in names.contains { KeyCombo.keyCodes[$0] == code } }
        if named("esc") { close() }
        else if named("enter", "space") { pick(selected) }
        else if named("left", "h") { select(layout.move(selected, .left, shifts: shifts)) }
        else if named("right", "l") { select(layout.move(selected, .right, shifts: shifts)) }
        else if named("up", "k") { select(layout.move(selected, .up, shifts: shifts)) }
        else if named("down", "j") { select(layout.move(selected, .down, shifts: shifts)) }
    }

    /// `point`: in the panel, top-left origin.
    private func click(at point: CGPoint) {
        guard let target = layout?.target(at: CGPoint(x: point.x, y: point.y + scrolled), shifts: shifts) else {
            return close()
        }
        pick(target)
    }

    private func select(_ target: OverviewLayout.Target) {
        selected = target
        update(animated: true)
    }

    /// Scrolls the selected row to the middle and its strip to the selected window, fades the rows by distance, and
    /// moves every window, ghost, count and the ring to match.
    private func update(animated: Bool) {
        guard let layout, let selected, let row = layout.row(of: selected) else { return }
        if case .window(let id) = selected { shifts[row] = layout.shift(toReveal: id, row: row, from: shifts[row]) }
        scrolled = layout.scroll(toShow: row)
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.18)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1))
        content?.frame.origin.y = -scrolled
        for (i, layers) in rowLayers.enumerated() {
            layers.group.opacity = Float(layout.opacity(of: i, scroll: scrolled))
            let viewport = layout.viewports[i]
            for window in layout.rows[i].windows {
                guard let pair = layers.windows[window.id] else { continue }
                let rect = layout.tile(window.frame, row: i, shift: shifts[i])
                pair.ghost.frame = rect
                pair.main.frame = rect.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
            }
            let hidden = layout.hidden(inRow: i, shift: shifts[i])
            Self.set(layers.left, count: hidden.left, at: CGPoint(x: viewport.minX - 8, y: viewport.midY), trailing: true)
            Self.set(layers.right, count: hidden.right, at: CGPoint(x: viewport.maxX + 8, y: viewport.midY), trailing: false)
        }
        if let ring = selection {
            let rect: CGRect
            switch selected {
            case .window(let id): rect = layout.tiles(shifts: shifts).first { $0.id == id }?.rect ?? layout.viewports[row]
            case .workspace: rect = layout.viewports[row]
            }
            ring.frame = rect.insetBy(dx: -3, dy: -3)
        }
        CATransaction.commit()
    }

    /// Switches to the target's workspace and focuses its window.
    private func pick(_ target: OverviewLayout.Target) {
        guard let layout, let display, let row = layout.row(of: target) else { return close() }
        let number = layout.rows[row].number
        let space = layout.rows[row].space
        close(animated: false)
        guard case .window(let id) = target else {
            _ = Dispatcher.run(.workspace(.number(number)))
            return
        }
        let focus: () -> Void = { AppState.shared.coordinator?.focus(id) }
        if AppState.shared.displays.display(display.uuid)?.currentSpaceID == space {
            focus()
        } else {
            _ = try? Dispatcher.showWorkspace(number, landed: focus)
        }
    }

    // MARK: Images

    /// Every window's image, and the desktop's, taken again in the background and swapped in as they come.
    private func capture() {
        guard CGPreflightScreenCaptureAccess(), let layout, let display else { return }
        let scale = screen(of: display.id)?.backingScaleFactor ?? 1
        let ids = Set(layout.tiles().map(\.id))
        let size = layout.viewports.first?.size ?? .zero
        Task { @MainActor in
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            else { return }
            if let source = content.displays.first(where: { $0.displayID == display.id }) {
                let configuration = SCStreamConfiguration()
                configuration.width = Int(size.width * scale)
                configuration.height = Int(size.height * scale)
                configuration.showsCursor = false
                let desktopWindows = content.windows.filter { $0.isOnScreen && $0.windowLayer < 0 }
                if let image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: source, including: desktopWindows), configuration: configuration) {
                    desktop = image
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    rowLayers.forEach { $0.desktop.contents = image }
                    CATransaction.commit()
                }
            }
            await withTaskGroup(of: (WindowID, CGImage?).self) { group in
                for window in content.windows where ids.contains(WindowID(window.windowID)) {
                    let configuration = SCStreamConfiguration()
                    configuration.width = max(1, Int(window.frame.width * layout.scale * scale))
                    configuration.height = max(1, Int(window.frame.height * layout.scale * scale))
                    configuration.showsCursor = false
                    group.addTask {
                        let image = try? await SCScreenshotManager.captureImage(
                            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
                        return (WindowID(window.windowID), image)
                    }
                }
                for await (id, image) in group {
                    guard let image else { continue }
                    thumbnails[id] = image
                    // Swapped in at once: Core Animation would fade each new image in over the one before.
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    for layers in rowLayers {
                        guard let pair = layers.windows[id] else { continue }
                        for layer in [pair.main, pair.ghost] {
                            layer.contentsGravity = .resize
                            layer.contentsScale = 1
                            layer.contents = image
                        }
                    }
                    CATransaction.commit()
                }
            }
        }
    }

    private func icon(of id: WindowID) -> CGImage? {
        guard let pid = AppState.shared.coordinator?.model.windows[id]?.pid,
              let icon = NSRunningApplication(processIdentifier: pid)?.icon else { return nil }
        var rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        return icon.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    // MARK: Decoration

    /// A count of columns out of view, as "+2", beside a row.
    private static func chip(scale: CGFloat) -> CATextLayer {
        let chip = CATextLayer()
        chip.fontSize = 12
        chip.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        chip.foregroundColor = NSColor(white: 0.8, alpha: 1).cgColor
        chip.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor
        chip.cornerRadius = 9
        chip.alignmentMode = .center
        chip.contentsScale = scale
        return chip
    }

    private static func set(_ chip: CATextLayer, count: Int, at point: CGPoint, trailing: Bool) {
        chip.isHidden = count == 0
        chip.string = "+\(count)"
        let size = CGSize(width: 30, height: 18)
        chip.frame = CGRect(x: trailing ? point.x - size.width : point.x, y: point.y - size.height / 2,
                            width: size.width, height: size.height)
    }

    /// The rows fade into the background towards the top and bottom edges.
    private static func addFades(to base: CALayer, size: CGSize) {
        let clear = background.withAlphaComponent(0).cgColor, solid = background.cgColor
        for (top, height) in [(true, size.height * 0.2), (false, size.height * 0.25)] {
            let fade = CAGradientLayer()
            fade.frame = CGRect(x: 0, y: top ? 0 : size.height - height, width: size.width, height: height)
            fade.colors = top ? [solid, clear] : [clear, solid, solid]
            fade.locations = top ? [0, 1] : [0, 0.75, 1]
            base.addSublayer(fade)
        }
    }

    /// The keys, along the bottom.
    private static func addHints(to base: CALayer, size: CGSize, scale: CGFloat) {
        let hints = CATextLayer()
        hints.string = "← →  window      ↑ ↓  workspace      ⏎  go      esc  close"
        hints.fontSize = 13
        hints.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        hints.foregroundColor = NSColor(white: 0.62, alpha: 1).cgColor
        hints.alignmentMode = .center
        hints.contentsScale = scale
        hints.frame = CGRect(x: 0, y: size.height - 40, width: size.width, height: 20)
        base.addSublayer(hints)
    }

    // MARK: The panel

    private static func panel(covering frame: CGRect, onPick: @escaping (CGPoint) -> Void) -> NSPanel {
        let appKit = CGRect(x: frame.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - frame.maxY,
                            width: frame.width, height: frame.height)
        let panel = NSPanel(contentRect: appKit, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = true
        panel.hasShadow = false
        panel.animationBehavior = .none
        let view = OverviewView(frame: CGRect(origin: .zero, size: frame.size), onClick: onPick)
        panel.contentView = view
        panel.setFrame(appKit, display: false)
        return panel
    }
}

/// The overview's view: its layers count down from the top, as the layout does, and a click is handed on in those
/// coordinates.
private final class OverviewView: NSView {
    private let onClick: (CGPoint) -> Void

    init(frame: CGRect, onClick: @escaping (CGPoint) -> Void) {
        self.onClick = onClick
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer!.isGeometryFlipped = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onClick(convert(event.locationInWindow, from: nil))
    }
}
