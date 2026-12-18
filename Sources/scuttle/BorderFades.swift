import Foundation
import ScuttleIDs

/// Which windows are on screen but too transparent to see, so that they have no border meanwhile.
///
/// An app can show a window it draws at no opacity at all, and AppKit fades a window out for a quarter of a second
/// when it is ordered out, telling the window server it is hidden only at the end: either way a border around it is
/// a ring with nothing inside. The window server sends no event when a window's opacity changes, so the borders'
/// owner reads it a few times a second for the windows it has ringed, and for those it left bare, and tells this.
struct BorderFades {
    /// A window drawn fainter than this counts as not there. A window fading out passes it in under 100 ms.
    static let threshold = 0.1
    /// How often opacities are read, in seconds. One read for every window took 30 µs.
    static let interval = 1.0 / 30

    /// The windows too transparent to see, as last read.
    private(set) var faded: Set<WindowID> = []

    func isFaded(_ id: WindowID) -> Bool { faded.contains(id) }

    /// Takes in a reading of `windows`' opacities and says which of them it was news for: those that faded, and
    /// those that came back. A window with no reading is gone, and is forgotten.
    mutating func note(_ alphas: [WindowID: Double], of windows: some Sequence<WindowID>) -> (faded: [WindowID], back: [WindowID]) {
        var changes = (faded: [WindowID](), back: [WindowID]())
        for id in windows {
            guard let alpha = alphas[id] else {
                faded.remove(id)
                continue
            }
            if alpha < Self.threshold {
                if faded.insert(id).inserted { changes.faded.append(id) }
            } else if faded.remove(id) != nil {
                changes.back.append(id)
            }
        }
        return changes
    }

    /// A window that is no longer shown, or gone, is nothing to watch.
    mutating func forget(_ id: WindowID) { faded.remove(id) }
}
