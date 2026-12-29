#if DEBUG
import Cocoa

/// The Debug build's recorder, wired into the app (08-02): always on (founder answer 3), checkpoints every 10 s,
/// saves on Save Trace… and on the founder's automatic triggers (answer 4), renders the event log from
/// the trace (answer 10). Release builds compile none of this.
final class TraceSession: NSObject {

    static let checkpointInterval: TimeInterval = 10

    let recorder: TraceRecorder
    private var checkpointTimer: Timer?
    private weak var tracker: WindowTracker?
    private var watchdog: HangWatchdog?

    init(recorder: TraceRecorder) {
        self.recorder = recorder
        super.init()
    }

    /// The app's session: a utility serial queue, mach continuous time, bundle IDs from NSWorkspace.
    static func makeForApp(spi: [String: Bool]) -> TraceSession {
        let queue = DispatchQueue(label: "com.alttab.trace-recorder", qos: .utility)
        let origin = clock_gettime_nsec_np(CLOCK_MONOTONIC)
        let recorder = TraceRecorder(
            queue: { queue.asyncHandOff($0) },
            nowNs: { clock_gettime_nsec_np(CLOCK_MONOTONIC) - origin },
            bundleID: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
            header: { TraceHeader.current(spi: spi) },
            eventLog: DebugEventLog.write)
        return TraceSession(recorder: recorder)
    }

    /// Taps the tracker, the store and the switcher (the seams are wrapped where they are built). Call before
    /// tracking starts. `routeEventLog`: `DebugEventLog` lines join the trace stream (the app; tests keep it off).
    func attach(tracker: WindowTracker, store: WindowStore, switcher: WindowSwitcher, routeEventLog: Bool = true) {
        let recorder = self.recorder
        self.tracker = tracker
        tracker.onInput = { recorder.recordInput($0) }
        store.onApplied = { event, tree in recorder.recordEvent(event, tree: tree) }
        switcher.onSwitch = { recorder.recordSwitch($0) }
        if routeEventLog { DebugEventLog.sink = { recorder.log($0) } }
    }

    /// First checkpoint (`start`: the tracker starts right after), then one every 10 s on main, where store sends
    /// happen; and the hang watchdog.
    func start(store: WindowStore) {
        recorder.checkpoint(tree: store.snapshot, clock: EvidenceClock.shared.current, tracker: "start")
        let recorder = self.recorder
        let interval = Self.checkpointInterval
        let resume = { [weak store, weak tracker] (_: Timer) in
            guard let store = store else { return }
            recorder.checkpoint(tree: store.snapshot, clock: EvidenceClock.shared.current, tracker: "resume",
                                inFlight: tracker?.inFlight ?? 0)
        }
        checkpointTimer = Timer.scheduledHandOff(withTimeInterval: interval, repeats: true, block: resume)
        watchdog = HangWatchdog { stall in
            recorder.trigger("hang", note: "main thread stalled \(stall / 1_000_000) ms")
        }
        watchdog?.start()
    }

    /// Menu Save Trace…: one line of what went wrong, then the ring is saved (founder answer 4).
    @MainActor @objc func saveInteractively() {
        let alert = NSAlert()
        alert.messageText = "Save trace"
        alert.informativeText = "What went wrong? One line is enough."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        recorder.save(reason: "manual", note: field.stringValue) { url in
            Log.trace.notice("trace saved to \(url?.path ?? "nowhere (no checkpoint yet)", privacy: .public)")
        }
    }
}

/// When the main thread last answered, and whether a stall was already reported (pure, tests).
struct HangDetector {
    let threshold: UInt64
    private(set) var lastAck: UInt64
    private var reported = false

    init(threshold: UInt64, now: UInt64) {
        self.threshold = threshold
        lastAck = now
    }

    mutating func ack(at time: UInt64) {
        lastAck = max(lastAck, time)
        reported = false
    }

    /// The stall length once it passes the threshold, reported once per stall.
    mutating func check(at time: UInt64) -> UInt64? {
        guard time > lastAck, time - lastAck >= threshold, !reported else { return nil }
        reported = true
        return time - lastAck
    }
}

/// Pings main every 100 ms from a utility queue; a main thread silent for 400 ms or more is a hang. 08-CONTEXT §5
/// said 250 ms; the founder's first auto-saved trace was a lone 256 ms stall with nothing around it, so 08-06 raised
/// it (a 500 ms stall still saves a trace).
/// `@unchecked Sendable`: `detector` is behind `lock`; `timer` is set in `start`/`stop` on the owner's thread (08-05).
final class HangWatchdog: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.alttab.hang-watchdog", qos: .utility)
    private let lock = NSLock()
    private var detector: HangDetector
    private var timer: DispatchSourceTimer?
    private let onHang: (UInt64) -> Void

    init(threshold: TimeInterval = 0.4, onHang: @escaping (UInt64) -> Void) {
        detector = HangDetector(threshold: UInt64(threshold * 1e9), now: DispatchTime.now().uptimeNanoseconds)
        self.onHang = onHang
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let now = DispatchTime.now().uptimeNanoseconds
        if let stall = lock.withLock({ detector.check(at: now) }) { onHang(stall) }
        DispatchQueue.main.async { [weak self] in
            let answered = DispatchTime.now().uptimeNanoseconds
            self?.lock.withLock { self?.detector.ack(at: answered) }
        }
    }
}
#endif
