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

/// The file an environment variable names, emptied and open for writing: where a `SCUTTLE_*_LOG` trace goes.
/// Nil when the variable is not set.
func traceFile(_ variable: String) -> FileHandle? {
    guard let path = ProcessInfo.processInfo.environment[variable] else { return nil }
    FileManager.default.createFile(atPath: path, contents: nil)
    return FileHandle(forWritingAtPath: path)
}
