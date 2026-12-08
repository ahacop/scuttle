import Foundation
import ScuttleCommands
import TOMLDecoder

// Config types and TOML loading. No AppKit here; Carbon.HIToolbox for the key codes only.
// TOML keys are kebab-case, Swift properties camelCase. Every key is optional; the defaults are the
// property initial values, and the shipped file (DefaultConfig.swift) spells out the same values.

public struct Config: Equatable {
    public var startAtLogin = true
    /// Workspaces across all displays, numbered from 1. Each is one native Space.
    public var workspaces = 5
    /// `[workspace-to-display]`: by workspace number, the display patterns it lives on, the first that matches
    /// a connected display winning. Other workspaces, and these when no pattern matches, live on the main display.
    public var workspaceDisplays: [WorkspaceNumber: [MonitorPattern]] = [:]
    /// Renumber workspaces when their Spaces are reordered, rather than moving windows back to keep the numbers.
    public var followSpaceOrder = false
    /// Whether scuttle tiles numbered workspaces unless overridden.
    public var defaultTiling = true
    /// Workspace numbers (1-based) with their own tiling settings, resolved against the top-level defaults.
    public var workspaceLayouts: [WorkspaceNumber: WorkspaceSettings] = [:]
    /// Cmd-Tab and Dock clicks go through the fast switch.
    public var followAppActivation = FollowAppActivation()
    /// Float standard windows whose fullscreen button is missing or disabled, as AeroSpace does.
    public var floatWindowsWithoutFullscreen = true
    /// Bring windows straight back out of macOS's native full screen, showing them with scuttle's `fullscreen`
    /// on their workspace instead, so every window stays on a scuttle workspace. Off, a window in native full
    /// screen is left on its full-screen Space, where nothing is tiled.
    public var blockNativeFullscreen = false
    /// The share of the width inside the outer gaps a fullscreen window takes, centred.
    /// 1 fills the width. `[display.<pattern>]` and workspace tables override it.
    public var fullscreenWidth = 1.0
    /// A lone window's share, or nil to use the resolved fullscreen width.
    public var loneWindowWidth: Double?
    public var scrolling = Scrolling()
    public var gaps = Gaps()
    /// `[display.<pattern>]` overrides, in file order.
    public var displays: [DisplayOverride] = []
    public var borders = Borders()
    public var focusFollowsMouse = FocusFollowsMouse()
    public var swipe = Swipe()
    public var animations = Animations()
    public var drag = Drag()
    public var modifiers = ModifierSides()
    public var hooks = Hooks()
    /// `[[rules]]`, in file order.
    public var rules: [WindowRule] = []
    /// `[bindings]`: the key bindings.
    public var bindings = Bindings()

    public init() {}

