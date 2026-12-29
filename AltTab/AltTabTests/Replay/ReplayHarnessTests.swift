import Cocoa
import ApplicationServices
import Testing
@testable import AltTab

/// The replay harness itself (08-01): trace schema, checkpoint, virtual scheduler, answer matching, injected clock.
@Suite("Replay harness")
struct ReplayHarnessTests {

    // MARK: Schema

    @Test("Every line kind round-trips through JSONL")
    func linesRoundTrip() throws {
        let call = TraceCall(seq: 3, tNs: 5_000, seam: "facts", function: "axWindows", args: .object(["pid": .int(501)]),
                             result: .array([]), err: -25204, durUs: 120, thread: "tracker")
        let lines: [TraceLine] = [
            .header(TraceHeader(source: "recorded", git: "abc", macos: "26.2 (25C56)", tcc: ["ax": true])),
            .checkpoint(TraceCheckpoint(seq: 1, tNs: 0, clock: 7, tracker: "start", tree: Self.sampleTree())),
            .call(call),
            .notif(TraceNotification(seq: 4, tNs: 6_000, name: .axNotification, pid: 501, axName: "windowCreated", element: "e1")),
            .mark(TraceMark(seq: 5, tNs: 7_000, text: "switch went to the wrong window", trigger: "manual")),
            .event(TraceEventDigest(seq: 6, tNs: 8_000, event: "scanned", windows: [1, 2], recency: [2, 1]))
        ]
        let data = try TraceFile.encode(lines)
        #expect(String(decoding: data, as: UTF8.self).split(separator: "\n").count == lines.count)
        let decoded = try TraceFile.decode(data)
        #expect(decoded.map(\.kind) == lines.map(\.kind))
        guard case .call(let back) = decoded[2], case .notif(let notif) = decoded[3] else {
            Issue.record("kinds out of order")
            return
        }
        #expect(back == call)
        #expect(notif.element == "e1")
        #expect(String(decoding: data, as: UTF8.self).contains("\"t_ns\":5000"))
    }

    @Test("Another schema version, an unknown kind or a bad line is refused")
    func refusals() {
        #expect(throws: TraceError.unsupportedVersion(2)) {
            try TraceFile.decode(Data(#"{"v":2,"kind":"mark","seq":1,"t_ns":0,"text":"x"}"#.utf8))
        }
        #expect(throws: TraceError.unknownKind("frame")) {
            try TraceFile.decode(Data(#"{"v":1,"kind":"frame"}"#.utf8))
        }
        #expect(throws: TraceError.self) {
            try TraceFile.decode(Data("{\"v\":1,\"kind\":\"mark\",\"seq\":1,\"t_ns\":0,\"text\":\"x\"}\nnot json".utf8))
        }
    }

    @Test("A checkpoint restores the tree: order, placement, membership, tombstones, Spaces")
    func checkpointRoundTrip() throws {
        let tree = Self.sampleTree()
        let data = try JSONEncoder().encode(tree)
        let elements = ReplayElements()
        let restored = try JSONDecoder().decode(TraceTree.self, from: data).windowTree(element: elements.element)
        #expect(restored.recency == [2, 1, 3])
        #expect(restored.placement(of: 1) == .elsewhere)
        #expect(restored.placement(of: 2) == .minimized)
        #expect(restored.placement(of: 3) == .appHidden)
        #expect(restored.windows[3]?.membership.element == nil, "a candidate stays a candidate")
        #expect(restored.windows[1]?.title == "t:aa01")
        #expect(restored.windows[2]?.lastSeen == 42)
        #expect(restored.terminated == [777: 30])
        #expect(restored.destroyed == [9: 31])
        #expect(restored.spaces?.isVisible(1) == false)
        #expect(restored.violations() == [])
        let element = try #require(restored.windows[1]?.membership.element)
        #expect(CFEqual(element, elements.element("e1")), "same token, same element")
        #expect(elements.token(element) == "e1")
        let back = TraceTree(restored, token: { elements.token($0) ?? "?" }, title: { TraceTitle(len: 6, h: $0) })
        #expect(back.recency == tree.recency)
        #expect(back.windows.map(\.element) == tree.windows.map(\.element))
    }

    // MARK: Virtual scheduler

    @Test("Work runs by due time, then in the order it was scheduled; sleep and after move virtual time")
    func schedulerOrder() {
        let scheduler = VirtualScheduler(startNs: 1_000)
        var ran: [String] = []
        scheduler.after(1, on: .main)({ ran.append("settle@\(scheduler.nowNs)") })
        scheduler.executor(.tracker)({
            ran.append("worker@\(scheduler.nowNs)")
            scheduler.executor(.main)({ ran.append("main@\(scheduler.nowNs)") })
            scheduler.sleep(0.25)
        })
        scheduler.executor(.liveness)({ ran.append("liveness@\(scheduler.nowNs)") })
        #expect(scheduler.nextDue(after: 1_000) == 1_000_001_000)
        scheduler.run(until: 2_000)
        #expect(ran == ["worker@1000", "liveness@250001000", "main@250001000"],
                "a sleep moves virtual time; earlier work never runs in the past")
        #expect(scheduler.nowNs == 250_001_000)
        #expect(scheduler.drain())
        #expect(ran.last == "settle@1000001000")
        #expect(scheduler.isIdle)
    }

