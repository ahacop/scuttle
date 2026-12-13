// Drives scuttle through its socket while sampling where the window server has the animtest windows.
// Writes events.csv (`time,command`) and trace.csv (`time,label,x,y,width,height,id`), times in CACurrentMediaTime
// seconds, the clock animtest logs its draws on.
// Also samples scuttle's own windows (its borders' edge pieces) as label `border`, each under its window id, to measure
// how far borders are from their windows.
// Usage: animbench <out dir> <scenario file>. A scenario line is a scuttle command, `sleep <seconds>`, or one of
//   open <label> <#rrggbb>                   starts another animtest window (ANIMTEST names the binary), recorded too
//   close <label>                            ends that window's app, so its neighbours close the gap; not for a
//                                            window that shares its app with others (the `shared` profile's A, B, C)
//   drag <label> <left|right|title> <dx> [s] presses the mouse on the window's left or right edge, or its title
//                                            bar, moves it dx points over s seconds (default 0.4) and lets go: an
//                                            edge is a column resize, the title bar onto another column a swap.
//                                            The release is its own event, `drop <label>`, since what scuttle
//                                            animates comes after it; before it the app follows the mouse itself.
//   activate <label>                         has that window's app activate itself, as Cmd-Tab or a Dock click
//                                            does, wherever its window is: on another workspace or in macOS full
//                                            screen on a Space of its own
// Also writes intruders.csv (`id,owner,name,layer,x,y,width,height,first,last,at_start`): every window that was on
// screen during the run and is neither a test window, scuttle's nor the desktop's own (the menu bar, the Dock).
// The workspaces a run uses are empty, so such a window is something that came up over the recording: a
// permission prompt, an alert, another app's window. valid.py reads it and refuses to count the run.
// ANIM_IGNORE_WINDOWS=<owner>,<owner> names apps whose windows are let be.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else { FileHandle.standardError.write("usage: animbench <out dir> <scenario>\n".data(using: .utf8)!); exit(64) }
let outDir = URL(fileURLWithPath: args[1])
let scenario = try! String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    .filter { !$0.isEmpty && !$0.hasPrefix("#") }

/// The animtest windows on screen, by window id, with their labels from the title.
func testWindows() -> [CGWindowID: String] {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    var found: [CGWindowID: String] = [:]
    for w in info {
        guard (w[kCGWindowOwnerName as String] as? String) == "animtest", (w[kCGWindowLayer as String] as? Int) == 0,
              let id = w[kCGWindowNumber as String] as? CGWindowID else { continue }
        let title = w[kCGWindowName as String] as? String ?? ""
        found[id] = title.replacingOccurrences(of: "animtest ", with: "")
    }
    return found
}

/// Sends one command to scuttle's socket and returns the reply.
func send(_ command: String) -> String {
    let path = (ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp/") + "scuttle.sock"
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return "error: socket" }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        let bytes = Array(path.utf8.prefix(buf.count - 1))
        buf.copyBytes(from: bytes + [0])
    }
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard ok == 0 else { return "error: connect" }
    let data = Array((command + "\n").utf8)
    _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    shutdown(fd, SHUT_WR)
    var reply = [UInt8](), chunk = [UInt8](repeating: 0, count: 4096)
    while true { let n = read(fd, &chunk, chunk.count); if n <= 0 { break }; reply += chunk[0..<n] }
    return String(decoding: reply, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Where the window server has a window now, in global top-left points, and whose it is.
func bounds(of label: String) -> (frame: CGRect, pid: pid_t)? {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in info {
        guard (w[kCGWindowOwnerName as String] as? String) == "animtest", (w[kCGWindowLayer as String] as? Int) == 0,
              (w[kCGWindowName as String] as? String) == "animtest \(label)",
              let b = w[kCGWindowBounds as String] as? [String: Double], let pid = w[kCGWindowOwnerPID as String] as? pid_t else { continue }
        return (CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), pid)
    }
    return nil
}

func mouse(_ type: CGEventType, at point: CGPoint) {
    CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}

var windows = testWindows()
guard !windows.isEmpty else { print("no animtest windows on screen"); exit(1) }
var opened: [Process] = []

