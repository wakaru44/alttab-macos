import Cocoa
import ApplicationServices
@testable import AltTab

/// The facts seam (and the workspace's running-app list) answered from a trace (08-01). Matching: `ReplayAnswers`.
final class ReplayWindowFacts: WindowFactsProviding {

    let answers: ReplayAnswers
    private let elements: ReplayElements
    private let clock: EvidenceClock

    init(answers: ReplayAnswers, elements: ReplayElements, clock: EvidenceClock) {
        self.answers = answers
        self.elements = elements
        self.clock = clock
    }

    /// A facts seam over its own matcher (harness tests).
    convenience init(calls: [TraceCall], elements: ReplayElements, clock: EvidenceClock,
                     now: @escaping () -> UInt64, boundary: @escaping () -> UInt64) {
        self.init(answers: ReplayAnswers(calls: calls, now: now, boundary: boundary), elements: elements, clock: clock)
    }

    var divergences: [String] { answers.divergences }
    var made: [String] { answers.made }

    private func decoded<T: Decodable>(_ fn: String, _ args: JSONValue? = nil, as type: T.Type) -> T? {
        answers.decoded("facts", fn, args, as: type)
    }

    private static func pidArgs(_ pid: pid_t) -> JSONValue { .object(["pid": .int(Int64(pid))]) }

    private func app(_ app: TraceApp) -> AppFact {
        AppFact(pid: app.pid, name: app.name, isHidden: app.hidden, stamp: clock.tick())
    }

    private func window(_ window: TraceAXWindow) -> AXWindowFact {
        AXWindowFact(id: window.id, pid: window.pid, title: window.title.text, isMinimized: window.minimized,
                     element: elements.element(window.element), isWindow: window.isWindow, stamp: clock.tick())
    }

    // MARK: Workspace

    func runningAppPIDs() -> [pid_t] {
        answers.decoded("workspace", "runningAppPIDs", as: [Int32].self) ?? []
    }

    // MARK: WindowFactsProviding

    func runningApps() -> [AppFact] {
        (decoded("runningApps", as: [TraceApp].self) ?? []).map(app)
    }

    func app(pid: pid_t) -> AppFact? {
        decoded("app", Self.pidArgs(pid), as: TraceApp.self).map(app)
    }

    func cgSample() -> CGSample? {
        // Stamped before the call, as the system adapter does.
        let stamp = clock.tick()
        guard let sample = decoded("cgSample", as: TraceCGSample.self) else { return nil }
        return CGSample(stamp: stamp, ids: Set(sample.ids), rows: sample.rows.map { $0.fact })
    }

    func liveWindowIDs() -> (ids: Set<CGWindowID>, stamp: UInt64)? {
        let stamp = clock.tick()
        guard let ids = decoded("liveWindowIDs", as: [UInt32].self), !ids.isEmpty else { return nil }
        return (Set(ids), stamp)
    }

    func spaceSnapshot() -> SpaceSnapshot? {
        // Stamped before the call, as the system adapter does.
        let stamp = clock.tick()
        return decoded("spaceSnapshot", as: TraceSpaces.self)?.snapshot(stamp: stamp)
    }

    func axWindows(of app: AppFact) -> [AXWindowFact]? {
        decoded("axWindows", Self.pidArgs(app.pid), as: [TraceAXWindow].self)?.map(window)
    }

    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? {
        let token = elements.token(element) ?? "unknown"
        let args: JSONValue = .object(["element": .string(token), "pid": .int(Int64(pid))])
        return decoded("fact", args, as: TraceAXWindow.self).map(window)
    }

    func focusedWindow(of pid: pid_t) -> AXWindowFact? {
        decoded("focusedWindow", Self.pidArgs(pid), as: TraceAXWindow.self).map(window)
    }

    /// Keyed by PID only: `excluding` depends on our store, so it is applied here, not matched.
    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact] {
        (decoded("discoverWindows", Self.pidArgs(app.pid), as: [TraceAXWindow].self) ?? [])
            .filter { !excluding.contains($0.id) }
            .map(window)
    }
}