    @Test("A runaway loop stops instead of hanging")
    func schedulerRunaway() {
        let scheduler = VirtualScheduler()
        func again() { scheduler.executor(.main)(again) }
        again()
        #expect(!scheduler.drain(maxSteps: 50))
    }

    // MARK: Matching

    @Test("Answers: earliest unused in [now, boundary), else the latest before it, else a divergence")
    func matching() {
        var now: UInt64 = 0, boundary: UInt64 = 10
        let calls = [5, 7, 12].enumerated().map { index, time in
            TraceCall(seq: index, tNs: UInt64(time), seam: "workspace", function: "runningAppPIDs",
                      result: .array([.int(Int64(index))]))
        }
        let facts = ReplayWindowFacts(calls: calls, elements: ReplayElements(), clock: EvidenceClock(),
                                      now: { now }, boundary: { boundary })
        #expect(facts.runningAppPIDs() == [0], "first answer after now")
        #expect(facts.runningAppPIDs() == [1], "next unused answer in the window")
        #expect(facts.runningAppPIDs() == [1], "window used up: the latest before the boundary again")
        now = 10
        boundary = .max
        #expect(facts.runningAppPIDs() == [2])
        #expect(facts.divergences.isEmpty)
        #expect(facts.cgSample() == nil)
        #expect(facts.divergences.count == 1)
        #expect(facts.divergences.first?.contains("facts.cgSample") == true)
        #expect(facts.divergences.first?.contains("never recorded") == true)
    }

    @Test("Reactions: hidden until our code makes the call, then they replace the recorded answers")
    func reactions() {
        let window: JSONValue = .object(["window": .int(3), "pid": .int(5)])
        let element: JSONValue = .object(["element": .string("e1")])
        let calls = [
            TraceCall(seq: 1, tNs: 5, seam: "control", function: "observe", args: window, result: .string("missed")),
            TraceCall(seq: 2, tNs: 7, seam: "control", function: "observe", args: window, result: .string("landed"),
                      after: "raise:e1"),
            TraceCall(seq: 3, tNs: 9, seam: "control", function: "observe", args: window, result: .string("missed")),
            TraceCall(seq: 4, tNs: 6, seam: "control", function: "raise", args: element, result: .bool(true))
        ]
        let answers = ReplayAnswers(calls: calls, now: { 0 }, boundary: { .max })
        #expect(answers.answer("control", "observe", window) == .string("missed"))
        #expect(answers.answer("control", "observe", window) == .string("missed"), "the reaction is skipped")
        #expect(answers.answer("control", "raise", element) == .bool(true))
        #expect(answers.answer("control", "observe", window) == .string("landed"))
        #expect(answers.answer("control", "observe", window) == .string("landed"), "and it stays")
        #expect(answers.divergences.isEmpty)
    }

