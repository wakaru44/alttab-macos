#if DEBUG
import Foundation

/// The event log (07-07): one timestamped line per tracker or switcher event, appended on a serial queue to
/// `~/Library/Logs/AltTab/events.log`. Lets a real session show when Space changes, scans and admissions happen.
/// With the trace recorder running (08-02), lines go through it: the file is then rendered from the trace stream, in
/// trace order (founder answer 10). Lines can hold window titles, so the file is owner-only and bounded (08-10).
enum DebugEventLog {

    static let file = PrivateLogFile(url: PrivateLogFile.directory.appendingPathComponent("events.log"))

    private static let queue = DispatchQueue(label: "com.alttab.debug-event-log", qos: .utility)
    /// `ISO8601DateFormatter` is thread-safe (Foundation formatters are, since macOS 10.9); never mutated.
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()
    /// Set by the trace session: free-text lines then join the trace stream instead of the file directly.
    /// Written once on main at launch, before tracking starts; read afterwards from any queue (08-05).
    nonisolated(unsafe) static var sink: ((String) -> Void)?

    /// The tracker's event log: the file or trace stream, plus the unified log, category `tracker`.
    static func tracker(_ line: String) {
        Log.tracker.debug("\(line, privacy: .private)")
        append(line)
    }

    /// The switcher's event log: the file or trace stream, plus the unified log, category `switch`.
    static func switcher(_ line: String) {
        Log.switcher.debug("\(line, privacy: .private)")
        append(line)
    }

    private static func append(_ line: String) {
        if let sink = sink { sink(line) } else { write(line) }
    }

    /// Writes one line to the file with a timestamp (the recorder's renderer, or `append` without a recorder).
    static func write(_ line: String) {
        let stamped = "\(formatter.string(from: Date())) \(line)\n"
        queue.async { file.append(Data(stamped.utf8)) }
    }
}

/// A Debug diagnostics file that can hold window titles (08-10): only its owner can read it (file 0600 in a 0700
/// folder), and a log rotates once (`<name>.previous`) at `maxBytes`, so at most two files' worth is kept.
struct PrivateLogFile {

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AltTab", isDirectory: true)

    let url: URL
    var maxBytes: UInt64 = 20_000_000

    var previous: URL { url.appendingPathExtension("previous") }

    /// Appends, creating the file and its folder when needed. Not for concurrent use on one file.
    func append(_ data: Data) {
        prepareDirectory()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? UInt64 ?? 0
        if size > 0, size + UInt64(data.count) > maxBytes { _ = rename(url.path, previous.path) }
        // Never follows a link someone else planted under this name.
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return }
        fchmod(descriptor, 0o600)
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try? handle.write(contentsOf: data)
    }

    /// Replaces the whole file at once.
    func replace(with data: Data) {
        prepareDirectory()
        // Hidden by the folder until its own mode is set.
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        chmod(url.path, 0o600)
    }

    private func prepareDirectory() {
        let folder = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        chmod(folder.path, 0o700)
    }
}
#endif
