import CoreGraphics

extension Layout {
    /// The layout with floating windows in front of every tile, at their frames, so `raises` puts each one back
    /// above a tile that came up over it. Floating windows keep their on-screen order among themselves
    /// (`current`, front to back): the user stacked them, so nothing is raised to change it.
    public func stacking(floating: [WindowID: CGRect], current: [WindowID]) -> Layout {
        guard !floating.isEmpty else { return self }
        let position = current.positions()
        let floats = floating.keys.filter { frames[$0] == nil }
            .sorted { (position[$0] ?? .max, $0.rawValue) < (position[$1] ?? .max, $1.rawValue) }
        var layout = self
        for id in floats { layout.frames[id] = floating[id] }
        layout.order = floats + order
        return layout
    }

    /// Windows to raise, back to front, so overlapping windows (a fullscreen window and the columns behind it)
    /// stack as `order` says wherever that shows. `current` is the on-screen order, front to back. Empty when it already agrees;
    /// plain tiles never overlap.
    ///
    /// Each raise briefly puts that window on top, and makes it its app's key window, before the ones meant to
    /// be in front of it are raised again: a visible flash. So raising is kept to the fewest windows from the
    /// front, only the order of two windows whose overlap shows somewhere counts (where windows above both
    /// cover it, either may be on top). Once every foreground window is above its overlapping neighbours,
    /// nothing is raised just to fix which background window peeks out at an edge. Disjoint tiles can each be
    /// foreground; of windows covering each other only the front one is.
    public func raises(current: [WindowID]) -> [WindowID] {
        guard hasOverlaps else { return [] }
        return raisesAmongOverlaps(current: current)
    }

    /// Whether any two windows overlap. With none, no stacking is wrong and `raises` needs no current order,
    /// which costs its caller a question to the window server.
    public var hasOverlaps: Bool {
        order.indices.contains { i in order[(i + 1)...].contains { overlaps(order[i], $0) } }
    }

    private func raisesAmongOverlaps(current: [WindowID]) -> [WindowID] {
        let stack = order.filter { id in
            frames.keys.contains { $0 != id && overlaps($0, id) }
        }
        // A window is foreground only if no earlier window in the desired order overlaps it.
        let foreground = stack.indices.filter { i in
            !stack[..<i].contains { overlaps($0, stack[i]) }
        }
        if foreground.allSatisfy({ i in
            current.first { stack.contains($0) && overlaps($0, stack[i]) } == stack[i]
        }) { return [] }
        let position = current.positions()
        // Raising the first `n` of the stack, back to front, puts them on top in order; the rest keep their
        // current order, which must already be right. With n = stack.count there is no rest, so one n fits.
        let n = (0...stack.count).first { n in
            let rest = n..<stack.count
            return rest.allSatisfy { i in
                rest.allSatisfy { j in
                    guard i < j, showsOrder(stack, i, j) else { return true }
                    guard let above = position[stack[i]], let below = position[stack[j]] else { return false }
                    return above < below
                }
            }
        }!
        return Array(stack.prefix(n).reversed())
    }

    private func overlaps(_ a: WindowID, _ b: WindowID) -> Bool {
        !frames[a]!.intersection(frames[b]!).isEmpty
    }

    /// Whether it shows which of `stack[i]` and `stack[j]` (i < j) is on top: part of their overlap is not
    /// covered by the windows meant to be above both.
    private func showsOrder(_ stack: [WindowID], _ i: Int, _ j: Int) -> Bool {
        let shared = frames[stack[i]]!.intersection(frames[stack[j]]!)
        guard !shared.isEmpty else { return false }
        let above = stack[..<i].map { frames[$0]! }
        return !above.reduce([shared]) { rest, cover in rest.flatMap { $0.subtracting(cover) } }.isEmpty
    }
}

extension CGRect {
    /// The parts of this rect outside `other`, as up to four rects.
    func subtracting(_ other: CGRect) -> [CGRect] {
        let cut = intersection(other)
        guard !cut.isEmpty else { return [self] }
        var parts: [CGRect] = []
        if cut.minY > minY { parts.append(CGRect(x: minX, y: minY, width: width, height: cut.minY - minY)) }
        if cut.maxY < maxY { parts.append(CGRect(x: minX, y: cut.maxY, width: width, height: maxY - cut.maxY)) }
        if cut.minX > minX { parts.append(CGRect(x: minX, y: cut.minY, width: cut.minX - minX, height: cut.height)) }
        if cut.maxX < maxX { parts.append(CGRect(x: cut.maxX, y: cut.minY, width: maxX - cut.maxX, height: cut.height)) }
        return parts
    }
}

extension Sequence where Element: Hashable {
    /// Where each element comes in the sequence, the first place for one that repeats.
    public func positions() -> [Element: Int] {
        Dictionary(enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }
}