    @Test("Reactions belong to one switch attempt: the next one starts from the recorded answers (08-12)")
    func reactionsPerAttempt() {
        let window: JSONValue = .object(["window": .int(3), "pid": .int(5)])
        let pid: JSONValue = .object(["pid": .int(5)])
        func observed(_ onScreen: Bool) -> JSONValue {
            .object(["onScreen": .bool(onScreen), "covered": .bool(false), "visibleSpaces": .array([]),
                     "windowSpaces": .array([])])
        }
        let calls = [
            TraceCall(seq: 1, tNs: 1, seam: "control", function: "isRunning", args: pid, result: .bool(true)),
            TraceCall(seq: 2, tNs: 2, seam: "control", function: "observe", args: window, result: observed(false)),
            TraceCall(seq: 3, tNs: 3, seam: "control", function: "raise", args: .object(["element": .string("e1")]),
                      result: .bool(true)),
            TraceCall(seq: 4, tNs: 4, seam: "control", function: "observe", args: window, result: observed(true),
                      after: "raise:e1")
        ]
        let elements = ReplayElements()
        var now: UInt64 = 0
        let answers = ReplayAnswers(calls: calls, now: { now }, boundary: { .max }, advance: { now = $0 })
        let control = ReplayWindowControl(answers: answers, elements: elements)
        #expect(control.isRunning(5))
        #expect(!control.observe(3, pid: 5).onScreen)
        control.raise(elements.element("e1"))
        #expect(control.observe(3, pid: 5).onScreen, "the first attempt raised")
        #expect(control.isRunning(5))
        #expect(!control.observe(3, pid: 5).onScreen, "the second attempt has not")
    }

    @Test("A second attempt that raises the same element gets its own recorded answers (08-13)")
    func reactionsStayWithTheirAttempt() {
        let window: JSONValue = .object(["window": .int(3), "pid": .int(5)])
        let pid: JSONValue = .object(["pid": .int(5)]), element: JSONValue = .object(["element": .string("e1")])
        func call(_ time: UInt64, _ function: String, _ args: JSONValue, _ result: JSONValue,
                  after: String? = nil) -> TraceCall {
            TraceCall(seq: Int(time), tNs: time, seam: "control", function: function, args: args, result: result,
                      after: after)
        }
        var now: UInt64 = 0
        let answers = ReplayAnswers(calls: [
            call(1, "isRunning", pid, .bool(true)), call(2, "raise", element, .bool(true)),
            call(3, "observe", window, .string("landed"), after: "raise:e1"),
            call(10, "isRunning", pid, .bool(true)), call(11, "raise", element, .bool(true)),
            call(12, "observe", window, .string("missed"))
        ], now: { now }, boundary: { now < 9 ? 9 : .max }, advance: { now = $0 }) // the second request arrives at 9
        for expected in ["landed", "missed"] {
            answers.beginAttempt()
            _ = answers.answer("control", "isRunning", pid)
            _ = answers.answer("control", "raise", element)
            #expect(answers.answer("control", "observe", window) == .string(expected))
            now = 9
        }
        #expect(answers.divergences.isEmpty)
    }

    /// The store holds candidate 9; the user opens the switcher, `during` happens while Option is held, then the
    /// request arrives.
    private func requestAfterHold(_ during: [TraceLine]) throws -> ReplaySession {
        let bounds = TraceRect(CGRect(x: 0, y: 0, width: 400, height: 300))
        let tree = TraceTree(excludedPID: 1, apps: [TraceTree.App(pid: 5, name: "com.example.app", hidden: false)],
                             windows: [TraceTree.Window(id: 9, pid: 5, title: TraceTitle(len: 1, h: "t:01"),
                                                        element: nil, state: "elsewhere", bounds: bounds, lastSeen: 1)],
                             recency: [9], terminated: [:], destroyed: [:], spaces: nil)
        let lines: [TraceLine] = [
            .checkpoint(TraceCheckpoint(seq: 1, tNs: 0, clock: 10, tracker: "resume", tree: tree)),
            .notif(TraceNotification(seq: 2, tNs: 1_000, name: .switcherOpened))
        ] + during + [.switchStep(TraceSwitch(seq: 90, tNs: 9_000_000, phase: "request", window: 9, pid: 5,
                                              placement: "elsewhere"))]
        let session = try ReplaySession(lines: lines, requests: .session)
        #expect(session.play())
        return session
    }

