import AppKit
import QuartzCore
import ScreenCaptureKit
import ScuttleConfig
import ScuttleIDs

// `[animations] workspace-switch = 'slide'`: workspaces slide vertically, as in niri. macOS's own Space animation only
// goes sideways, and windows on two Spaces are never on screen together, so the slide is drawn over the instant
// switch: a panel over the display's visible area shows an image of the workspace being left, the Space changes
// underneath it, and that image slides out while one of the arriving workspace slides in behind it. The arriving
// image is the one saved when that workspace was last on screen, or, for one not on screen since scuttle started,
// one put together from its windows over the desktop (`compose`). It is not replaced by one taken from under the
// panel as the switch lands: macOS has not drawn the arriving windows yet then, and a capture shows the wallpaper
// alone, which flashed at the end of the slide. The menu bar and the Dock stay put. Without Screen Recording, or without a saved image of
// the arriving workspace, the switch is instant, as before. Main thread only.
final class WorkspaceSlide {
    static let shared = WorkspaceSlide()

    /// What each desktop looked like when it was last on screen, its visible area only.
    private var images: [SpaceID: CGImage] = [:]
    private var flights: [DisplayID: Flight] = [:]
    /// The displays as ScreenCaptureKit names them, kept ready: listing them on a keypress costs tens of milliseconds.
    private var sources: [CGDirectDisplayID: SCDisplay] = [:]
    /// The Space each display last settled on, to save a desktop's image once it has been on screen a moment.
    private var settled: [DisplayID: SpaceID] = [:]
    private var askedForAccess = false

    private final class Flight {
        let target: SpaceID
        var panel: NSPanel?
        var landed = false
        var slid = false
        init(target: SpaceID) { self.target = target }
    }

    /// How long a desktop is on screen before its image is saved: long enough for windows a switch shows to have
    /// drawn.
    private static let settle: TimeInterval = 0.3
    /// How long after its slide a panel waits for the switch to land before it is taken away regardless.
    private static let landingGrace: TimeInterval = 1

    private var config: Animations { AppState.shared.config.animations }
    private var duration: TimeInterval { Double(config.durationMs) / 1000 }

    /// Whether workspace switches slide, Screen Recording aside.
    var isOn: Bool {
        config.workspaceSwitch == .slide && AppState.shared.coordinator?.animates == true
    }

    /// Follows the displays from here on, saving each desktop's image once it settles on screen. Call once.
    func start() {
        AppState.shared.displays.observeAfterUpdates { [weak self] model in self?.displaysChanged(model) }
        EventHub.shared.subscribe { [weak self] event in
            switch event.kind {
            case .windowCreate, .windowDestroy, .windowClose, .windowHide, .windowUnhide, .windowMove, .windowResize:
                self?.recomposeSoon()
            default: break
            }
        }
        displaysChanged(AppState.shared.displays)
    }

    /// Picks up a config change: turned on, the desktops on screen are saved; turned off, the images are dropped.
    func update() {
        displaysChanged(AppState.shared.displays)
    }

    /// The Space a display is headed to while its slide waits for the image to slide out.
    func destination(on uuid: DisplayID) -> SpaceID? { flights[uuid]?.target }

    /// Switches the display to `target`, sliding when it can. `downward`: the workspace arriving is below the one
    /// being left, so the view moves down to it and the content up. As `switchSpace(toSpaceID:on:landed:)`
    /// otherwise: false if the display is already there.
    @discardableResult
    func switchSpace(to target: SpaceID, on display: Display, downward: Bool, landed: (() -> Void)? = nil) -> Bool {
        // A slide still on screen ends now: the new switch starts from wherever the display is headed.
        end(display.uuid)
        guard display.currentSpaceID != target else { return false }
        guard isOn, hasAccess(), display.isDesktop(display.currentSpaceID), display.isDesktop(target),
              let arriving = images[target], let source = sources[display.id] else {
            return scuttle.switchSpace(toSpaceID: target, on: display, landed: landed)
        }
        let flight = Flight(target: target)
        flights[display.uuid] = flight
        let leaving = display.currentSpaceID
        capture(source, area: display.visibleArea, of: display) { [weak self] image in
            guard let self, flights[display.uuid] === flight else { return }
            guard let image else {
                flights[display.uuid] = nil
                scuttle.switchSpace(toSpaceID: target, on: display, landed: landed)
                return
            }
            keep(image, for: leaving)
            slide(flight, on: display, from: image, to: arriving, downward: downward, landed: landed)
        }
        return true
    }

