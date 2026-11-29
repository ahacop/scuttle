import AppKit
import ScuttleLayout
import ScuttlePrivate

// `debug-state`: the coordinator's view of the world as JSON, for the fuzzer (scripts/fuzz.py) and bug
// reports. Frames are [x, y, width, height] in global coordinates, top-left origin. `live-frame` and
// `live-space` are read from WindowServer now; `frame` and `space` are what the model last saw. `hidden` is
// whether the window's app is hidden now.
extension Coordinator {
    func debugState() -> String {
        let displays = AppState.shared.displays
        displays.reconcile()
        let numbers = AppState.shared.numbers.binding
        var hidden: [pid_t: Bool] = [:]
        func isHidden(_ pid: pid_t) -> Bool {
            if let known = hidden[pid] { return known }
            let value = NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
            hidden[pid] = value
            return value
        }
        let state: [String: Any] = [
            "enabled": enabled,
            "focused": focusedWindow?.rawValue ?? 0,
            "displays": displays.displays.map { d in
                ["uuid": d.uuid.rawValue, "current-space": d.currentSpaceID.rawValue, "spaces": d.spaceIDs.map(\.rawValue),
                 "user-spaces": d.desktops.map(\.rawValue),
                 "visible-area": debugFrame(d.visibleArea)] as [String: Any]
            },
            "workspaces": Dictionary(uniqueKeysWithValues: numbers.map { ("\($0.key)", $0.value.rawValue) }),
            "layouts": workspaces.map { key, workspace in
                let layout = workspace.layout()
                return [
                    "display": displays.display(containingSpace: key)?.uuid.rawValue ?? "", "space": key.rawValue,
                    "windows": workspace.windows.map(\.rawValue),
                    "focused": workspace.focused?.rawValue ?? 0,
                    "fullscreen": workspace.fullscreen?.rawValue ?? 0,
                    "expected": Dictionary(uniqueKeysWithValues: layout.frames.map { ("\($0.key)", debugFrame($0.value)) }),
                ] as [String: Any]
            },
            "placements": tracked.compactMap { id, window -> [String: Any]? in
                guard let floating = window.stage.isFloating else { return nil }
                return ["id": id.rawValue, "floating": floating,
                        "display": window.stage.space.flatMap { displays.display(containingSpace: $0)?.uuid.rawValue } ?? "",
                        "space": window.stage.space?.rawValue ?? 0]
            },
            "animating": animatingWindows.sorted().map(\.rawValue),
            "dragging": dragging?.rawValue ?? 0,
            "size-limits": Dictionary(uniqueKeysWithValues: Self.declaredSizeLimits(of: workspaces.values.flatMap(\.windows)).map {
                ("\($0.key)", [$0.value.minimum.width, $0.value.minimum.height, $0.value.maximum.width, $0.value.maximum.height])
            }),
            "minimum-sizes": Dictionary(uniqueKeysWithValues: applier.minimumSizes.map { ("\($0.key)", [$0.value.width, $0.value.height]) }),
            "windows": model.windows.values.sorted { $0.id < $1.id }.map { w in
                let live = windowInfo(w.id)
                return [
                    "id": w.id.rawValue, "pid": w.pid, "app": w.appName ?? "", "bundle-id": w.bundleID ?? "",
                    "window-identifier": windowFacts.facts(for: w)?.identifier.map { $0 as Any } ?? NSNull(),
                    "frame": debugFrame(w.frame), "space": w.spaceID?.rawValue ?? 0, "normal": w.isNormal, "minimized": w.isMinimized,
                    "hidden": isHidden(w.pid),
                    "live-frame": live.exists ? debugFrame(live.frame) : [], "live-space": windowSpace(w.id)?.rawValue ?? 0,
                ] as [String: Any]
            },
        ]
        let data = try! JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}

/// Missing and transient WindowServer frames use the same empty array, never non-JSON floating-point values.
func debugFrame(_ rect: CGRect) -> [CGFloat] {
    guard !rect.isNull, !rect.isInfinite else { return [] }
    let values = [rect.minX, rect.minY, rect.width, rect.height]
    return values.allSatisfy(\.isFinite) ? values : []
}