    @Test("A session request uses the list from when the switcher opened, as the app does (08-12)")
    func sessionKeepsItsList() throws {
        let fact = try JSONValue(encoding: TraceAXWindow(id: 9, pid: 5, title: TraceTitle(len: 1, h: "t:01"),
                                                         minimized: false, element: "e9"))
        let confirmed = try requestAfterHold([
            .notif(TraceNotification(seq: 3, tNs: 2_000_000, name: .axNotification, pid: 5,
                                     axName: "focusedWindowChanged", element: "e9")),
            .call(TraceCall(seq: 4, tNs: 2_100_000, seam: "facts", function: "fact",
                            args: .object(["element": .string("e9"), "pid": .int(5)]), result: fact))
        ])
        #expect(confirmed.store.snapshot.windows[9]?.membership.element != nil, "the store learned the element")
        #expect(confirmed.reports.count == 1)
        #expect(confirmed.reports.first?.offered == nil, "the open list still has the candidate")

        let removed = try requestAfterHold([
            .call(TraceCall(seq: 3, tNs: 2_000, seam: "facts", function: "liveWindowIDs", result: .array([.int(50)])))
        ])
        #expect(removed.store.snapshot.windows[9] == nil)
        #expect(removed.notListed.isEmpty)
        #expect(removed.reports.map(\.window) == [9], "a window that closed meanwhile can still be chosen")
    }

    @Test("Inputs faster than the worker: an answer after the next input is still served, in order")
    func burst() {
        let calls = [5, 6].enumerated().map { index, time in
            TraceCall(seq: index, tNs: UInt64(time), seam: "workspace", function: "runningAppPIDs",
                      result: .array([.int(Int64(index))]))
        }
        let facts = ReplayWindowFacts(calls: calls, elements: ReplayElements(), clock: EvidenceClock(),
                                      now: { 1 }, boundary: { 2 })
        #expect(facts.runningAppPIDs() == [0])
        #expect(facts.runningAppPIDs() == [1])
        #expect(facts.divergences.isEmpty)
    }

    @Test("Facts come back with the replay's own stamps, in call order")
    func stamps() throws {
        let clock = EvidenceClock(startingAt: 100)
        let row = TraceCGRow(id: 1, pid: 5, layer: 0, bounds: TraceRect(CGRect(x: 0, y: 0, width: 400, height: 300)),
                             onScreen: true, alpha: 1, title: TraceTitle(len: 0, h: ""))
        let calls = [
            TraceCall(seq: 1, tNs: 1, seam: "facts", function: "cgSample",
                      result: try JSONValue(encoding: TraceCGSample(ids: [1, 2], rows: [row]))),
            TraceCall(seq: 2, tNs: 2, seam: "facts", function: "axWindows", args: .object(["pid": .int(5)]),
                      result: try JSONValue(encoding: [TraceAXWindow(id: 1, pid: 5, title: TraceTitle(len: 3, h: "t:01"),
                                                                     minimized: false, element: "e1")]))
        ]
        let facts = ReplayWindowFacts(calls: calls, elements: ReplayElements(), clock: clock,
                                      now: { 0 }, boundary: { .max })
        let sample = try #require(facts.cgSample())
        #expect(sample.stamp == 101)
        #expect(sample.ids == [1, 2], "an unparsed ID still counts as alive")
        let windows = try #require(facts.axWindows(of: AppFact(pid: 5, name: "x", isHidden: false, stamp: 0)))
        #expect(windows.map(\.stamp) == [102])
        #expect(windows.first?.title == "t:01")
    }

    // MARK: Production seams