    /// Covers the display, switches the Space underneath and slides.
    private func slide(_ flight: Flight, on display: Display, from leaving: CGImage, to arriving: CGImage,
                       downward: Bool, landed: (() -> Void)?) {
        let uuid = display.uuid, area = display.visibleArea
        let panel = Self.panel(covering: area)
        let size = area.size
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.masksToBounds = true
        let out = CALayer(), into = CALayer()
        out.contents = leaving
        into.contents = arriving
        out.frame = root.bounds
        // Layer y grows upward: the workspace below starts one height and a gap down.
        let step = size.height + Self.gap
        into.frame = root.bounds.offsetBy(dx: 0, dy: downward ? -step : step)
        root.addSublayer(out)
        root.addSublayer(into)
        let host = NSView(frame: root.frame)
        host.layer = root
        host.wantsLayer = true
        panel.contentView = host
        panel.orderFrontRegardless()
        CATransaction.flush()
        flight.panel = panel
        // The panel shows a frame or two after it is ordered in, with its two display-sized images; a switch posted at
        // once showed the Space arriving for those frames first (`scripts/anim/slide.py`). Its display's frames are
        // counted out before anything moves.
        AfterFrames.wait(Self.framesToShow, on: screen(of: display.id)) { [weak self] in
            guard let self, flights[uuid] === flight else { return }
            start(flight, on: display, sliding: [out, into], by: downward ? step : -step, landed: landed)
        }
    }

    /// How many display frames the panel is given to show before the Space changes under it.
    private static let framesToShow = 2

    /// The panel's black between the two workspaces. Without it the arriving wallpaper met the leaving windows'
    /// bottom edge, and windows as tall as the display, their tops under the menu bar, seemed to roll up into it
    /// rather than slide away.
    static let gap: CGFloat = 40