    /// `~/.config/scuttle/scuttle.toml`, or the file `SCUTTLE_CONFIG` names: scripts/anim records with a config of
    /// its own, so its measures don't depend on the settings of whoever runs it.
    public static var userConfigURL: URL {
        if let path = ProcessInfo.processInfo.environment["SCUTTLE_CONFIG"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/scuttle/scuttle.toml")
    }

    /// The config shipped with scuttle, used when the user has none.
    public static let `default` = try! parse(defaultTOML)

    /// Write the default config to `url`, creating its folder, if there is nothing there yet. A symlink counts
    /// even when what it points to is missing, such as a dotfiles checkout not cloned yet: writing would replace it.
    public static func writeDefaultIfMissing(at url: URL) {
        // Unlike fileExists, attributesOfItem describes a symlink itself rather than following it.
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) == nil else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (defaultTOML + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    public static func load(from url: URL) throws(ConfigError) -> Config {
        let toml: String
        do {
            toml = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ConfigError("can't read \(url.path): \(error.localizedDescription)")
        }
        return try parse(toml)
    }

    /// Only changed border settings bypass window updates; an unchanged reload still retries arrangement.
    public func requiresWindowUpdate(comparedTo previous: Config) -> Bool {
        guard borders != previous.borders else { return true }
        var nonDecoration = self
        nonDecoration.borders = previous.borders
        return nonDecoration != previous
    }

    public static func parse(_ toml: String) throws(ConfigError) -> Config {
        let root: TOMLTable
        do {
            root = try TOMLTable(source: toml)
        } catch {
            // Syntax errors; TOMLDecoder's text already carries the line.
            throw ConfigError("\(error)")
        }
        do {
            return try Config(Table(root))
        } catch let error as ConfigError {
            var error = error
            error.line = error.line ?? lineNumber(of: error.path, in: toml)
            throw error
        } catch {
            throw ConfigError("\(error)")
        }
    }

    init(_ t: Table) throws {
        startAtLogin = try t.bool("start-at-login") ?? startAtLogin
        workspaces = try t.int("workspaces") ?? workspaces
        guard workspaces >= 1 else { throw ConfigError(path: "workspaces", "must be at least 1") }
        if let assignments = try t.table("workspace-to-display") {
            for key in assignments.keys {
                guard let n = Int(key), String(n) == key, (1...workspaces).contains(n) else {
                    throw ConfigError(path: assignments.path(key), "'\(key)' is not a workspace number from 1 to \(workspaces)")
                }
                let patterns = try assignments.stringOrStrings(key)!
                guard !patterns.isEmpty, !patterns.contains("") else {
                    throw ConfigError(path: assignments.path(key), "a display pattern can't be empty")
                }
                workspaceDisplays[WorkspaceNumber(n)] = patterns.map(MonitorPattern.init)
            }
            try assignments.done()
        }
        followSpaceOrder = try t.bool("follow-space-order") ?? followSpaceOrder
        defaultTiling = try t.bool("default-tiling") ?? defaultTiling
        if let workspacesTable = try t.table("workspace") {
            for number in workspacesTable.keys {
                guard let index = Int(number), index > 0, String(index) == number else {
                    throw ConfigError(path: workspacesTable.path(number), "expected a positive workspace number")
                }
                workspaceLayouts[WorkspaceNumber(index)] = try WorkspaceSettings(workspacesTable.table(number)!,
                                                                base: WorkspaceSettings(tiling: defaultTiling))
            }
        }
        followAppActivation = try FollowAppActivation(t, "follow-app-activation") ?? followAppActivation
        floatWindowsWithoutFullscreen = try t.bool("float-windows-without-fullscreen") ?? floatWindowsWithoutFullscreen
        blockNativeFullscreen = try t.bool("block-native-fullscreen") ?? blockNativeFullscreen
        fullscreenWidth = try t.windowWidth("fullscreen-width") ?? fullscreenWidth
        loneWindowWidth = try t.windowWidth("lone-window-width")
        scrolling = try t.table("scrolling").map(Scrolling.init) ?? scrolling
        gaps = try t.table("gaps").map { try gaps.applying(GapsPatch($0)) } ?? gaps
        if let displayTable = try t.table("display") {
            for pattern in displayTable.keys {
                displays.append(try DisplayOverride(pattern, displayTable.table(pattern)!))
            }
        }
        borders = try t.table("borders").map(Borders.init) ?? borders
        focusFollowsMouse = try t.table("focus-follows-mouse").map(FocusFollowsMouse.init) ?? focusFollowsMouse
        swipe = try t.table("swipe").map(Swipe.init) ?? swipe
        animations = try t.table("animations").map(Animations.init) ?? animations
        drag = try t.table("drag").map(Drag.init) ?? drag
        modifiers = try t.table("modifiers").map(ModifierSides.init) ?? modifiers
        hooks = try t.table("hooks").map(Hooks.init) ?? hooks
        rules = try t.tables("rules")?.map(WindowRule.init) ?? []
        bindings = try t.table("bindings").map { try Bindings($0, mod: modifiers.mod) } ?? bindings
        try t.done()
    }
}

/// A workspace's tiling settings: a `[workspace.N]` table with omitted keys taken from the top-level settings,
/// or a `[workspace.N.display.<pattern>]` table with omitted keys taken from its workspace's.
public struct WorkspaceSettings: Equatable {
    public var tiling: Bool
    /// `fullscreen-width` from this table or the workspace's it inherits from; nil leaves it to the display's or
    /// the top-level value. See `Config.layout(forWorkspace:on:)`.
    public var fullscreenWidth: Double?
    /// A lone window's share from this table or its workspace, before display and top-level resolution.
    public var loneWindowWidth: Double?
    /// `[workspace.N.display.<pattern>]`: the settings that replace these on the displays a pattern matches,
    /// in file order.
    public var displays: [WorkspaceOnDisplay] = []

    public init(tiling: Bool) {
        self.tiling = tiling
    }

    /// Display tables are read only in a workspace's own table, not nested in one another.
    init(_ t: Table, base: WorkspaceSettings, readsDisplays: Bool = true) throws {
        self = base
        displays = []
        tiling = try t.bool("tiling") ?? tiling
        fullscreenWidth = try t.windowWidth("fullscreen-width") ?? fullscreenWidth
        loneWindowWidth = try t.windowWidth("lone-window-width") ?? loneWindowWidth
        if readsDisplays, let displayTable = try t.table("display") {
            for pattern in displayTable.keys {
                guard !pattern.isEmpty else { throw ConfigError(path: displayTable.path, "a display pattern can't be empty") }
                let settings = try WorkspaceSettings(displayTable.table(pattern)!, base: self, readsDisplays: false)
                displays.append(WorkspaceOnDisplay(pattern: MonitorPattern(pattern), settings: settings))
            }
        }
        try t.done()
    }
}

/// One `[workspace.N.display.<pattern>]` table.
public struct WorkspaceOnDisplay: Equatable {
    public var pattern: MonitorPattern
    public var settings: WorkspaceSettings
}

/// Everything the config says of one workspace on one display, with every level of the config resolved: the
/// workspace's own tables, the display's, and the top-level values.
public struct WorkspaceLayout: Equatable {
    /// Whether the workspace is tiled at all.
    public var tiling: Bool
    /// The share of the width a fullscreen window takes.
    public var fullscreenWidth: Double
    /// The share a lone window takes.
    public var loneWindowWidth: Double
    /// A new column's width, as a share.
    public var columnWidth: Double
    /// The widths `switch-preset-column-width` steps through, narrowest first.
    public var presetColumnWidths: [Double]
    /// When focusing a column centres it.
    public var centerFocusedColumn: CenterFocusedColumn = .never
}

extension Config {
    /// The resolved layout of the workspace with this number, or of an unnumbered one, on `monitor`. The one
    /// question to ask of the config about a workspace; the functions below are the levels it resolves, and
    /// are not for use outside the config.
    public func layout(forWorkspace number: WorkspaceNumber?, on monitor: Monitor? = nil) -> WorkspaceLayout {
        WorkspaceLayout(tiling: settings(forWorkspace: number, on: monitor).tiling,
                        fullscreenWidth: fullscreenWidth(forWorkspace: number, on: monitor),
                        loneWindowWidth: loneWindowWidth(forWorkspace: number, on: monitor),
                        columnWidth: columnWidth(on: monitor), presetColumnWidths: presetColumnWidths(on: monitor),
                        centerFocusedColumn: scrolling.centerFocusedColumn)
    }

    /// A new column's width on `monitor`: the most specific matching `[display.<pattern>.scrolling]`'s, else
    /// `[scrolling]`'s.
    private func columnWidth(on monitor: Monitor?) -> Double {
        guard let monitor else { return scrolling.columnWidth }
        return overrides(for: monitor).last { $0.scrolling.columnWidth != nil }?.scrolling.columnWidth
            ?? scrolling.columnWidth
    }

    /// The preset widths on `monitor`, resolved as `columnWidth(on:)`.
    private func presetColumnWidths(on monitor: Monitor?) -> [Double] {
        guard let monitor else { return scrolling.presetColumnWidths }
        return overrides(for: monitor).last { $0.scrolling.presetColumnWidths != nil }?.scrolling.presetColumnWidths
            ?? scrolling.presetColumnWidths
    }

    /// The settings of the workspace with this number, the top-level ones for an unnumbered workspace. On
    /// `monitor`, the workspace's most specific matching display table replaces them, the last of equals winning.
    func settings(forWorkspace number: WorkspaceNumber?, on monitor: Monitor? = nil) -> WorkspaceSettings {
        let settings = number.flatMap { workspaceLayouts[$0] } ?? WorkspaceSettings(tiling: defaultTiling)
        guard let monitor else { return settings }
        var best: WorkspaceOnDisplay?
        for display in settings.displays where display.pattern.matches(monitor)
            && display.pattern.specificity >= best?.pattern.specificity ?? .min {
            best = display
        }
        return best?.settings ?? settings
    }

    /// The share of the width a fullscreen window takes on the workspace with this number on
    /// `monitor`: the workspace's own tables' value, else the most specific matching `[display.<pattern>]`'s, else
    /// the top-level `fullscreen-width`.
    private func fullscreenWidth(forWorkspace number: WorkspaceNumber?, on monitor: Monitor? = nil) -> Double {
        if let width = settings(forWorkspace: number, on: monitor).fullscreenWidth { return width }
        guard let monitor else { return fullscreenWidth }
        return overrides(for: monitor).last { $0.fullscreenWidth != nil }?.fullscreenWidth ?? fullscreenWidth
    }

    /// Resolve the lone-window share independently, falling back only after every level has been checked.
    private func loneWindowWidth(forWorkspace number: WorkspaceNumber?, on monitor: Monitor? = nil) -> Double {
        if let width = settings(forWorkspace: number, on: monitor).loneWindowWidth { return width }
        if let monitor, let width = overrides(for: monitor).last(where: { $0.loneWindowWidth != nil })?.loneWindowWidth {
            return width
        }
        return loneWindowWidth ?? fullscreenWidth(forWorkspace: number, on: monitor)
    }
}

extension Table {
    /// Window widths share the same range at every level of the config.
    func windowWidth(_ key: String) throws -> Double? {
        guard let width = try double(key) else { return nil }
        guard (0.1...1).contains(width) else { throw ConfigError(path: path(key), "must be 0.1 to 1") }
        return width
    }
}

/// `[scrolling] center-focused-column`: when focusing a column centres it, as niri's option of the same name.
public enum CenterFocusedColumn: String, CaseIterable, Sendable {
    /// Scroll just enough to show the column whole.
    case never
    /// Always centre the focused column, even the first or last, leaving the display's edge empty.
    case always
    /// Centre a column that doesn't fit on the display beside its neighbour on the side focus came from, past the
    /// ends of the strip too, as niri does.
    case onOverflow = "on-overflow"
    /// As `on-overflow`, but the strip doesn't scroll past either end.
    case onOverflowStopAtEnds = "on-overflow-stop-at-ends"
}

/// `[scrolling]`: the strip's columns.
public struct Scrolling: Equatable {
    /// A new column's width, as a share of the display's width inside the outer gaps. niri's default is half.
    public var columnWidth = 0.5
    /// The widths `switch-preset-column-width` steps through, as shares, sorted narrowest first. niri's default
    /// thirds.
    public var presetColumnWidths = [0.33333, 0.5, 0.66667]
    public var centerFocusedColumn = CenterFocusedColumn.never

    public init() {}

    init(_ t: Table) throws {
        columnWidth = try t.windowWidth("column-width") ?? columnWidth
        presetColumnWidths = try t.presetColumnWidths() ?? presetColumnWidths
        centerFocusedColumn = try t.choice("center-focused-column") ?? centerFocusedColumn
        try t.done()
    }
}

/// `[display.<pattern>.scrolling]`: the column widths on the displays a pattern matches, nil for the
/// top-level `[scrolling]` value.
public struct ScrollingPatch: Equatable {
    public var columnWidth: Double?
    public var presetColumnWidths: [Double]?

    public init() {}

    init(_ t: Table) throws {
        columnWidth = try t.windowWidth("column-width")
        presetColumnWidths = try t.presetColumnWidths()
        try t.done()
    }
}

extension Table {
    /// `preset-column-widths`, sorted narrowest first.
    func presetColumnWidths() throws -> [Double]? {
        guard let presets: [Double] = try doubles("preset-column-widths") else { return nil }
        guard !presets.isEmpty else { throw ConfigError(path: path("preset-column-widths"), "needs at least one width") }
        guard presets.allSatisfy({ (0.1...1).contains($0) }) else {
            throw ConfigError(path: path("preset-column-widths"), "every width must be 0.1 to 1")
        }
        return presets.sorted()
    }
}

/// Below the target, or above it as a ring that never covers content or takes clicks.
public enum BorderOrder: String, CaseIterable {
    case below, above
}

public struct Borders: Equatable {
    public var enabled = true
    public var width = 4.0
    public var activeColor = try! Color(hex: "#e1e3e4")
    public var inactiveColor = try! Color(hex: "#494d64")
    public var order = BorderOrder.below
    /// Bundle IDs whose windows get no border.
    public var excludeApps: [String] = []
    public var rules: [BorderRule] = []

    public init() {}

    init(_ t: Table) throws {
        enabled = try t.bool("enabled") ?? enabled
        width = try t.double("width") ?? width
        guard width.isFinite, width >= 0 else { throw ConfigError(path: t.path("width"), "must be a finite number, 0 or more") }
        activeColor = try t.color("active-color") ?? activeColor
        inactiveColor = try t.color("inactive-color") ?? inactiveColor
        order = try t.choice("order") ?? order
        excludeApps = try t.strings("exclude-apps") ?? excludeApps
        rules = try t.tables("rules")?.map(BorderRule.init) ?? []
        try t.done()
    }

    /// Global disable and app exclusions veto even an explicit per-window enable.
    public func decorates(bundleID: String?, appName: String?, title: String, kind: WindowKind?, identifier: String?) -> Bool {
        guard enabled, decorates(bundleID: bundleID) else { return false }
        return rules.last { $0.match.matches(appId: bundleID, appName: appName, title: title, kind: kind,
                                             windowIdentifier: identifier) }?.enabled ?? true
    }

    /// Whether windows of the app with this bundle ID get a border.
    public func decorates(bundleID: String?) -> Bool {
        !(bundleID.map(excludeApps.contains) ?? false)
    }
}

/// `follow-app-activation = true`, or a table for apps not to follow.
public struct FollowAppActivation: Equatable {
    public var enabled = true
    /// Bundle IDs whose activation is not followed, such as a menu bar app whose popover counts as a window.
    public var excludeApps: [String] = []

    public init() {}

    init(_ t: Table) throws {
        enabled = try t.bool("enabled") ?? enabled
        excludeApps = try t.strings("exclude-apps") ?? excludeApps
        try t.done()
    }

    /// `key` in `parent` as written, `true`, `false` or a table; nil when it is absent.
    init?(_ parent: Table, _ key: String) throws {
        if parent.isTable(key) {
            try self.init(parent.table(key)!)
        } else if let enabled = try parent.bool(key) {
            self.init()
            self.enabled = enabled
        } else {
            return nil
        }
    }

    /// Whether activating the app with this bundle ID switches to its Space.
    public func follows(bundleID: String?) -> Bool {
        !(bundleID.map(excludeApps.contains) ?? false)
    }
}

public struct FocusFollowsMouse: Equatable {
    public var enabled = false
    /// How long the pointer must rest on a window before it takes focus.
    public var delayMs = 100

    public init() {}

    init(_ t: Table) throws {
        enabled = try t.bool("enabled") ?? enabled
        delayMs = try t.int("delay-ms") ?? delayMs
        guard delayMs >= 0 else { throw ConfigError(path: t.path("delay-ms"), "must be 0 or more") }
        try t.done()
    }
}

/// `[swipe]`: the trackpad swipe that switches Spaces (three fingers, or four if macOS is set so) also moves focus
/// to the next column of a tiled workspace. macOS gets the whole swipe, so a full swipe also switches Space.
public struct Swipe: Equatable {
    public var enabled = false

    public init() {}

    init(_ t: Table) throws {
        enabled = try t.bool("enabled") ?? enabled
        try t.done()
    }
}

/// `[animations]`: windows glide to their tiles instead of jumping. Off while macOS's Reduce Motion is on.
/// How a window's size changes while it glides to its tile.
public enum ResizeAnimation: String, CaseIterable {
    /// The size is set once, at the start, and only the position glides: smooth in every app.
    case instant
    /// The size glides with the position, one new size a frame: smooth only in apps that redraw that fast.
    case glide
}

/// `[animations] workspace-switch`: what a switch between two workspaces on a display looks like.
public enum WorkspaceSwitchAnimation: String, CaseIterable {
    /// The Space changes at once.
    case instant
    /// The workspace being left slides out and the one arriving slides in, vertically, as in niri. Needs Screen
    /// Recording.
    case slide
}

public struct Animations: Equatable {
    public var enabled = true
    /// Roughly how long a window takes to reach its tile. 0 jumps, as with animations off.
    public var durationMs = 200
    public var workspaceSwitchDurationMs = 350
    public var resize = ResizeAnimation.instant
    public var workspaceSwitch = WorkspaceSwitchAnimation.instant

    public init() {}

    init(_ t: Table) throws {
        enabled = try t.bool("enabled") ?? enabled
        durationMs = try t.int("duration-ms") ?? durationMs
        guard (0...1000).contains(durationMs) else { throw ConfigError(path: t.path("duration-ms"), "must be 0 to 1000") }
        resize = try t.choice("resize") ?? resize
        workspaceSwitch = try t.choice("workspace-switch") ?? workspaceSwitch
        workspaceSwitchDurationMs = try t.int("workspace-switch-duration-ms") ?? workspaceSwitchDurationMs
        guard (1...1000).contains(workspaceSwitchDurationMs) else {
            throw ConfigError(path: t.path("workspace-switch-duration-ms"), "must be 1 to 1000")
        }
        try t.done()
    }
}

/// `[drag]`: dragging a tiled window with the mouse.
public struct Drag: Equatable {
    /// Outline the tile a dragged window came from and the one it will swap with.
    public var placeholders = true

    public init() {}

    init(_ t: Table) throws {
        placeholders = try t.bool("placeholders") ?? placeholders
        try t.done()
    }
}

/// Which of a modifier's two keys bindings answer to.
public enum ModifierSide: String, CaseIterable {
    case both, left, right
}

/// `[modifiers]`: `mod`, the modifiers a binding's `mod` stands for, and which side's key counts for each modifier.
/// A modifier limited to one side is only a binding's modifier from that side's key; the other key types as usual,
/// so right Option can still make special characters while left Option drives scuttle.
public struct ModifierSides: Equatable {
    public var mod: KeyCombo.Modifiers = .alt
    public var alt = ModifierSide.both
    public var ctrl = ModifierSide.both
    public var cmd = ModifierSide.both
    public var shift = ModifierSide.both

    public init() {}

    init(_ t: Table) throws {
        if let value = try t.string("mod") {
            do {
                mod = try KeyCombo.modifiers(named: value)
            } catch {
                throw ConfigError(path: t.path("mod"), error.message)
            }
        }
        alt = try t.choice("alt") ?? alt
        ctrl = try t.choice("ctrl") ?? ctrl
        cmd = try t.choice("cmd") ?? cmd
        shift = try t.choice("shift") ?? shift
        try t.done()
    }
}

/// `[hooks]`: scuttle commands run on events. Each is a command or a list of them, empty by default.
public struct Hooks: Equatable {
    /// Once, after scuttle has first read the windows and displays.
    public var startup: [ParsedCommand] = []
    /// When scuttle starts switching a display to a workspace, or a switch in flight gets a new target.
    public var workspaceChanging: [ParsedCommand] = []
    /// When a display's current workspace changes, by scuttle or natively, and when a scuttle switch gives up.
    public var workspaceChanged: [ParsedCommand] = []
    /// When the focused window changes.
    public var focusChanged: [ParsedCommand] = []
    /// When a display connects or disconnects.
    public var displayChanged: [ParsedCommand] = []

    public init() {}

    init(_ t: Table) throws {
        startup = try t.commands("startup", allowEmpty: true) ?? startup
        workspaceChanging = try t.commands("workspace-changing", allowEmpty: true) ?? workspaceChanging
        workspaceChanged = try t.commands("workspace-changed", allowEmpty: true) ?? workspaceChanged
        focusChanged = try t.commands("focus-changed", allowEmpty: true) ?? focusChanged
        displayChanged = try t.commands("display-changed", allowEmpty: true) ?? displayChanged
        try t.done()
    }
}
