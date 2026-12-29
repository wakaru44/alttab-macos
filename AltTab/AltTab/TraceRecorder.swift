#if DEBUG
import Cocoa
import ApplicationServices

/// The Debug trace recorder (08-02, ADR 0005): an in-memory ring of trace lines (last 180 s or 50 000 lines),
/// starting at a checkpoint, saved as gzip JSONL on demand or on suspicious outcomes (rate-limited).
///
/// Callers (seam decorators, the tracker's input tap, the store, the switcher) only take a timestamp and enqueue a
/// builder: encoding, element tokens and redaction run on the recorder's serial queue, never on the hotkey path.
/// Free-text event-log lines share the queue so the event log is rendered in trace order, but they are
/// never stored (they may carry raw titles).
final class TraceRecorder {

    struct Limits {
        var ringSeconds: TimeInterval = 180
        var maxLines = 50_000
        /// Auto-saves at most this often.
        var autoSaveInterval: TimeInterval = 60
        /// A switch to the same window again within this time counts as a re-press (founder answer 4; 3 s since
        /// stale-element: the founder re-pressed about 2 s after a failed switch).
        var rePressWindow: TimeInterval = 3
    }

    private struct Entry {
        let seq: Int
        let tNs: UInt64
        let isCheckpoint: Bool
        /// A checkpoint with no work in flight.
        var isIdle = false
        let data: Data
    }

    /// Where saved traces go.
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AltTab/traces", isDirectory: true)

    private let limits: Limits
    private let queue: WorkExecutor
    private let nowNs: () -> UInt64
    private let directory: URL
    private let header: () -> TraceHeader
    private let eventLog: (String) -> Void
    /// Queue-confined.
    let encoder: TraceEncoder
    private let jsonEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    // Queue-confined state.
    private var entries: [Entry] = []
    private var seq = 0
    private var lastAutoSave: UInt64?
    /// Windows with a switch requested and not reported yet.
    private var switching: Set<UInt32> = []
    private var lastRequest: (window: CGWindowID, tNs: UInt64)?

    /// - Parameters:
    ///   - queue: a serial executor (a utility queue in the app; inline in tests).
    ///   - nowNs: monotonic nanoseconds (mach continuous time in the app; virtual time in tests).
    ///   - bundleID: an app's bundle ID by PID (app names are recorded as bundle IDs, founder answer 2).
    ///   - header: built at save time (macOS, build, TCC, SPI).
    ///   - eventLog: receives each rendered human-readable line (`DebugEventLog` in the app).
    init(limits: Limits = Limits(), queue: @escaping WorkExecutor, nowNs: @escaping () -> UInt64,
         directory: URL = TraceRecorder.defaultDirectory, bundleID: @escaping (pid_t) -> String?,
         header: @escaping () -> TraceHeader, eventLog: @escaping (String) -> Void = { _ in }) {
        self.limits = limits
        self.queue = queue
        self.nowNs = nowNs
        self.directory = directory
        self.header = header
        self.eventLog = eventLog
        encoder = TraceEncoder(bundleID: bundleID)
    }

    // MARK: Recording (any thread)

    /// One seam call; `build` turns the captured values into args and result on the recorder queue.
    func recordCall(seam: String, fn function: String, durationNs: UInt64 = 0,
                    build: @escaping (TraceEncoder) -> (args: JSONValue?, result: JSONValue?)) {
        let time = nowNs()
        enqueue(time) { seq, encoder in
            let built = build(encoder)
            return .call(TraceCall(seq: seq, tNs: time, seam: seam, function: function, args: built.args,
                                   result: built.result, durUs: durationNs / 1000))
        }
    }

    func recordInput(_ input: TrackerInput) {
        let time = nowNs()
        enqueue(time) { seq, encoder in .notif(encoder.notification(input, seq: seq, tNs: time)) }
    }

    func recordEvent(_ event: WindowEvent, tree: WindowTree) {
        let time = nowNs()
        let windows = tree.windows.keys.sorted(), recency = tree.recency
        enqueue(time) { seq, _ in
            .event(TraceEventDigest(seq: seq, tNs: time, event: TraceEncoder.name(event), windows: windows,
                                    recency: recency))
        }
    }

    /// Switch requests and reports; also detects the founder's auto-save triggers (failed, unverified or appOnly
    /// switch, the same window requested again within 3 s).
    func recordSwitch(_ event: SwitchEvent) {
        let time = nowNs()
        enqueue(time, then: { [weak self] line in
            // After the line is stored: a trace saved by the trigger ends with the outcome that fired it.
            if case .switchStep(let step) = line { self?.checkTriggers(step) }
        }, { seq, encoder in .switchStep(encoder.switchStep(event, seq: seq, tNs: time)) })
    }

    /// A founder note or an automatic trigger.
    func mark(_ text: String, trigger: String? = nil) {
        let time = nowNs()
        enqueue(time) { seq, _ in .mark(TraceMark(seq: seq, tNs: time, text: text, trigger: trigger)) }
    }

    /// A store checkpoint. Take the snapshot where store sends happen (main) so it is coherent with event order.
    /// `inFlight`: the tracker's unfinished work at that moment; open switches are added here.
    func checkpoint(tree: WindowTree, clock: UInt64, tracker mode: String, inFlight: Int = 0) {
        let time = nowNs()
        enqueue(time, isCheckpoint: true) { [self] seq, encoder in
            .checkpoint(TraceCheckpoint(seq: seq, tNs: time, clock: clock, tracker: mode, tree: encoder.tree(tree),
                                        inFlight: inFlight + switching.count))
        }
    }

