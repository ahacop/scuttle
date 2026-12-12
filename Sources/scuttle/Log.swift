import Foundation

// What scuttle writes to its log, which is its standard output, and the trace files scripts/anim reads.

/// The time of day to the millisecond, to prefix log lines whose timing matters.
func stamp(_ date: Date = Date()) -> String {
    stampFormat.string(from: date)
}

/// Made once: a formatter costs more to build than the line it stamps. DateFormatter is safe to share.
private let stampFormat: DateFormatter = {
    let format = DateFormatter()
    format.dateFormat = "HH:mm:ss.SSS"
    return format
}()

/// Writes a stamped line to the log now, so it is in the file when something goes wrong just after.
func log(_ message: String) {
    print("\(stamp()) \(message)")
    fflush(stdout)
}

/// A stamped line on standard error, where what went wrong goes when its timing matters.
func warn(_ message: String) {
    fputs("\(stamp()) \(message)\n", stderr)
}

/// A `SCUTTLE_*_LOG` trace for scripts/anim: lines appended to the file an environment variable names, emptied when
/// the trace is made. There is none when the variable is not set, so callers make their lines only for a trace that
/// is on. Written from any thread.
final class Trace: @unchecked Sendable {
    private let file: FileHandle
    private let lock = NSLock()

    init?(_ variable: String) {
        guard let path = ProcessInfo.processInfo.environment[variable] else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let file = FileHandle(forWritingAtPath: path) else { return nil }
        self.file = file
    }

    /// Appends `lines`, each ending in a newline already.
    func write(_ lines: String) {
        let data = Data(lines.utf8)
        lock.withLock { file.write(data) }
    }
}
