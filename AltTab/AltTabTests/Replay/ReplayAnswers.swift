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

/// Serves recorded answers of every seam to real code (08-01, shared by facts and control in 08-02).
///
/// Matching, by `(seam, fn, args)`: our code makes a call at virtual time `now`, while the next input (a
/// notification or a switch request) or the next scheduled work is due at `boundary`. The answer is the earliest
/// unused recorded answer in `[now, boundary)` (a recorded answer comes a little after its cause: worker latency),
/// else the latest recorded one before `boundary` (the same question asked again), else the earliest unused one after
/// `now` (inputs that arrived faster than the worker answered). Serving an answer from the window moves virtual
/// time to when it was recorded, so deadlines (switch rounds) see the time macOS took. No recorded answer at all
/// is a divergence. Order of calls is never matched: one extra read by a refactor does not break a fixture.
///
/// Reactions (08-08): an answer with `after` is macOS's reaction to a control call the recorded run never made. It
/// is invisible until our code makes that call; from then on it replaces the answers without `after` for the same
/// question. Code that never makes the call replays exactly what was recorded. `after` names the function and what it
/// was called on: an element (`raise:e17`) or a window (`makeKey:53732`). It holds for one switch attempt: the call must be of
/// this attempt, and the reaction lies between the recorded start of its attempt and the next one's (08-12, 08-13).
final class ReplayAnswers {

    private struct Answer {
        let tNs: UInt64
        let result: JSONValue?
        /// `seam.fn` that must have been called first.
        let after: String?
        /// When the recorded attempt it belongs to starts, and when the next one does (reactions).
        var attempt: Range<UInt64> = 0..<UInt64.max
        var used = false
    }

    private var answers: [String: [Answer]] = [:]
    private var callsByFn: [String: [TraceCall]] = [:]
    private let now: () -> UInt64
    private let boundary: () -> UInt64
    private let advance: (UInt64) -> Void

    /// Calls that had no recorded answer, with the nearest recorded calls of the same function.
    private(set) var divergences: [String] = []
    /// Every call made, `seam.fn args` (determinism checks).
    private(set) var made: [String] = []
    /// What this switch attempt has called, `seam.fn:target`.
    private var called: Set<String> = []

    init(calls: [TraceCall], now: @escaping () -> UInt64, boundary: @escaping () -> UInt64,
         advance: @escaping (UInt64) -> Void = { _ in }) {
        self.now = now
        self.boundary = boundary
        self.advance = advance
        // A switch attempt starts with `isRunning`.
        let starts = calls.filter { $0.seam == "control" && $0.function == "isRunning" }.map(\.tNs).sorted()
        for call in calls.sorted(by: { ($0.tNs, $0.seq) < ($1.tNs, $1.seq) }) {
            answers[Self.key(call.seam, call.function, call.args), default: []]
                .append(Answer(tNs: call.tNs, result: call.result, after: call.after.map { "control.\($0)" },
                               attempt: (starts.last { $0 <= call.tNs } ?? 0)..<(starts.first { $0 > call.tNs } ?? .max)))
            callsByFn["\(call.seam).\(call.function)", default: []].append(call)
        }
    }

    static func key(_ seam: String, _ fn: String, _ args: JSONValue?) -> String {
        "\(seam).\(fn) \(args?.canonical ?? "")"
    }

    /// A new switch attempt starts: no reaction to an earlier one applies any more.
    func beginAttempt() { called.removeAll() }

    /// The recorded result (`.null` when macOS answered nothing), or nil on a divergence.
    func answer(_ seam: String, _ fn: String, _ args: JSONValue? = nil) -> JSONValue? {
        let key = Self.key(seam, fn, args)
        made.append(key)
        if case .object(let fields)? = args {
            if case .string(let token)? = fields["element"] { called.insert("\(seam).\(fn):\(token)") }
            if case .int(let window)? = fields["window"] { called.insert("\(seam).\(fn):\(window)") }
        }
        let time = now(), limit = boundary()
        let isReaction = { [called] (answer: Answer) in
            (answer.after.map(called.contains) ?? false) && answer.attempt.contains(time)
        }
        let reacted = answers[key]?.contains(where: isReaction) ?? false
        let eligible = { (answer: Answer) in reacted ? isReaction(answer) : answer.after == nil }
        if let index = answers[key]?.firstIndex(where: { eligible($0) && !$0.used && $0.tNs >= time && $0.tNs < limit }),
           let answer = answers[key]?[index] {
            answers[key]?[index].used = true
            advance(answer.tNs)
            return answer.result ?? .null
        }
        if let latest = answers[key]?.last(where: { eligible($0) && $0.tNs < limit }) { return latest.result ?? .null }
        // A burst of inputs faster than the worker (six AX title changes in 0.7 ms, answers 5 ms later, founder
        // trace 2026-12-27): the answer comes after the next input. Take the earliest unused one, without moving
        // virtual time past that input.
        if let index = answers[key]?.firstIndex(where: { eligible($0) && !$0.used && $0.tNs >= time }),
           let answer = answers[key]?[index] {
            answers[key]?[index].used = true
            return answer.result ?? .null
        }
        divergences.append(describeDivergence(seam, fn, args, at: time))
        return nil
    }

    /// The recorded result decoded; nil on a divergence, a recorded null, or a result that does not decode.
    func decoded<T: Decodable>(_ seam: String, _ fn: String, _ args: JSONValue? = nil, as type: T.Type) -> T? {
        guard let value = answer(seam, fn, args), value != .null else { return nil }
        guard let result = try? value.decode(type) else {
            divergences.append("\(seam).\(fn): recorded result does not decode as \(type)")
            return nil
        }
        return result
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
}
