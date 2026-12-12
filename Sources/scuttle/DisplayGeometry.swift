import AppKit
import ScuttleConfig
import ScuttleLayout

/// The NSScreen showing a display.
func screen(of id: CGDirectDisplayID) -> NSScreen? {
    let number = NSDeviceDescriptionKey("NSScreenNumber")
    return NSScreen.screens.first { ($0.deviceDescription[number] as? NSNumber)?.uint32Value == id }
}

/// A display's frame minus menu bar and Dock, in CG coordinates (top-left origin at the primary display). The
/// whole `frame` when AppKit has no screen for it yet.
func visibleArea(of id: CGDirectDisplayID, frame: CGRect) -> CGRect {
    guard let primary = NSScreen.screens.first, let screen = screen(of: id) else { return frame }
    let visible = screen.visibleFrame
    return CGRect(x: visible.minX, y: primary.frame.maxY - visible.maxY, width: visible.width, height: visible.height)
}

/// Read on use because the Dock's auto-hide setting can change while scuttle runs.
func dockAutohides() -> Bool {
    dockSetting("autohide") ?? false
}

// What the layout needs from a display: its NSScreen and name, and the config's gaps resolved for it.
extension Display {
    /// The name System Settings shows, such as "Built-in Retina Display".
    var name: String { screen(of: id)?.localizedName ?? "" }
    /// The name, or "display 3" for a display AppKit has no screen for: what logs call it.
    var label: String { name.isEmpty ? "display \(id)" : name }
}

extension DisplayModel {
    /// What `[display.<pattern>]` tables are matched against.
    func monitor(_ display: Display) -> Monitor {
        Monitor(name: display.name, isMain: display.isMain, count: displays.count)
    }
}

extension Workspace.Settings {
    init(_ layout: WorkspaceLayout) {
        self.init(columnWidth: layout.columnWidth, presetColumnWidths: layout.presetColumnWidths,
                  fullscreenWidth: layout.fullscreenWidth, loneWindowWidth: layout.loneWindowWidth,
                  centerFocusedColumn: .init(rawValue: layout.centerFocusedColumn.rawValue) ?? .never)
    }
}

extension ScuttleLayout.Gaps {
    init(_ gaps: ScuttleConfig.Gaps) {
        self.init(inner: CGFloat(gaps.inner),
                  top: CGFloat(gaps.outer.top), bottom: CGFloat(gaps.outer.bottom),
                  left: CGFloat(gaps.outer.left), right: CGFloat(gaps.outer.right))
    }
}

/// Top-left global to AppKit's bottom-left, flipped around the primary screen.
func appKitFrame(_ rect: CGRect, primaryHeight: CGFloat = NSScreen.screens.first?.frame.height ?? 0) -> CGRect {
    CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
}

/// An opaque panel over `area` (top-left global) on every Space, above everything but the cursor, that never
/// takes focus: what the workspace slide and the overview draw in.
func coverPanel(over area: CGRect) -> NSPanel {
    let frame = appKitFrame(area)
    let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .screenSaver
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    panel.isOpaque = true
    panel.hasShadow = false
    panel.animationBehavior = .none
    panel.setFrame(frame, display: false)
    return panel
}