    /// Switches the Space under the panel and slides the two images by `distance`.
    private func start(_ flight: Flight, on display: Display, sliding layers: [CALayer], by distance: CGFloat,
                       landed: (() -> Void)?) {
        let uuid = display.uuid
        let posted = scuttle.switchSpace(toSpaceID: flight.target, on: display) { [weak self] in
            flight.landed = true
            landed?()
            self?.end(uuid, ifDone: flight)
        }
        guard posted else {
            // Already there after all, as the switch found it.
            return end(uuid)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        // Ease-out (cubic): it moves at once and settles. Easing in as windows glide, the first frames barely moved,
        // which is when the leaving windows looked to shrink rather than slide.
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1))
        for layer in layers { layer.position.y += distance }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            flight.slid = true
            self?.end(uuid, ifDone: flight)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + Self.landingGrace) { [weak self] in
            guard let self, flights[uuid] === flight else { return }
            log("slide: the switch to Space \(flight.target) did not land in time; showing the display")
            end(uuid)
        }
    }

    /// Takes the panel away once the slide is over and the switch has landed.
    private func end(_ uuid: DisplayID, ifDone flight: Flight) {
        guard flights[uuid] === flight, flight.slid, flight.landed else { return }
        end(uuid)
    }

    /// Takes the display's panel away now. A slide still waiting for its first image never switches.
    private func end(_ uuid: DisplayID) {
        guard let flight = flights.removeValue(forKey: uuid) else { return }
        flight.panel?.orderOut(nil)
        flight.panel = nil
    }

    // MARK: Images

    private func displaysChanged(_ model: DisplayModel) {
        guard isOn, hasAccess() else {
            images = [:]
            composed = []
            sources = [:]
            return
        }
        let spaces = Set(model.displays.flatMap(\.spaceIDs))
        images = images.filter { spaces.contains($0.key) }
        if Set(sources.keys) != Set(model.displays.map(\.id)) { loadSources() } else { composeUnseen() }
        for display in model.displays where settled[display.uuid] != display.currentSpaceID {
            settled[display.uuid] = display.currentSpaceID
            guard display.isDesktop(display.currentSpaceID) else { continue }
            let space = display.currentSpaceID
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { [weak self] in
                self?.save(space, on: display.uuid)
            }
        }
    }

    /// Saves the image of a desktop still on screen, once no panel covers it: a slide longer than `settle` is
    /// waited out.
    private func save(_ space: SpaceID, on uuid: DisplayID) {
        if flights[uuid] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.save(space, on: uuid) }
            return
        }
        guard let display = AppState.shared.displays.display(uuid),
              display.currentSpaceID == space, let source = sources[display.id] else { return }
        capture(source, area: display.visibleArea, of: display) { [weak self] image in
            // A slide that started meanwhile may have its panel in the image.
            guard let self, let image, flights[uuid] == nil,
                  AppState.shared.displays.display(uuid)?.currentSpaceID == space else { return }
            keep(image, for: space)
        }
    }

    /// An image taken on screen, which replaces one put together.
    private func keep(_ image: CGImage, for space: SpaceID) {
        images[space] = image
        composed.remove(space)
    }

    private func loadSources() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { [weak self] content, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error { return scuttle.log("slide: listing displays for capture failed: \(error.localizedDescription)") }
                self.sources = Dictionary((content?.displays ?? []).map { ($0.displayID, $0) }, uniquingKeysWith: { a, _ in a })
                self.displaysChangedAfterSources()
            }
        }
    }

    /// Desktops that settled before the displays could be captured are saved now.
    private func displaysChangedAfterSources() {
        for display in AppState.shared.displays.displays where display.isDesktop(display.currentSpaceID) {
            if images[display.currentSpaceID] == nil { save(display.currentSpaceID, on: display.uuid) }
        }
        composeUnseen()
    }

    /// Puts together an image of every desktop with none taken on screen, so the first switch to it after scuttle
    /// starts slides too: the desktop as it is on screen now (the wallpaper, its icons and widgets, taken to be the
    /// same on every Space), with the Space's windows drawn over it back to front, each captured, and drawn where it
    /// will be. scuttle's borders are left out. An image taken on screen replaces it.
    private func composeUnseen() {
        guard !composing else { return }
        let unseen = AppState.shared.displays.displays.flatMap { display in
            display.desktops.filter { $0 != display.currentSpaceID && (images[$0] == nil || composed.contains($0)) }
                .map { ($0, display) }
        }
        guard !unseen.isEmpty else { return }
        composing = true
        Task { @MainActor in
            defer { composing = false }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            else { return log("slide: listing windows to put workspaces together failed") }
            let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            // Front to back, every Space's windows.
            let order = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
                .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
            let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            for (space, display) in unseen where images[space] == nil || composed.contains(space) {
                guard let source = sources[display.id], let image = await compose(space, on: display, source: source,
                                                                                  windows: byID, content: content, rank: rank),
                      images[space] == nil || composed.contains(space) else { continue }
                images[space] = image
                composed.insert(space)
            }
        }
    }
    private var composing = false
    /// Desktops whose image was put together rather than taken on screen: put together again when windows change.
    private var composed: Set<SpaceID> = []
    private var recomposing: DispatchWorkItem?

    /// A window opening, closing or moving may have changed a desktop not on screen. Once windows have been still
    /// for a second, its image is put together again.
    private func recomposeSoon() {
        guard isOn, !composed.isEmpty else { return }
        recomposing?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.composeUnseen() }
        recomposing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    @MainActor
    private func compose(_ space: SpaceID, on display: Display, source: SCDisplay, windows byID: [CGWindowID: SCWindow],
                         content: SCShareableContent, rank: [CGWindowID: Int]) async -> CGImage? {
        let area = display.visibleArea
        let scale = screen(of: display.id)?.backingScaleFactor ?? 1
        // Below every window: the wallpaper, desktop icons and widgets.
        let desktop = content.windows.filter { $0.isOnScreen && $0.windowLayer < 0 }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = Self.sourceRect(area, in: display.frame)
        configuration.width = Int(area.width * scale)
        configuration.height = Int(area.height * scale)
        configuration.showsCursor = false
        guard let background = try? await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: source, including: desktop), configuration: configuration),
              let context = CGContext(data: nil, width: background.width, height: background.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: background.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.draw(background, in: CGRect(x: 0, y: 0, width: background.width, height: background.height))
        let ids = spaceWindows(space, includingMinimized: false)
            .filter { AppState.shared.coordinator?.isBorderWindow($0) != true }
            .sorted { rank[$0.rawValue, default: .max] > rank[$1.rawValue, default: .max] }
        // Tiled windows where scuttle will put them as the workspace shows, the rest where they are.
        let planned = AppState.shared.coordinator?.plannedFrames(on: space) ?? [:]
        for id in ids {
            let frame = planned[id] ?? windowInfo(id).frame
            guard let window = byID[id.rawValue], !frame.isEmpty, frame.intersects(area) else { continue }
            let single = SCStreamConfiguration()
            single.width = Int(frame.width * scale)
            single.height = Int(frame.height * scale)
            single.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: single) else { continue }
            // Context y grows upward from the area's bottom.
            context.draw(image, in: CGRect(x: (frame.minX - area.minX) * scale, y: (area.maxY - frame.maxY) * scale,
                                           width: frame.width * scale, height: frame.height * scale))
        }
        return context.makeImage()
    }

    /// The display's visible area as it is on screen, at the screen's resolution. Calls back on the main thread, with
    /// nil if the capture failed.
    private func capture(_ source: SCDisplay, area: CGRect, of display: Display, then done: @escaping (CGImage?) -> Void) {
        let configuration = SCStreamConfiguration()
        let scale = screen(of: display.id)?.backingScaleFactor ?? 1
        configuration.sourceRect = Self.sourceRect(area, in: display.frame)
        configuration.width = Int(area.width * scale)
        configuration.height = Int(area.height * scale)
        configuration.showsCursor = false
        let filter = SCContentFilter(display: source, excludingWindows: [])
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
            if let error { log("slide: capture failed: \(error.localizedDescription)") }
            DispatchQueue.main.async { done(image) }
        }
    }

    /// Asks macOS for Screen Recording the first time a slide needs it. macOS shows its prompt once; the grant takes
    /// effect when scuttle is opened again.
    private func hasAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        if !askedForAccess {
            askedForAccess = true
            log("slide: workspace-switch = 'slide' needs Screen Recording; switching instantly until scuttle has it and is reopened")
            CGRequestScreenCaptureAccess()
        }
        return false
    }

    // MARK: Geometry

    /// The area in the display's own points, top-left origin, as ScreenCaptureKit takes a source rectangle.
    static func sourceRect(_ area: CGRect, in frame: CGRect) -> CGRect {
        area.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    /// Top-left global to AppKit's bottom-left, flipped around the primary screen.
    static func appKitFrame(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A panel over `area` on every Space. Screen recordings see it, as `scripts/anim/slide.py` needs; no image is
    /// saved while one is up.
    private static func panel(covering area: CGRect) -> NSPanel {
        let frame = appKitFrame(area, primaryHeight: NSScreen.screens.first?.frame.height ?? 0)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.setFrame(frame, display: false)
        return panel
    }
}

/// Runs a closure once a screen has shown `count` more frames, by its display link. At once without a screen.
private final class AfterFrames: NSObject {
    private var left: Int
    private let then: () -> Void
    private var link: CADisplayLink?
    /// Each waiter keeps itself alive until it has run.
    private static var waiting: Set<AfterFrames> = []

    private init(_ count: Int, then: @escaping () -> Void) {
        left = count
        self.then = then
    }

    static func wait(_ count: Int, on screen: NSScreen?, then: @escaping () -> Void) {
        guard let screen, count > 0 else { return then() }
        let waiter = AfterFrames(count, then: then)
        let link = screen.displayLink(target: waiter, selector: #selector(tick))
        waiter.link = link
        waiting.insert(waiter)
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        left -= 1
        guard left <= 0 else { return }
        link.invalidate()
        Self.waiting.remove(self)
        then()
    }
}