// The screen's size in points and its pixels per point, for reading the recording against the trace.
if let screen = NSScreen.main {
    let meta = "{\"width\": \(screen.frame.width), \"height\": \(screen.frame.height), \"scale\": \(screen.backingScaleFactor)}\n"
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    try? meta.write(to: outDir.appending(path: "screen.json"), atomically: true, encoding: .utf8)
}

/// A window over the recording that is none of the run's own. Small ones are menu bar items and the like.
struct Intruder { var owner: String, name: String, layer: Int, bounds: CGRect, first: Double, last: Double, atStart: Bool }
var intruders: [CGWindowID: Intruder] = [:]
let ours: Set<String> = Set(["animtest", "animbench", "scuttle", "Dock", "Window Server"]
    + (ProcessInfo.processInfo.environment["ANIM_IGNORE_WINDOWS"] ?? "").split(separator: ",").map(String.init))
/// The displays' frames. scuttle keeps the windows of columns scrolled away, and of other workspaces while it moves
/// them, beyond the displays' edges, where macOS still lists them as on screen: only a window with a good part of
/// it on a display is over the recording.
let displays: [CGRect] = {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
    CGGetActiveDisplayList(16, &ids, &count)
    return ids.prefix(Int(count)).map(CGDisplayBounds)
}()
func visible(_ bounds: CGRect) -> Bool {
    displays.contains { let part = $0.intersection(bounds); return part.width >= 100 && part.height >= 50 }
}
func intruder(_ w: [String: Any]) -> (CGWindowID, Intruder)? {
    guard let id = w[kCGWindowNumber as String] as? CGWindowID, let layer = w[kCGWindowLayer as String] as? Int, layer >= 0,
          let owner = w[kCGWindowOwnerName as String] as? String, !ours.contains(owner),
          let b = w[kCGWindowBounds as String] as? [String: Double], b["Width"]! >= 200, b["Height"]! >= 80,
          (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
          visible(CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)) else { return nil }
    let t = CACurrentMediaTime()
    return (id, Intruder(owner: owner, name: w[kCGWindowName as String] as? String ?? "", layer: layer,
                         bounds: CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), first: t, last: t, atStart: false))
}
for w in CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [] {
    if let (id, found) = intruder(w) { var found = found; found.atStart = true; intruders[id] = found }
}

var trace = "time,label,x,y,width,height,id\n"
var events = "time,command,reply\n"
let lock = NSLock()
var sampling = true

// Samples every 4 ms on a background thread; an unchanged frame is still recorded, so stalls show.
let sampler = Thread {
    while lock.withLock({ sampling }) {
        let t = CACurrentMediaTime()
        let known = lock.withLock { windows }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var rows = ""
        for w in info {
            if let (id, found) = intruder(w) {
                lock.withLock { if intruders[id] == nil { intruders[id] = found } else { intruders[id]!.last = t } }
                continue
            }
            guard let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let b = w[kCGWindowBounds as String] as? [String: Double] else { continue }
            guard let label = known[id] ?? ((w[kCGWindowOwnerName as String] as? String) == "scuttle" ? "border" : nil) else { continue }
            rows += "\(t),\(label),\(b["X"]!),\(b["Y"]!),\(b["Width"]!),\(b["Height"]!),\(id)\n"
        }
        lock.withLock { trace += rows }
        usleep(4000)
    }
}
sampler.start()
usleep(300_000)

