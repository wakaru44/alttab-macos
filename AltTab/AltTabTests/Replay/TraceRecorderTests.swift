import Cocoa
import ApplicationServices
import Testing
@testable import AltTab

/// A live session on virtual time: the real store, tracker and switcher over test doubles wrapped by the tracing
/// decorators, recorded by a real `TraceRecorder` (inline queue, virtual clock). What the app does in Debug, minus
/// macOS (08-02).
final class ScriptedSession {
    static let secret = "Quarterly salary review.xlsx"

    let scheduler = VirtualScheduler()
    let facts = StubFacts()
    let control = RecordingWindowControl()
    let recorder: TraceRecorder
    let store = WindowStore(tree: WindowTree(excludedPID: 1), clock: .shared)
    private(set) var tracker: WindowTracker!
    private(set) var switcher: WindowSwitcher!
    private(set) var eventLog: [String] = []
    private(set) var reports: [(CGWindowID, String)] = []

    init(directory: URL, limits: TraceRecorder.Limits = TraceRecorder.Limits()) {
        let scheduler = self.scheduler
        var log: (String) -> Void = { _ in }
        recorder = TraceRecorder(limits: limits, queue: Executors.immediate, nowNs: { scheduler.nowNs },
                                 directory: directory, bundleID: { "com.example.app\($0)" },
                                 header: { TraceHeader(source: "recorded", note: "scripted") },
                                 eventLog: { log($0) })
        log = { [unowned self] in self.eventLog.append($0) }
        let recorder = self.recorder
        tracker = WindowTracker(accessibilityService: MockAccessibilityService(), store: store,
                                registrar: MockAXObserverRegistrar(),
                                facts: TracingWindowFacts(wrapping: facts, recorder: recorder),
                                runningAppPIDs: TracingWindowFacts.runningAppPIDs({ [10, 20] }, recorder: recorder),
                                notificationCenter: NotificationCenter(), appCenter: NotificationCenter(),
                                log: { recorder.log($0) }, scheduler: scheduler)
        switcher = WindowSwitcher(control: TracingWindowControl(wrapping: control, recorder: recorder),
                                  log: { recorder.log($0) }, scheduler: scheduler)
        TraceSession(recorder: recorder).attach(tracker: tracker, store: store, switcher: switcher,
                                                routeEventLog: false)
    }

    private static let seconds: UInt64 = 1_000_000_000

    /// Start, Space change (+ settle), a new window, a switch, an app quitting; checkpoints at 0 s and 2 s.
    func play() {
        facts.apps = [TreeFacts.app(10, name: "Editor"), TreeFacts.app(20, name: "Browser")]
        facts.ax = [10: [TreeFacts.ax(3, pid: 10, title: Self.secret), TreeFacts.ax(4, pid: 10)],
                    20: [TreeFacts.ax(7, pid: 20)]]
        facts.cg = [TreeFacts.cg(3, pid: 10, title: Self.secret), TreeFacts.cg(4, pid: 10, title: "W4"),
                    TreeFacts.cg(7, pid: 20, title: "W7")]
        control.tag(TreeFacts.element(3), "W3", id: 3)
        checkpoint("start")
        tracker.startTracking()
        scheduler.run(until: 2 * Self.seconds)
        checkpoint("resume")

        // Window 4 left for another Space: AX stops listing it, CG reports it off screen.
        facts.ax[10] = [TreeFacts.ax(3, pid: 10, title: Self.secret)]
        facts.cg = [TreeFacts.cg(3, pid: 10, title: Self.secret), TreeFacts.cg(4, pid: 10, onScreen: false, title: "W4"),
                    TreeFacts.cg(7, pid: 20, title: "W7")]
        scheduler.run(until: 3 * Self.seconds)
        tracker.receive(.spaceChanged)
        scheduler.run(until: 6 * Self.seconds)

        // A new browser window.
        facts.elementFacts = [(TreeFacts.element(9), TreeFacts.ax(9, pid: 20, title: "W9"))]
        facts.cg?.append(TreeFacts.cg(9, pid: 20, title: "W9"))
        tracker.receive(.axNotification(.windowCreated, TreeFacts.element(9), 20))
        scheduler.run(until: 8 * Self.seconds)

        var target = WindowInfoFactory.make(windowID: 3, ownerPID: 10, placement: .onCurrentSpace)
        target.axElement = TreeFacts.element(3)
        let store = self.store
        switcher.switchTo(target, onFronted: {}) { [unowned self] report in
            store.recordSwitch(report, for: target)
            self.reports.append((3, TraceEncoder.name(report.outcome)))
        }
        scheduler.run(until: 11 * Self.seconds)
        tracker.receive(.terminated(20))
        scheduler.drain()
        tracker.stopTracking()
    }

