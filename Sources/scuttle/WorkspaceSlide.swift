import AppKit
import QuartzCore
import ScreenCaptureKit
import ScuttleConfig
import ScuttleIDs
import ScuttlePrivate

// `[animations] workspace-switch = 'slide'`: workspaces slide vertically, as in niri. macOS's own Space animation only
// goes sideways, and windows on two Spaces are never on screen together, so the slide is drawn over the instant
// switch: a panel over the display's visible area shows an image of the workspace being left, the Space changes
// underneath it, and that image slides out while one of the arriving workspace slides in behind it. The arriving
// image is the one saved when that workspace was last on screen, or, for one not on screen since scuttle started,
// one put together from its windows over the desktop (`compose`), as is one of a workspace scuttle moved a window to
// or from while it was off screen (`changed`). It is not replaced by one taken from under the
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
        /// Whether the Space switch under the panel has been posted.
        var posted = false
        var landed = false
        var slid = false
        /// Whether the workspace arriving changed while off screen, and its windows glide to their places as it lands.
        var settles = false
        init(target: SpaceID) { self.target = target }
    }

    /// How long a desktop is on screen before its image is saved: long enough for windows a switch shows to have
    /// drawn.
    private static let settle: TimeInterval = 0.3
    /// How long after its slide a panel waits for the switch to land before it is taken away regardless.
    private static let landingGrace: TimeInterval = 1

    private var config: Animations { AppState.shared.config.animations }
    private var duration: TimeInterval { Double(config.durationMs) / 1000 }
    /// How long the slide itself takes: a display's height in the time a window glides a column's width was too
    /// fast to follow.
    private var slideDuration: TimeInterval { Double(config.workspaceSwitchDurationMs) / 1000 }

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
        let ended = flights[display.uuid]
        end(display.uuid)
        // Its switch may be posted and not landed: the display is then neither on the Space it is headed for nor
        // showing it, so there is nothing to take an image of or to compare the target with. The switcher takes the
        // new target after the one on its way, without a slide. Compared with the display's Space instead, a switch
        // back while the first still slid was refused, and left the display where the first was going.
        if SpaceSwitcher.shared.destination(on: display.uuid) != nil {
            return scuttle.switchSpace(toSpaceID: target, on: display, landed: landed)
        }
        guard display.currentSpaceID != target else {
            // Asked back before the slide had switched: the display never left, and that is where it was asked to be.
            guard let ended, !ended.posted else { return false }
            landed?()
            return true
        }
        guard isOn, hasAccess(), display.isDesktop(display.currentSpaceID), display.isDesktop(target),
              let arriving = images[target], let source = sources[display.id] else {
            return scuttle.switchSpace(toSpaceID: target, on: display, landed: landed)
        }
        let flight = Flight(target: target)
        flights[display.uuid] = flight
        let leaving = display.currentSpaceID
        var begun = false
        let begin = { [weak self] in
            guard let self, !begun, flights[display.uuid] === flight else { return }
            begun = true
            // The menu bar is taken too: the panel covers it with this picture of it (`slide`).
            let visible = display.visibleArea
            let barHeight = visible.minY - display.frame.minY
            let area = Self.withMenuBar(visible, in: display.frame)
            capture(source, area: area, of: display) { [weak self] whole in
                guard let self, flights[display.uuid] === flight else { return }
                var bar: CGImage?
                var image = whole
                if let whole, barHeight > 0 {
                    let k = CGFloat(whole.height) / area.height
                    bar = whole.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(whole.width), height: barHeight * k))
                    image = whole.cropping(to: CGRect(x: 0, y: barHeight * k, width: CGFloat(whole.width), height: CGFloat(whole.height) - barHeight * k))
                }
                guard let image else {
                    flights[display.uuid] = nil
                    scuttle.switchSpace(toSpaceID: target, on: display, landed: landed)
                    return
                }
                // A workspace a window was just taken from is left as it is on screen, the window gone and its
                // neighbours not yet closed up: good to slide away, not to come back to.
                let changed = stale.contains(leaving)
                keep(image, for: leaving)
                if changed { stale.insert(leaving) }
                slide(flight, on: display, from: image, to: images[target] ?? arriving, bar: bar, barHeight: barHeight, downward: downward, landed: landed)
            }
        }
        // The saved image of a workspace a window was just moved to, as `move-window-to-workspace --follow` does,
        // doesn't have the window: the slide ended on the workspace without it, and it appeared as the panel went.
        // The image is put together again first, the display left as it is meanwhile.
        guard stale.contains(target) else {
            begin()
            return true
        }
        flight.settles = true
        waiting[target, default: []].append(begin)
        composeUnseen()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.composeGrace, execute: begin)
        return true
    }

    /// A window was moved to or from a desktop by scuttle. Off screen, the image saved of it no longer shows it, and
    /// is put together again from its windows, as for a desktop not seen yet. On screen, it is when it has been left.
    func changed(_ space: SpaceID) {
        guard isOn, images[space] != nil else { return }
        stale.insert(space)
        changes[space, default: 0] += 1
        // Not before a slide the same command starts has said it is waiting, which hurries it.
        DispatchQueue.main.async { [weak self] in self?.composeUnseen() }
    }

    /// How long a slide waits for the image of a workspace that changed before it goes with the one it has.
    private static let composeGrace: TimeInterval = 0.4

    /// Covers the display, switches the Space underneath and slides.
    /// The Dock draws a frame of its own switch in about one switch in three: the Spaces part of the way across,
    /// sideways, or the Space arriving before its windows are drawn. It carries every window on the Space with it,
    /// one on all Spaces and above them included, and the menu bar; the slide stopped for that frame and showed it.
    /// So the panel is in a Space of its own above the desktops, which the Dock leaves alone, and covers the menu
    /// bar with a picture of it, still while the workspaces slide under it.
    private func slide(_ flight: Flight, on display: Display, from leaving: CGImage, to arriving: CGImage,
                       bar: CGImage? = nil, barHeight: CGFloat = 0, downward: Bool, landed: (() -> Void)?) {
        let uuid = display.uuid, visible = display.visibleArea
        let area = bar == nil ? visible : Self.withMenuBar(visible, in: display.frame)
        let panel = Self.panel(covering: area)
        let size = visible.size
        let whole = CALayer()
        whole.frame = CGRect(origin: .zero, size: area.size)
        let root = CALayer()
        root.frame = CGRect(origin: .zero, size: size)
        root.masksToBounds = true
        whole.addSublayer(root)
        if let bar {
            let top = CALayer()
            top.contents = bar
            top.frame = CGRect(x: 0, y: size.height, width: size.width, height: barHeight)
            whole.addSublayer(top)
        }
        let out = CALayer(), into = CALayer()
        out.contents = leaving
        into.contents = arriving
        out.frame = root.bounds
        // Layer y grows upward: the workspace below starts one height down. The two meet: with black between them,
        // the black was the last thing to leave, under the menu bar.
        let step = size.height
        into.frame = root.bounds.offsetBy(dx: 0, dy: downward ? -step : step)
        root.addSublayer(out)
        root.addSublayer(into)
        let host = NSView(frame: whole.frame)
        host.layer = whole
        host.wantsLayer = true
        panel.contentView = host
        panel.orderFrontRegardless()
        scuttle_raise_above_spaces(UInt32(panel.windowNumber))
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

    /// How long past a glide's length the panel stays over windows gliding into place.
    private static let settleMargin: TimeInterval = 0.05

    /// How many display frames the panel is given to show before the Space changes under it.
    private static let framesToShow = 2

    /// Switches the Space under the panel and slides the two images by `distance`.
    private func start(_ flight: Flight, on display: Display, sliding layers: [CALayer], by distance: CGFloat,
                       landed: (() -> Void)?) {
        let uuid = display.uuid
        let posted = scuttle.switchSpace(toSpaceID: flight.target, on: display) { [weak self] in
            landed?()
            let show = { [weak self] in
                flight.landed = true
                self?.end(uuid, ifDone: flight)
            }
            // A window moved to the workspace while it was off screen is put in its column as the workspace shows, and
            // the columns glide to make room: for the last frames of that the panel was gone, and they were seen to
            // shift. The picture is of them in place, and stays until they are.
            guard flight.settles, let self else { return show() }
            DispatchQueue.main.asyncAfter(deadline: .now() + duration + Self.settleMargin, execute: show)
        }
        guard posted else {
            // Already there after all, as the switch found it.
            return end(uuid)
        }
        flight.posted = true
        CATransaction.begin()
        CATransaction.setAnimationDuration(slideDuration)
        // Eased in and out, so that the two workspaces are seen to travel together. Easing out only, it was two
        // thirds of the way in three frames: the workspace arriving was there before it was seen to come, and the
        // slide looked like the one leaving being pulled off it.
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        for layer in layers { layer.position.y += distance }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + slideDuration) { [weak self] in
            flight.slid = true
            self?.end(uuid, ifDone: flight)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + slideDuration + Self.landingGrace) { [weak self] in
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
            stale = []
            listed = nil
            desktops = [:]
            sources = [:]
            return
        }
        let spaces = Set(model.displays.flatMap(\.spaceIDs))
        images = images.filter { spaces.contains($0.key) }
        stale.formIntersection(spaces)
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
        stale.remove(space)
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
        guard !composing else { return composeAgain = true }
        var unseen = AppState.shared.displays.displays.flatMap { display in
            display.desktops.filter { $0 != display.currentSpaceID && needsComposing($0) }.map { ($0, display) }
        }
        guard !unseen.isEmpty else { return }
        // A slide waiting for one has it put together alone, from the windows and the desktop as last listed: listing
        // them and taking the desktop are half the time it takes. The rest follow, listed afresh.
        let hurried = unseen.filter { waiting[$0.0] != nil }
        if !hurried.isEmpty { unseen = hurried }
        composing = true
        composeAgain = !hurried.isEmpty
        Task { @MainActor in
            defer {
                composing = false
                // What was left for later, marked meanwhile, or changed again as it was put together.
                if composeAgain { composeUnseen() }
            }
            var content = listed
            let known = Set(content?.windows.map(\.windowID) ?? [])
            let needed = hurried.flatMap { windows(of: $0.0) }.map(\.rawValue)
            if hurried.isEmpty || content == nil || !known.isSuperset(of: needed) {
                content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                listed = content
            }
            guard let content else { return log("slide: listing windows to put workspaces together failed") }
            let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
            // Front to back, every Space's windows.
            let order = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? [])
                .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
            let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            for (space, display) in unseen where needsComposing(space) {
                let change = changes[space]
                defer { waiting.removeValue(forKey: space)?.forEach { $0() } }
                guard let source = sources[display.id],
                      let image = await compose(space, on: display, source: source, windows: byID, content: content,
                                                rank: rank, hurried: !hurried.isEmpty),
                      needsComposing(space) else {
                    stale.remove(space)
                    continue
                }
                images[space] = image
                composed.insert(space)
                if changes[space] == change { stale.remove(space) } else { composeAgain = true }
            }
        }
    }

    /// The windows drawn into a desktop's image: all on its Space but scuttle's borders.
    private func windows(of space: SpaceID) -> [WindowID] {
        spaceWindows(space, includingMinimized: false).filter { AppState.shared.coordinator?.isBorderWindow($0) != true }
    }

    /// No image, or one that was put together, or one taken before a window was moved to or from the desktop.
    private func needsComposing(_ space: SpaceID) -> Bool {
        images[space] == nil || composed.contains(space) || stale.contains(space)
    }

    private var composing = false
    private var composeAgain = false
    /// Desktops whose image was saved before scuttle moved a window to or from them.
    private var stale: Set<SpaceID> = []
    /// How many times each was changed, to tell an image put together before the last change.
    private var changes: [SpaceID: Int] = [:]
    /// Slides waiting for a desktop's image to be put together.
    private var waiting: [SpaceID: [() -> Void]] = [:]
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

    /// `hurried`: a slide is waiting, and the desktop is the one taken last, if there is one.
    @MainActor
    private func compose(_ space: SpaceID, on display: Display, source: SCDisplay, windows byID: [CGWindowID: SCWindow],
                         content: SCShareableContent, rank: [CGWindowID: Int], hurried: Bool) async -> CGImage? {
        let area = display.visibleArea
        let scale = screen(of: display.id)?.backingScaleFactor ?? 1
        var desktop = hurried ? desktops[display.id] : nil
        if desktop?.width != Int(area.width * scale) || desktop?.height != Int(area.height * scale) { desktop = nil }
        if desktop == nil {
            // Below every window: the wallpaper, desktop icons and widgets.
            let below = content.windows.filter { $0.isOnScreen && $0.windowLayer < 0 }
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = Self.sourceRect(area, in: display.frame)
            configuration.width = Int(area.width * scale)
            configuration.height = Int(area.height * scale)
            configuration.showsCursor = false
            desktop = try? await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: source, including: below), configuration: configuration)
            desktops[display.id] = desktop
        }
        guard let background = desktop,
              let context = CGContext(data: nil, width: background.width, height: background.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: background.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.draw(background, in: CGRect(x: 0, y: 0, width: background.width, height: background.height))
        // Tiled windows where scuttle will put them as the workspace shows, the rest where they are.
        let planned = AppState.shared.coordinator?.plannedFrames(on: space) ?? [:]
        let shown = windows(of: space).sorted { rank[$0.rawValue, default: .max] > rank[$1.rawValue, default: .max] }
        for id in shown {
            let frame = planned[id] ?? windowInfo(id).frame
            guard !frame.isEmpty, frame.intersects(area) else { continue }
            // From the window server, in a few milliseconds; through ScreenCaptureKit, some 35 a window, if it gives
            // none.
            var image = scuttle_window_image(id.rawValue)
            if image == nil, let window = byID[id.rawValue] {
                let single = SCStreamConfiguration()
                single.width = Int(frame.width * scale)
                single.height = Int(frame.height * scale)
                single.showsCursor = false
                image = try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: single)
            }
            guard let image else { continue }
            // Context y grows upward from the area's bottom.
            context.draw(image, in: CGRect(x: (frame.minX - area.minX) * scale, y: (area.maxY - frame.maxY) * scale,
                                           width: frame.width * scale, height: frame.height * scale))
        }
        return context.makeImage()
    }

    /// The windows as ScreenCaptureKit last listed them, and each display's desktop as last taken, for an image put
    /// together in a hurry.
    private var listed: SCShareableContent?
    private var desktops: [CGDirectDisplayID: CGImage] = [:]

    /// The display's visible area as it is on screen, at the screen's resolution. Calls back on the main thread, with
    /// nil if the capture failed.
    private func capture(_ source: SCDisplay, area: CGRect, of display: Display, then done: @escaping (CGImage?) -> Void) {
        let scale = screen(of: display.id)?.backingScaleFactor ?? 1
        let width = Int(area.width * scale), height = Int(area.height * scale)
        // The rectangle of the screen as the window server put it together. A capture of the display through a
        // content filter is put together again from its windows, without their shadows or the rim macOS draws around
        // them: with that for the slide's image, the shadows went as the slide came up and came back as it gave
        // way, and the wallpaper in the gaps and scuttle's borders flashed lighter for as long as it lasted
        // (`seam` and `pop` in `scripts/anim/slide.py`). It takes a third of the time, too.
        let filtered = {
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = Self.sourceRect(area, in: display.frame)
            configuration.width = width
            configuration.height = height
            configuration.showsCursor = false
            let filter = SCContentFilter(display: source, excludingWindows: [])
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                if let error { log("slide: capture failed: \(error.localizedDescription)") }
                DispatchQueue.main.async { done(image) }
            }
        }
        // `SCUTTLE_SLIDE_CAPTURE=filter` is the way back, to compare with (scripts/anim/README.md).
        guard ProcessInfo.processInfo.environment["SCUTTLE_SLIDE_CAPTURE"] != "filter" else { return filtered() }
        SCScreenshotManager.captureImage(in: area) { image, error in
            if let image, abs(image.width - width) <= 1, abs(image.height - height) <= 1 {
                // About one in a hundred came back all black, and the workspace being left slid away as a black
                // screen (`bare` in slide.py read 100).
                if !Self.isBlank(image) { return DispatchQueue.main.async { done(image) } }
                log("slide: the capture of the screen came back black; taking the display's instead")
            } else if let error {
                log("slide: capture of the screen failed: \(error.localizedDescription)")
            }
            // Black, not at the screen's resolution, or not at all: the display through a filter, without shadows.
            filtered()
        }
    }

    /// Whether an image is black all over, going by a grid of its pixels: a capture that failed without saying so.
    /// A screen that is black gives one too, and is then only taken again.
    static func isBlank(_ image: CGImage) -> Bool {
        let bytes = image.bitsPerPixel / 8
        guard bytes >= 3, image.bitsPerComponent == 8, let data = image.dataProvider?.data,
              let base = CFDataGetBytePtr(data) else { return false }
        let length = CFDataGetLength(data)
        for row in 0..<16 {
            for column in 0..<16 {
                let x = (2 * column + 1) * image.width / 32, y = (2 * row + 1) * image.height / 32
                let at = y * image.bytesPerRow + x * bytes
                guard at + bytes <= length else { return false }
                // Whatever the order of the channels: with the largest left out, as alpha is, the rest are dark.
                let channels = (0..<bytes).map { base[at + $0] }.sorted()
                if channels.dropLast().contains(where: { $0 > 2 }) { return false }
            }
        }
        return true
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

    /// The display's visible area and the menu bar above it.
    static func withMenuBar(_ visible: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: visible.minX, y: frame.minY, width: visible.width, height: visible.maxY - frame.minY)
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