for line in scenario {
    if line.hasPrefix("sleep ") {
        usleep(useconds_t((Double(line.dropFirst(6)) ?? 0) * 1_000_000))
        continue
    }
    if line.hasPrefix("open ") {
        let parts = line.split(separator: " ").map(String.init)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ANIMTEST"] ?? "animtest")
        process.arguments = [parts[1], parts[2], outDir.appending(path: "draw-\(parts[1]).log").path]
        let t = CACurrentMediaTime()
        try? process.run()
        opened.append(process)
        lock.withLock { events += "\(t),\(line),started\n" }
        // Picks the new window up as soon as the window server lists it.
        DispatchQueue.global().async {
            for _ in 0..<500 {
                if let id = testWindows().first(where: { $0.value == parts[1] })?.key {
                    lock.withLock { windows[id] = parts[1] }
                    return
                }
                usleep(2000)
            }
        }
        continue
    }
    if line.hasPrefix("close ") {
        let label = String(line.dropFirst(6))
        let t = CACurrentMediaTime()
        var reply = "no such window"
        if let pid = bounds(of: label)?.pid {
            let shared = ["A", "B", "C", "D"].contains { $0 != label && bounds(of: $0)?.pid == pid }
            reply = shared ? "shares its app" : "closed"
            if !shared { kill(pid, SIGTERM) }
        }
        lock.withLock { events += "\(t),\(line),\(reply)\n" }
        continue
    }
    if line.hasPrefix("activate ") {
        let label = String(line.dropFirst(9))
        // On any Space: a window in full screen, or on another workspace, is not on screen.
        let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        let pid = info.first { ($0[kCGWindowOwnerName as String] as? String) == "animtest" && ($0[kCGWindowName as String] as? String) == "animtest \(label)" }
            .flatMap { $0[kCGWindowOwnerPID as String] as? pid_t }
        let t = CACurrentMediaTime()
        if let pid { kill(pid, SIGUSR1) }
        lock.withLock { events += "\(t),\(line),\(pid == nil ? "no such window" : "asked")\n" }
        continue
    }
    if line.hasPrefix("drag ") {
        let parts = line.split(separator: " ").map(String.init)
        guard parts.count >= 4, let dx = Double(parts[3]), let frame = bounds(of: parts[1])?.frame else {
            lock.withLock { events += "\(CACurrentMediaTime()),\(line),no such window\n" }
            continue
        }
        let seconds = parts.count > 4 ? Double(parts[4]) ?? 0.4 : 0.4
        // Just inside an edge is still its resize zone; the title bar is taken clear of its buttons.
        let from: CGPoint = switch parts[2] {
        case "left": CGPoint(x: frame.minX + 1, y: frame.midY)
        case "right": CGPoint(x: frame.maxX - 1, y: frame.midY)
        default: CGPoint(x: frame.midX, y: frame.minY + 14)
        }
        mouse(.mouseMoved, at: from)
        usleep(100_000)
        lock.withLock { events += "\(CACurrentMediaTime()),\(line),pressed\n" }
        mouse(.leftMouseDown, at: from)
        usleep(50_000)
        let steps = max(2, Int(seconds * 120))
        for k in 1...steps {
            let u = Double(k) / Double(steps), e = 3 * u * u - 2 * u * u * u
            mouse(.leftMouseDragged, at: CGPoint(x: from.x + dx * e, y: from.y))
            usleep(useconds_t(seconds / Double(steps) * 1_000_000))
        }
        usleep(150_000)
        lock.withLock { events += "\(CACurrentMediaTime()),drop \(parts[1]),released\n" }
        mouse(.leftMouseUp, at: CGPoint(x: from.x + dx, y: from.y))
        continue
    }
    let t = CACurrentMediaTime()
    let reply = send(line).replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ")
    lock.withLock { events += "\(t),\(line),\(reply)\n" }
}
usleep(300_000)
lock.withLock { sampling = false }
usleep(50_000)
opened.forEach { $0.terminate() }
try! FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
try! trace.write(to: outDir.appending(path: "trace.csv"), atomically: true, encoding: .utf8)
try! events.write(to: outDir.appending(path: "events.csv"), atomically: true, encoding: .utf8)
var found = "id,owner,name,layer,x,y,width,height,first,last,at_start\n"
for (id, w) in intruders.sorted(by: { $0.value.first < $1.value.first }) {
    let clean = { (text: String) in text.replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: "\n", with: " ") }
    found += "\(id),\(clean(w.owner)),\(clean(w.name)),\(w.layer),\(w.bounds.minX),\(w.bounds.minY),\(w.bounds.width),\(w.bounds.height),\(w.first),\(w.last),\(w.atStart)\n"
}
try! found.write(to: outDir.appending(path: "intruders.csv"), atomically: true, encoding: .utf8)
print("\(windows.count) windows, \(scenario.count) steps -> \(outDir.path)")