    func checkpoint(_ mode: String) {
        recorder.checkpoint(tree: store.snapshot, clock: EvidenceClock.shared.current, tracker: mode)
    }

    var lines: [TraceLine] {
        var result: [TraceLine] = []
        recorder.snapshotLines { result = $0 }
        return result
    }

    static func shape(_ tree: WindowTree) -> String {
        tree.recency.map { id in
            let node = tree.windows[id]
            let kind = node?.membership.element == nil ? "candidate" : "confirmed"
            return "\(id):\(node?.pid ?? 0):\(tree.placement(of: id).map(FixtureResult.name) ?? "?"):\(kind)"
        }.joined(separator: " ")
    }
}

@Suite("Trace recorder")
struct TraceRecorderTests {

    private static func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("alttab-traces-\(UUID().uuidString)")
    }

    @Test("A recorded session saved to disk replays with zero divergences to the same store and switch outcome")
    func roundTrip() throws {
        let directory = Self.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let live = ScriptedSession(directory: directory)
        live.play()
        #expect(ScriptedSession.shape(live.store.snapshot) == "3:10:onCurrentSpace:confirmed 4:10:elsewhere:confirmed")
        #expect(live.reports.map(\.1) == ["switched"])

        var saved: URL?
        live.recorder.save(reason: "manual", note: "round trip") { saved = $0 }
        let url = try #require(saved)
        #expect(url.lastPathComponent.hasSuffix("-manual.jsonl.gz"))
        // TEST_RUNNER_ALTTAB_TRACE_EXPORT=<dir>: keep a copy (schema validation of a recorded trace).
        if let export = ProcessInfo.processInfo.environment["ALTTAB_TRACE_EXPORT"] {
            try? FileManager.default.copyItem(at: url, to: URL(fileURLWithPath: export).appendingPathComponent("roundtrip.jsonl.gz"))
        }
        let jsonl = try #require(Gzip.decompress(try Data(contentsOf: url)))
        let lines = try TraceFile.decode(jsonl)
        guard case .header(let header) = lines.first else { Issue.record("no header first"); return }
        #expect(header.source == "recorded")

        let replay = try ReplaySession(lines: lines)
        #expect(replay.play())
        #expect(replay.answers.divergences == [])
        #expect(ScriptedSession.shape(replay.store.snapshot) == ScriptedSession.shape(live.store.snapshot))
        #expect(replay.reports.map(\.outcome) == ["switched"])
        #expect(replay.reports.first?.writes.isEmpty == false, "the switch's writes are visible to fixtures")
        #expect(lines.contains { if case .mark(let mark) = $0 { return mark.text == "round trip" } else { return false } })
    }

    @Test("Replay from a mid-session checkpoint (resume) reaches the same store")
    func resume() throws {
        let live = ScriptedSession(directory: Self.scratch())
        live.play()
        let lines = live.lines
        let checkpoints = lines.indices.filter { if case .checkpoint = lines[$0] { return true } else { return false } }
        #expect(checkpoints.count == 2)
        let fromSecond = Array(lines[checkpoints[1]...])
        guard case .checkpoint(let checkpoint) = fromSecond[0] else { return }
        #expect(checkpoint.tracker == "resume")
        let replay = try ReplaySession(lines: fromSecond)
        #expect(replay.play())
        #expect(replay.answers.divergences == [])
        #expect(ScriptedSession.shape(replay.store.snapshot) == ScriptedSession.shape(live.store.snapshot))
    }

    @Test("Saved traces hold no window title and no app name; bundle IDs and equal-title hashes are kept")
    func redaction() throws {
        let directory = Self.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let live = ScriptedSession(directory: directory)
        live.play()
        var saved: URL?
        live.recorder.save(reason: "manual", note: "redaction") { saved = $0 }
        let url = try #require(saved)
        let data = try Data(contentsOf: url)
        let jsonl = try #require(Gzip.decompress(data))
        let text = String(decoding: jsonl, as: UTF8.self)
        for secret in [ScriptedSession.secret, "salary", "Quarterly", "Editor", "Browser", "\"W4\"", "\"W9\""] {
            #expect(!text.contains(secret), "\(secret) leaked into the trace")
        }
        #expect(text.contains("com.example.app10"))
        let encoder = TraceEncoder(bundleID: { _ in nil })
        #expect(encoder.title(ScriptedSession.secret) == encoder.title(ScriptedSession.secret))
        #expect(encoder.title(ScriptedSession.secret) != TraceEncoder(bundleID: { _ in nil }).title(ScriptedSession.secret),
                "a fresh key per trace: no cross-trace linking")
        #expect(encoder.title("") == TraceTitle(len: 0, h: ""))
        #expect(encoder.appName(pid: 5, name: "Steam").hasPrefix("unbundled:"))
    }

    @Test("The ring keeps the last lines but always starts at a checkpoint")
    func ringTrim() {
        var limits = TraceRecorder.Limits()
        limits.ringSeconds = 5
        let live = ScriptedSession(directory: Self.scratch(), limits: limits)
        live.play()
        #expect(live.lines.count > 20, "no trim between checkpoints")
        live.checkpoint("resume")   // the 10 s timer's next checkpoint trims (session ends at ~11 s)
        let lines = live.lines
        guard case .checkpoint(let first) = lines.first else {
            Issue.record("ring does not start at a checkpoint: \(lines.first.map(\.kind) ?? "empty")")
            return
        }
        #expect(first.tNs == 2_000_000_000, "the 0 s checkpoint aged out (ring 5 s); the last one before the window stays")
    }

    @Test("The ring starts at an idle checkpoint when it can: a replay from a busy one misses inputs (08-12)")
    func ringStartsIdle() {
        var now: UInt64 = 0
        var limits = TraceRecorder.Limits()
        limits.ringSeconds = 20
        let recorder = TraceRecorder(limits: limits, queue: Executors.immediate, nowNs: { now },
                                     directory: Self.scratch(), bundleID: { _ in nil },
                                     header: { TraceHeader(source: "recorded") })
        let window = WindowInfoFactory.make(windowID: 3, ownerPID: 10, placement: .elsewhere)
        func checkpoint(at seconds: UInt64, inFlight: Int = 0) {
            now = seconds * 1_000_000_000
            recorder.checkpoint(tree: WindowTree(excludedPID: 1), clock: 0, tracker: "resume", inFlight: inFlight)
        }
        func first() -> TraceCheckpoint? {
            var lines: [TraceLine] = []
            recorder.snapshotLines { lines = $0 }
            if case .checkpoint(let checkpoint)? = lines.first { return checkpoint }
            return nil
        }
        checkpoint(at: 0)
        checkpoint(at: 10, inFlight: 1)
        recorder.recordSwitch(.requested(window))
        checkpoint(at: 20)                     // the switch is still open
        recorder.recordSwitch(.reported(window, SwitchReport(outcome: .switched)))
        checkpoint(at: 40)
        #expect(first()?.tNs == 0, "10 s has a scan in flight, 20 s a switch: 0 s is the last idle one")
        checkpoint(at: 60)
        #expect(first()?.tNs == 40_000_000_000)
        var kept: [TraceLine] = []
        checkpoint(at: 65, inFlight: 2)
        recorder.snapshotLines { kept = $0 }
        if case .checkpoint(let last)? = kept.last { #expect(last.inFlight == 2, "saved with the trace") }
        for second in stride(from: UInt64(70), through: 130, by: 10) { checkpoint(at: second, inFlight: 1) }
        #expect(first()?.tNs == 110_000_000_000, "never idle: the ring stays bounded")
    }

    @Test("Element churn: the recorder keeps only elements that a retained line mentions (08-10)")
    func elementRetention() throws {
        var now: UInt64 = 0
        var limits = TraceRecorder.Limits()
        limits.ringSeconds = 20
        let recorder = TraceRecorder(limits: limits, queue: Executors.immediate, nowNs: { now },
                                     directory: Self.scratch(), bundleID: { _ in nil },
                                     header: { TraceHeader(source: "recorded") })
        var tree = WindowTree(excludedPID: 1)
        tree.apply(.appLaunched(TreeFacts.app(10)))
        tree.apply(.windowCreated(TreeFacts.ax(1, pid: 10, element: TreeFacts.element(1))))
        var peak = 0
        for round in 0..<50 {
            now = UInt64(round) * 10_000_000_000
            recorder.checkpoint(tree: tree, clock: 0, tracker: "resume")
            for child in 0..<100 {
                recorder.recordInput(.axNotification(.titleChanged, TreeFacts.element(Int32(1_000 + round * 100 + child)), 10))
            }
            peak = max(peak, recorder.encoder.elementCount)
        }
        #expect(peak <= 401, "5000 elements seen, \(peak) held at most")
        #expect(recorder.encoder.elementCount > 1, "retained lines keep theirs")
        #expect(recorder.encoder.token(TreeFacts.element(1)) == "e1", "a window in the store keeps its token")
        #expect(recorder.encoder.token(TreeFacts.element(1_000)) == "e5002", "a released token is never reused")
        // Every notification left in the ring still names a distinct element.
        var lines: [TraceLine] = []
        recorder.snapshotLines { lines = $0 }
        let tokens = lines.compactMap { line -> String? in
            if case .notif(let notif) = line { return notif.element }
            return nil
        }
        #expect(Set(tokens).count == tokens.count && !tokens.isEmpty)
    }

    @Test("Unverified, appOnly and failed switches and quick re-presses save a trace, at most one a minute")
    func triggers() throws {
        let directory = Self.scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        var now: UInt64 = 0
        var log: [String] = []
        let recorder = TraceRecorder(queue: Executors.immediate, nowNs: { now }, directory: directory,
                                     bundleID: { _ in nil }, header: { TraceHeader(source: "recorded") },
                                     eventLog: { log.append($0) })
        recorder.checkpoint(tree: WindowTree(excludedPID: 1), clock: 0, tracker: "start")
        let window = WindowInfoFactory.make(windowID: 6476, ownerPID: 10, placement: .elsewhere)
        recorder.recordSwitch(.requested(window))
        now = 2_000_000_000
        recorder.recordSwitch(.reported(window, SwitchReport(outcome: .unverified)))
        #expect(Self.saved(directory).count == 1)
        #expect(log.contains("switch report 6476: unverified"))
        #expect(log.contains { $0.hasPrefix("MARK unverified:") })
        #expect(log.last?.hasPrefix("trace saved: ") == true)

        now = 3_000_000_000
        recorder.recordSwitch(.requested(window))
        now = 3_500_000_000
        recorder.recordSwitch(.requested(window))
        #expect(Self.saved(directory).count == 1, "re-press within a minute of the last save: rate-limited")
        now = 70_000_000_000
        recorder.recordSwitch(.requested(window))
        now = 72_500_000_000
        recorder.recordSwitch(.requested(window))
        #expect(Self.saved(directory).contains { $0.hasSuffix("-repress.jsonl.gz") },
                "a re-press 2.5 s later counts (the founder re-pressed ~2 s after a failed switch)")
        now = 140_000_000_000
        recorder.recordSwitch(.reported(window, SwitchReport(outcome: .failed(.appGone))))
        #expect(Self.saved(directory).contains { $0.hasSuffix("-failed.jsonl.gz") })
        now = 210_000_000_000
        recorder.recordSwitch(.reported(window, SwitchReport(outcome: .superseded)))
        #expect(Self.saved(directory).count == 3, "superseded is not a trigger")
        recorder.recordSwitch(.reported(window, SwitchReport(outcome: .appOnly)))
        #expect(Self.saved(directory).contains { $0.hasSuffix("-appOnly.jsonl.gz") }, "appOnly saves (stale-element)")
        now = 280_000_000_000
        recorder.recordSwitch(.requested(window))
        now = 283_500_000_000
        recorder.recordSwitch(.requested(window))
        #expect(Self.saved(directory).count == 4, "requests 3.5 s apart are not a re-press")
    }

    @Test("Nothing is saved before the first checkpoint")
    func noCheckpointNoFile() {
        let directory = Self.scratch()
        let recorder = TraceRecorder(queue: Executors.immediate, nowNs: { 0 }, directory: directory,
                                     bundleID: { _ in nil }, header: { TraceHeader(source: "recorded") })
        var saved: URL? = URL(fileURLWithPath: "/")
        recorder.save(reason: "manual", note: "x") { saved = $0 }
        #expect(saved == nil)
    }

    @Test("The event log is rendered from the trace stream, in order, with the tracker's own lines")
    func eventLog() {
        let live = ScriptedSession(directory: Self.scratch())
        live.play()
        let log = live.eventLog
        let request = log.firstIndex { $0.hasPrefix("switch request 3 pid 10 onCurrentSpace") }
        let report = log.firstIndex { $0 == "switch report 3: switched" }
        let space = log.firstIndex(of: NSWorkspace.activeSpaceDidChangeNotification.rawValue)
        #expect(log.contains { $0.hasPrefix("scan start deep:") })
        #expect(log.contains { $0.hasPrefix("input ax windowCreated pid 20 e") })
        #expect(log.contains("input didTerminateApplication pid 20"))
        #expect(space != nil && request != nil && report != nil)
        if let space = space, let request = request, let report = report {
            #expect(space < request && request < report)
        }
        #expect(!log.contains { $0.contains("\"kind\"") }, "no raw JSON in the human log")
    }

    @Test("A main-thread stall is reported once, after 250 ms")
    func hangDetector() {
        var detector = HangDetector(threshold: 250_000_000, now: 0)
        #expect(detector.check(at: 100_000_000) == nil)
        #expect(detector.check(at: 300_000_000) == 300_000_000)
        #expect(detector.check(at: 400_000_000) == nil, "once per stall")
        detector.ack(at: 410_000_000)
        #expect(detector.check(at: 500_000_000) == nil)
        #expect(detector.check(at: 700_000_000) == 290_000_000)
    }

    @Test("Recording costs the caller under 50 µs per call (p95)")
    func callerCost() {
        let queue = DispatchQueue(label: "test.recorder")
        let recorder = TraceRecorder(queue: { queue.async(execute: $0) }, nowNs: { DispatchTime.now().uptimeNanoseconds },
                                     directory: Self.scratch(), bundleID: { _ in nil },
                                     header: { TraceHeader(source: "recorded") })
        let rows = (0..<40).map { TreeFacts.cg(CGWindowID($0), pid: 10, title: "row \($0)") }
        var costs: [UInt64] = []
        for _ in 0..<1_000 {
            let start = DispatchTime.now().uptimeNanoseconds
            recorder.recordCall(seam: "facts", fn: "cgSample") { enc in
                (nil, TraceEncoder.json(TraceCGSample(ids: rows.map(\.id), rows: rows.map(enc.cgRow))))
            }
            costs.append(DispatchTime.now().uptimeNanoseconds - start)
        }
        queue.sync {}
        let p95 = costs.sorted()[costs.count * 95 / 100]
        #expect(p95 < 50_000, "p95 \(p95) ns")
    }

    private static func saved(_ directory: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }
}
