import Cocoa
import ApplicationServices
@testable import AltTab

/// Maps trace element tokens (`"e17"`) to distinct fake elements and back (identity kept: same token, same element).
final class ReplayElements {
    private var byToken: [String: AXUIElement] = [:]
    private var tokens: [(AXUIElement, String)] = []

    func element(_ token: String) -> AXUIElement {
        if let element = byToken[token] { return element }
        // An app element of a fake PID: distinct per token, comparable with CFEqual, no IPC.
        let element = AXUIElementCreateApplication(800_000 + Int32(tokens.count))
        byToken[token] = element
        tokens.append((element, token))
        return element
    }

    func token(_ element: AXUIElement) -> String? {
        tokens.first { CFEqual($0.0, element) }?.1
    }
}

/// Serves recorded answers for the facts seam (and the workspace's running-app list) to real tracker code (08-01).
///
/// Matching, by `(seam, fn, args)`: our code makes a call at virtual time `now`, while the next input (a
/// notification) or the next scheduled work is due at `boundary`. The answer is the earliest unused recorded answer
/// in `[now, boundary)` (a recorded answer comes a little after its cause: worker latency), else the latest recorded
/// one before `boundary` (the same question asked again). No recorded answer at all is a divergence. Order of calls
/// is never matched: one extra read by a refactor does not break a fixture.
final class ReplayWindowFacts: WindowFactsProviding {

    private struct Answer {
        let tNs: UInt64
        let result: JSONValue?
        var used = false
    }

    private var answers: [String: [Answer]] = [:]
    private var callsByFn: [String: [TraceCall]] = [:]
    private let elements: ReplayElements
    private let clock: EvidenceClock
    private let now: () -> UInt64
    private let boundary: () -> UInt64

    /// Calls that had no recorded answer, with the nearest recorded calls of the same function.
    private(set) var divergences: [String] = []
    /// Every call made, `seam.fn args` (determinism checks).
    private(set) var made: [String] = []

    init(calls: [TraceCall], elements: ReplayElements, clock: EvidenceClock,
         now: @escaping () -> UInt64, boundary: @escaping () -> UInt64) {
        self.elements = elements
        self.clock = clock
        self.now = now
        self.boundary = boundary
        for call in calls.sorted(by: { ($0.tNs, $0.seq) < ($1.tNs, $1.seq) }) {
            answers[Self.key(call.seam, call.function, call.args), default: []].append(Answer(tNs: call.tNs, result: call.result))
            callsByFn["\(call.seam).\(call.function)", default: []].append(call)
        }
    }

    static func key(_ seam: String, _ fn: String, _ args: JSONValue?) -> String {
        "\(seam).\(fn) \(args?.canonical ?? "")"
    }

    /// The recorded result (`.null` when macOS answered nothing), or nil on a divergence.
    func answer(_ seam: String = "facts", _ fn: String, _ args: JSONValue? = nil) -> JSONValue? {
        let key = Self.key(seam, fn, args)
        made.append(key)
        let time = now(), limit = boundary()
        if let index = answers[key]?.firstIndex(where: { !$0.used && $0.tNs >= time && $0.tNs < limit }) {
            answers[key]?[index].used = true
            return answers[key]?[index].result ?? .null
        }
        if let latest = answers[key]?.last(where: { $0.tNs < limit }) { return latest.result ?? .null }
        divergences.append(describeDivergence(seam, fn, args, at: time))
        return nil
    }

    private func describeDivergence(_ seam: String, _ fn: String, _ args: JSONValue?, at time: UInt64) -> String {
        let nearest = (callsByFn["\(seam).\(fn)"] ?? [])
            .sorted { Self.distance($0.tNs, time) < Self.distance($1.tNs, time) }
            .prefix(3)
            .map { "\($0.args?.canonical ?? "") @\(Self.seconds($0.tNs))s" }
        let near = nearest.isEmpty ? "never recorded" : "nearest: " + nearest.joined(separator: ", ")
        return "\(seam).\(fn) \(args?.canonical ?? "") at \(Self.seconds(time))s: no recorded answer (\(near))"
    }

    private static func distance(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 { lhs > rhs ? lhs - rhs : rhs - lhs }

    static func seconds(_ ns: UInt64) -> String { String(format: "%.3f", Double(ns) / 1e9) }

    private func decoded<T: Decodable>(_ fn: String, _ args: JSONValue? = nil, as type: T.Type) -> T? {
        guard let value = answer("facts", fn, args), value != .null else { return nil }
        guard let result = try? value.decode(type) else {
            divergences.append("facts.\(fn): recorded result does not decode as \(type)")
            return nil
        }
        return result
    }

    private static func pidArgs(_ pid: pid_t) -> JSONValue { .object(["pid": .int(Int64(pid))]) }

    private func app(_ app: TraceApp) -> AppFact {
        AppFact(pid: app.pid, name: app.name, isHidden: app.hidden, stamp: clock.tick())
    }

    private func window(_ window: TraceAXWindow) -> AXWindowFact {
        AXWindowFact(id: window.id, pid: window.pid, title: window.title.text, isMinimized: window.minimized,
                     element: elements.element(window.element), stamp: clock.tick())
    }

    // MARK: Workspace

    func runningAppPIDs() -> [pid_t] {
        guard let value = answer("workspace", "runningAppPIDs"), value != .null else { return [] }
        return (try? value.decode([Int32].self)) ?? []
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
        decoded("spaceSnapshot", as: TraceSpaces.self)?.snapshot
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