    /// A free-text event-log line: rendered in order with the trace, never stored.
    func log(_ text: String) {
        queue { [eventLog] in eventLog(text) }
    }

    // MARK: Saving

    /// Saves the ring (from its first checkpoint) as `<directory>/<iso>-<reason>.jsonl.gz`, after a `mark` with
    /// `note`. `completion` gets the file, or nil when nothing could be written.
    func save(reason: String, note: String, completion: @escaping (URL?) -> Void = { _ in }) {
        mark(note, trigger: reason)
        queue { [self] in completion(write(reason: reason)) }
    }

    /// An automatic trigger (`hang`, `failed`, `unverified`, `appOnly`, `repress`): saves unless one was saved in
    /// the last minute.
    func trigger(_ reason: String, note: String) {
        let time = nowNs()
        queue { [self] in fireTrigger(reason, note: note, at: time) }
    }

    /// The ring as lines (tests and the save path).
    func snapshotLines(completion: @escaping ([TraceLine]) -> Void) {
        queue { [self] in
            completion((try? TraceFile.decode(Data(entries.flatMap { $0.data + [0x0A] }))) ?? [])
        }
    }

    // MARK: Queue-confined

    private func enqueue(_ time: UInt64, isCheckpoint: Bool = false, then: ((TraceLine) -> Void)? = nil,
                         _ build: @escaping (Int, TraceEncoder) -> TraceLine) {
        queue { [self] in
            seq += 1
            encoder.line = seq
            let line = build(seq, encoder)
            guard let data = try? jsonEncoder.encode(line) else { return }
            var isIdle = false
            if case .checkpoint(let checkpoint) = line { isIdle = checkpoint.isIdle }
            entries.append(Entry(seq: seq, tNs: time, isCheckpoint: isCheckpoint, isIdle: isIdle, data: data))
            if let text = TraceEventLog.render(line) { eventLog(text) }
            trim(now: time, force: isCheckpoint)
            then?(line)
        }
    }

    /// Drops lines older than the ring or past the line limit, but only up to a checkpoint, so the ring always
    /// starts at one (replay needs a starting tree): an idle one if there is one within twice the limits (08-12).
    private func trim(now: UInt64, force: Bool) {
        guard force || entries.count > limits.maxLines + 1_000 else { return }
        let ringNs = UInt64(limits.ringSeconds * 1e9)
        let byAge = entries.firstIndex { $0.tNs + ringNs >= now } ?? entries.count
        let cut = max(entries.count - limits.maxLines, byAge)
        guard cut > 0 else { return }
        let droppable = entries[...min(cut, entries.count - 1)]
        let idle = droppable.lastIndex { $0.isIdle }.flatMap { index in
            entries[index].tNs + 2 * ringNs >= now && entries.count - index <= 2 * limits.maxLines ? index : nil
        }
        guard let checkpoint = idle ?? droppable.lastIndex(where: { $0.isCheckpoint }), checkpoint > 0 else { return }
        entries.removeFirst(checkpoint)
        encoder.forgetElements(before: entries[0].seq)
    }

    private func checkTriggers(_ line: TraceSwitch) {
        if line.phase == "request" {
            switching.insert(line.window)
            let window = CGWindowID(line.window)
            if let last = lastRequest, last.window == window, line.tNs >= last.tNs,
               line.tNs - last.tNs < UInt64(limits.rePressWindow * 1e9) {
                fireTrigger("repress", note: "switch to \(window) requested again within \(limits.rePressWindow) s",
                            at: line.tNs)
            }
            lastRequest = (window, line.tNs)
            return
        }
        switching.remove(line.window)
        if let outcome = line.outcome,
           ["unverified", "appOnly"].contains(outcome) || outcome.hasPrefix("failed") {
            fireTrigger(outcome.hasPrefix("failed") ? "failed" : outcome,
                        note: "switch to \(line.window) ended \(outcome)", at: line.tNs)
        }
    }

    private func fireTrigger(_ reason: String, note: String, at time: UInt64) {
        if let last = lastAutoSave, time >= last, time - last < UInt64(limits.autoSaveInterval * 1e9) { return }
        lastAutoSave = time
        seq += 1
        let mark = TraceLine.mark(TraceMark(seq: seq, tNs: time, text: note, trigger: reason))
        if let data = try? jsonEncoder.encode(mark) {
            entries.append(Entry(seq: seq, tNs: time, isCheckpoint: false, data: data))
            if let text = TraceEventLog.render(mark) { eventLog(text) }
        }
        _ = write(reason: reason)
    }

    private func write(reason: String) -> URL? {
        guard let start = entries.firstIndex(where: { $0.isCheckpoint }),
              let head = try? jsonEncoder.encode(TraceLine.header(header())) else { return nil }
        var jsonl = head + [0x0A]
        for entry in entries[start...] { jsonl += entry.data + [0x0A] }
        guard let gzip = Gzip.compress(jsonl) else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = directory.appendingPathComponent("\(stamp)-\(reason).jsonl.gz")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try gzip.write(to: url, options: .atomic)
            eventLog("trace saved: \(url.path)")
            return url
        } catch {
            eventLog("trace save failed: \(error)")
            return nil
        }
    }
}
#endif