    @Test("A store stamps events with its injected clock, not the shared one")
    func injectedClock() {
        let clock = EvidenceClock(startingAt: 500)
        let store = WindowStore(tree: WindowTree(excludedPID: 1), clock: clock)
        store.send(.appLaunched(AppFact(pid: 7, name: "x", isHidden: false, stamp: 1)))
        store.send(.appTerminated(7))
        #expect(clock.current == 502)
        #expect(store.snapshot.terminated[7] == 502)
    }

    @Test("A tracker built from a scheduler settles one second after a Space change")
    func trackerSettleDelay() {
        let scheduler = VirtualScheduler()
        let facts = StubFacts()
        facts.cg = [TreeFacts.cg(1, pid: 4001)]
        facts.apps = [TreeFacts.app(4001)]
        let tracker = WindowTracker(accessibilityService: MockAccessibilityService(), store: WindowStore(excludedPID: 1),
                                    registrar: MockAXObserverRegistrar(), facts: facts, runningAppPIDs: { [4001] },
                                    notificationCenter: NotificationCenter(), appCenter: NotificationCenter(),
                                    log: { _ in }, scheduler: scheduler)
        tracker.startTracking()
        scheduler.drain()
        tracker.spaceOrWakeChanged()
        scheduler.run(until: scheduler.nowNs)
        #expect(scheduler.nextDue(after: scheduler.nowNs) == scheduler.nowNs + 1_000_000_000)
        tracker.stopTracking()
    }

    @Test("A switcher built from a scheduler runs and delivers on it, on virtual time")
    func switcherOnScheduler() {
        let scheduler = VirtualScheduler()
        let control = RecordingWindowControl()
        let element = TreeFacts.element(3)
        control.tag(element, "W3", id: 3)
        let switcher = WindowSwitcher(control: control, log: { _ in }, scheduler: scheduler)
        var info = WindowInfoFactory.make(windowID: 3, ownerPID: 10, placement: .onCurrentSpace)
        info.axElement = element
        var outcomes: [SwitchOutcome] = []
        switcher.switchTo(info, onFronted: {}) { outcomes.append($0.outcome) }
        #expect(outcomes.isEmpty, "nothing runs on the caller's thread")
        #expect(scheduler.drain())
        #expect(outcomes == [.switched])
        #expect(switcher.switchNow(info) == .switched)
    }

    @Test("The app's scheduler runs lanes on their queues")
    func dispatchScheduler() async {
        let scheduler = DispatchScheduler.shared
        let onMain = await withCheckedContinuation { continuation in
            scheduler.after(0.01, on: .main)({ continuation.resume(returning: Thread.isMainThread) })
        }
        let offMain = await withCheckedContinuation { continuation in
            scheduler.executor(.tracker)({ continuation.resume(returning: !Thread.isMainThread) })
        }
        #expect(onMain)
        #expect(offMain)
    }

    // MARK: Helpers

    /// Window 1 confirmed elsewhere, 2 minimized, 3 a candidate of a hidden app; one terminated app, one tombstone.
    static func sampleTree() -> TraceTree {
        let bounds = TraceRect(CGRect(x: 10, y: 20, width: 400, height: 300))
        return TraceTree(
            excludedPID: 1,
            apps: [TraceTree.App(pid: 501, name: "com.apple.TextEdit", hidden: false),
                   TraceTree.App(pid: 502, name: "com.google.Chrome", hidden: true)],
            windows: [
                TraceTree.Window(id: 1, pid: 501, title: TraceTitle(len: 6, h: "t:aa01"), element: "e1",
                                 state: "elsewhere", bounds: bounds, lastSeen: 40),
                TraceTree.Window(id: 2, pid: 501, title: TraceTitle(len: 6, h: "t:aa02"), element: "e2",
                                 state: "minimized", bounds: bounds, lastSeen: 42),
                TraceTree.Window(id: 3, pid: 502, title: TraceTitle(len: 0, h: ""), element: nil,
                                 state: "onCurrentSpace", bounds: bounds, lastSeen: 41)
            ],
            recency: [2, 1, 3], terminated: ["777": 30], destroyed: ["9": 31],
            spaces: TraceSpaces(SpaceSnapshot(visible: [1], membership: [1: [2], 2: [1]])))
    }
}
