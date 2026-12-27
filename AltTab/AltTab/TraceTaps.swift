#if DEBUG
import Cocoa
import ApplicationServices

// MARK: - Seam decorators (08-02)

// Each decorator calls the real seam, then hands the recorder the call's values; the recorder encodes them on its
// own queue. Same answers, same threads: the app behaves exactly as without them.

private func elapsed(since start: UInt64) -> UInt64 {
    DispatchTime.now().uptimeNanoseconds - start
}

/// Records every facts call (`seam: facts`).
final class TracingWindowFacts: WindowFactsProviding {
    private let base: WindowFactsProviding
    private let recorder: TraceRecorder

    init(wrapping base: WindowFactsProviding, recorder: TraceRecorder) {
        self.base = base
        self.recorder = recorder
    }

    private func traced<T>(_ function: String, args: JSONValue? = nil, call: () -> T,
                           result: @escaping (T, TraceEncoder) -> JSONValue) -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = call()
        recorder.recordCall(seam: "facts", fn: function, durationNs: elapsed(since: start)) { encoder in
            (args, result(value, encoder))
        }
        return value
    }

    private static func optional<T>(_ value: T?, _ encode: (T) -> JSONValue) -> JSONValue {
        value.map(encode) ?? .null
    }

    func runningApps() -> [AppFact] {
        traced("runningApps", call: base.runningApps, result: { apps, enc in TraceEncoder.json(apps.map(enc.app)) })
    }

    func app(pid: pid_t) -> AppFact? {
        traced("app", args: TraceEncoder.pidArgs(pid), call: { base.app(pid: pid) },
               result: { app, enc in Self.optional(app) { TraceEncoder.json(enc.app($0)) } })
    }

    func cgSample() -> CGSample? {
        traced("cgSample", call: base.cgSample, result: { sample, enc in
            Self.optional(sample) {
                TraceEncoder.json(TraceCGSample(ids: $0.ids.sorted(), rows: $0.rows.map(enc.cgRow)))
            }
        })
    }

    func liveWindowIDs() -> (ids: Set<CGWindowID>, stamp: UInt64)? {
        traced("liveWindowIDs", call: base.liveWindowIDs,
               result: { live, _ in Self.optional(live) { TraceEncoder.json($0.ids.sorted()) } })
    }

    func spaceSnapshot() -> SpaceSnapshot? {
        traced("spaceSnapshot", call: base.spaceSnapshot,
               result: { spaces, _ in Self.optional(spaces) { TraceEncoder.json(TraceSpaces($0)) } })
    }

    func axWindows(of app: AppFact) -> [AXWindowFact]? {
        traced("axWindows", args: TraceEncoder.pidArgs(app.pid), call: { base.axWindows(of: app) },
               result: { windows, enc in Self.optional(windows) { TraceEncoder.json($0.map(enc.axWindow)) } })
    }

    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? {
        let start = DispatchTime.now().uptimeNanoseconds
        let fact = base.fact(for: element, pid: pid)
        recorder.recordCall(seam: "facts", fn: "fact", durationNs: elapsed(since: start)) { enc in
            (.object(["element": .string(enc.token(element)), "pid": .int(Int64(pid))]),
             Self.optional(fact) { TraceEncoder.json(enc.axWindow($0)) })
        }
        return fact
    }

    func focusedWindow(of pid: pid_t) -> AXWindowFact? {
        traced("focusedWindow", args: TraceEncoder.pidArgs(pid), call: { base.focusedWindow(of: pid) },
               result: { fact, enc in Self.optional(fact) { TraceEncoder.json(enc.axWindow($0)) } })
    }

    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact] {
        traced("discoverWindows", args: TraceEncoder.pidArgs(app.pid),
               call: { base.discoverWindows(of: app, excluding: excluding) },
               result: { windows, enc in TraceEncoder.json(windows.map(enc.axWindow)) })
    }

    /// The tracker's running-app list (`seam: workspace`).
    static func runningAppPIDs(_ base: @escaping () -> [pid_t], recorder: TraceRecorder) -> () -> [pid_t] {
        {
            let pids = base()
            recorder.recordCall(seam: "workspace", fn: "runningAppPIDs") { _ in (nil, TraceEncoder.json(pids)) }
            return pids
        }
    }
}

/// `SwitchObservation` as data.
struct TraceObservation: Codable, Equatable {
    var frontPID: Int32?
    var focusedWindow: UInt32?
    var mainWindow: UInt32?
    var onScreen: Bool
    var covered: Bool
    var visibleSpaces: [UInt64]
    var windowSpaces: [UInt64]

    init(_ observation: SwitchObservation) {
        frontPID = observation.frontPID
        focusedWindow = observation.focusedWindow
        mainWindow = observation.mainWindow
        onScreen = observation.onScreen
        covered = observation.covered
        visibleSpaces = observation.visibleSpaces
        windowSpaces = observation.windowSpaces
    }

    var observation: SwitchObservation {
        SwitchObservation(frontPID: frontPID, focusedWindow: focusedWindow, mainWindow: mainWindow, onScreen: onScreen,
                          covered: covered, visibleSpaces: visibleSpaces, windowSpaces: windowSpaces)
    }
}

