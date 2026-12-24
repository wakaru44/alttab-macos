import Foundation

/// Debug-only event log (07-07): one timestamped line per tracker event, appended to `/tmp/alttab-events.log`
/// on a serial queue. In Release builds `append` does nothing. Lets a real session show when Space changes,
/// scans and admissions happen.
enum DebugEventLog {

    static let url = URL(fileURLWithPath: "/tmp/alttab-events.log")

    #if DEBUG
    private static let queue = DispatchQueue(label: "com.alttab.debug-event-log", qos: .utility)
    private static let formatter = ISO8601DateFormatter()
    #endif

    /// Appends `line` with a timestamp (Debug); no-op in Release.
    static func append(_ line: String) {
        #if DEBUG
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
        #endif
    }
}
