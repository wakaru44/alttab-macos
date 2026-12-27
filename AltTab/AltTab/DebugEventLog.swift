import Foundation

/// Debug-only event log (07-07): one timestamped line per tracker event, appended to `/tmp/alttab-events.log`
/// on a serial queue. In Release builds `append` does nothing. Lets a real session show when Space changes,
/// scans and admissions happen. With the trace recorder running (08-02), lines go through it: the file is then
/// rendered from the trace stream, in trace order (founder answer 10).
enum DebugEventLog {

    static let url = URL(fileURLWithPath: "/tmp/alttab-events.log")

    #if DEBUG
    private static let queue = DispatchQueue(label: "com.alttab.debug-event-log", qos: .utility)
    /// `ISO8601DateFormatter` is thread-safe (Foundation formatters are, since macOS 10.9); never mutated.
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()
    /// Set by the trace session: free-text lines then join the trace stream instead of the file directly.
    /// Written once on main at launch, before tracking starts; read afterwards from any queue (08-05).
    nonisolated(unsafe) static var sink: ((String) -> Void)?
    #endif

    /// The tracker's event log (Debug): the file or trace stream, plus the unified log, category `tracker`.
    static func tracker(_ line: String) {
        #if DEBUG
        Log.tracker.debug("\(line, privacy: .private)")
        append(line)
        #endif
    }

    /// The switcher's event log (Debug): the file or trace stream, plus the unified log, category `switch`.
    static func switcher(_ line: String) {
        #if DEBUG
        Log.switcher.debug("\(line, privacy: .private)")
        append(line)
        #endif
    }

    /// Appends `line` with a timestamp (Debug); no-op in Release.
    static func append(_ line: String) {
        #if DEBUG
        if let sink = sink {
            sink(line)
        } else {
            write(line)
        }
        #endif
    }

    #if DEBUG
    /// Writes one line to the file with a timestamp (the recorder's renderer, or `append` without a recorder).
    static func write(_ line: String) {
        let stamped = "\(formatter.string(from: Date())) \(line)\n"
        queue.async {
            guard let data = stamped.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
    #endif
}