/// Records every window-control call (`seam: control`): reads, writes and their raw results.
final class TracingWindowControl: WindowControlling {
    private typealias Args = (TraceEncoder) -> JSONValue?

    private let base: WindowControlling
    private let recorder: TraceRecorder

    init(wrapping base: WindowControlling, recorder: TraceRecorder) {
        self.base = base
        self.recorder = recorder
    }

    /// Calls the seam and records it; `args` and `result` are built on the recorder queue.
    private func traced<T>(_ function: String, args: @escaping Args, call: () -> T,
                           result: @escaping (T, TraceEncoder) -> JSONValue) -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = call()
        recorder.recordCall(seam: "control", fn: function, durationNs: elapsed(since: start)) { enc in
            (args(enc), result(value, enc))
        }
        return value
    }

    private func flag(_ function: String, args: @escaping Args, call: () -> Bool) -> Bool {
        traced(function, args: args, call: call, result: { value, _ in .bool(value) })
    }

    private static func pid(_ pid: pid_t) -> Args { { _ in TraceEncoder.pidArgs(pid) } }

    private static func element(_ element: AXUIElement) -> Args {
        { enc in .object(["element": .string(enc.token(element))]) }
    }

    private static func window(_ id: CGWindowID, pid: pid_t) -> Args {
        { _ in .object(["window": .int(Int64(id)), "pid": .int(Int64(pid))]) }
    }

    private static func number<T: BinaryInteger>(_ value: T?) -> JSONValue {
        value.map { .int(Int64(truncatingIfNeeded: $0)) } ?? .null
    }

    func isRunning(_ pid: pid_t) -> Bool { flag("isRunning", args: Self.pid(pid), call: { base.isRunning(pid) }) }
    func isAppHidden(_ pid: pid_t) -> Bool { flag("isAppHidden", args: Self.pid(pid), call: { base.isAppHidden(pid) }) }
    @discardableResult func unhide(_ pid: pid_t) -> Bool {
        flag("unhide", args: Self.pid(pid), call: { base.unhide(pid) })
    }
    func activate(_ pid: pid_t) -> Bool { flag("activate", args: Self.pid(pid), call: { base.activate(pid) }) }

    func reopen(_ pid: pid_t, stillWanted: @escaping () -> Bool) -> Bool {
        flag("reopen", args: Self.pid(pid), call: { base.reopen(pid, stillWanted: stillWanted) })
    }

    func acquireElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        traced("acquireElement", args: Self.window(windowID, pid: pid),
               call: { base.acquireElement(for: windowID, pid: pid) },
               result: { element, enc in element.map { .string(enc.token($0)) } ?? .null })
    }

    func windowID(of element: AXUIElement) -> CGWindowID? {
        traced("windowID", args: Self.element(element), call: { base.windowID(of: element) },
               result: { id, _ in Self.number(id) })
    }

    func elementPID(_ element: AXUIElement) -> pid_t? {
        traced("elementPID", args: Self.element(element), call: { base.elementPID(element) },
               result: { pid, _ in Self.number(pid) })
    }

    func isMinimized(_ element: AXUIElement) -> Bool {
        flag("isMinimized", args: Self.element(element), call: { base.isMinimized(element) })
    }

    func unminimize(_ element: AXUIElement) -> Bool {
        flag("unminimize", args: Self.element(element), call: { base.unminimize(element) })
    }

    func frontProcess(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        traced("frontProcess", args: Self.window(windowID, pid: pid), call: { base.frontProcess(windowID, pid: pid) },
               result: { attempt, _ in
            switch attempt {
            case .unavailable: return .string("unavailable")
            case .ran(let detail): return .object(["ran": .string(detail)])
            }
        })
    }

    func makeKey(_ windowID: CGWindowID, pid: pid_t) -> String {
        traced("makeKey", args: Self.window(windowID, pid: pid), call: { base.makeKey(windowID, pid: pid) },
               result: { codes, _ in .string(codes) })
    }

    @discardableResult func raise(_ element: AXUIElement) -> Bool {
        flag("raise", args: Self.element(element), call: { base.raise(element) })
    }

    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation {
        traced("observe", args: Self.window(windowID, pid: pid), call: { base.observe(windowID, pid: pid) },
               result: { sample, _ in TraceEncoder.json(TraceObservation(sample)) })
    }

    func inputContext(windowID: CGWindowID) -> String {
        traced("inputContext", args: { _ in .object(["window": .int(Int64(windowID))]) },
               call: { base.inputContext(windowID: windowID) }, result: { text, _ in .string(text) })
    }

    func activeSpace() -> UInt64? {
        traced("activeSpace", args: { _ in nil }, call: base.activeSpace, result: { space, _ in Self.number(space) })
    }

    func restoreFront(_ pid: pid_t, ofSpace space: UInt64) -> Int32? {
        traced("restoreFront", args: { _ in .object(["pid": .int(Int64(pid)), "space": Self.number(space)]) },
               call: { base.restoreFront(pid, ofSpace: space) }, result: { code, _ in Self.number(code) })
    }
}
#endif
