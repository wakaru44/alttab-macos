import ApplicationServices
import Foundation
import Testing
@testable import AltTab

/// One committed fixture: `Fixtures/<slug>/` with `trace.jsonl`, `expect.json` and `README.md` (08-01, ADR 0005).
struct Fixture: Sendable, CustomTestStringConvertible {
    let slug: String
    let folder: URL

    var testDescription: String { slug }

    /// Every fixture folder in the test bundle, by slug.
    static let all: [Fixture] = {
        guard let root = Bundle(for: FixtureBundleToken.self).url(forResource: "Fixtures", withExtension: nil),
              let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return entries
            .filter { folder in
                ["trace.jsonl", "trace.jsonl.gz"].contains {
                    FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
                }
            }
            .map { Fixture(slug: $0.lastPathComponent, folder: $0) }
            .sorted { $0.slug < $1.slug }
    }()

    /// `trace.jsonl`, or `trace.jsonl.gz` (imported recorded traces).
    func lines() throws -> [TraceLine] {
        let plain = folder.appendingPathComponent("trace.jsonl")
        if FileManager.default.fileExists(atPath: plain.path) { return try TraceFile.decode(Data(contentsOf: plain)) }
        let packed = try Data(contentsOf: folder.appendingPathComponent("trace.jsonl.gz"))
        guard let data = Gzip.decompress(packed) else { throw TraceError.badLine(0, "trace.jsonl.gz is not gzip") }
        return try TraceFile.decode(data)
    }

    func expectation() throws -> FixtureExpectation {
        try JSONDecoder().decode(FixtureExpectation.self,
                                 from: Data(contentsOf: folder.appendingPathComponent("expect.json")))
    }

    /// The README's first sentence of what the founder saw (failure messages).
    var summary: String {
        let text = (try? String(contentsOf: folder.appendingPathComponent("README.md"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").first { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty && !trimmed.hasPrefix("#")
        }.map(String.init) ?? "(no README)"
    }

    /// Replays the trace and checks the expectation.
    func replay() throws -> FixtureResult {
        try replay(lines())
    }

    /// Replays already decoded lines (repeated runs decode the trace once).
    func replay(_ lines: [TraceLine]) throws -> FixtureResult {
        let expectation = try expectation()
        let session = try ReplaySession(lines: lines, requests: expectation.requests ?? .session)
        let finished = session.play()
        return FixtureResult(session: session, finished: finished, expectation: expectation)
    }
}

private final class FixtureBundleToken {}

/// `expect.json`: outcomes, not call sequences.
struct FixtureExpectation: Decodable {
    struct Store: Decodable {
        var contains: [UInt32]?
        var absent: [UInt32]?
        /// Windows that must never leave the store during the replay (removal by absence is the bug).
        var neverRemoved: [UInt32]?
        /// Window ID → `onCurrentSpace`, `minimized`, `appHidden` or `elsewhere`.
        var placement: [String: String]?
        /// Window ID → the element token the store holds for it at the end.
        var element: [String: String]?

        private enum CodingKeys: String, CodingKey {
            case contains, absent, neverRemoved = "never_removed", placement, element
        }
    }

    /// One switch report, in request order. `writes`: the control writes of that switch, in order (call order is
    /// asserted only for the switch sequence, founder answer 5).
    struct Switch: Decodable {
        let window: UInt32
        let outcome: String
        var writes: [String]?
        /// The element token and placement the switcher must be given (`requests: recorded`: that the store must hold
        /// when the request arrives).
        var element: String?
        var placement: String?
    }

    /// How recorded switch requests are replayed; through the production session unless it says `recorded`.
    var requests: ReplaySession.Requests?
    var store: Store?
    var recencyHead: UInt32?
    /// `"nil"`: calls the trace never saw answer nil/empty instead of failing the fixture.
    var unrecorded: String?
    /// `"switch"`: one object or an array, in report order.
    var switches: [Switch]?

    private enum CodingKeys: String, CodingKey {
        case requests, store, recencyHead = "recency_head", unrecorded, switches = "switch"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requests = try container.decodeIfPresent(ReplaySession.Requests.self, forKey: .requests)
        store = try container.decodeIfPresent(Store.self, forKey: .store)
        recencyHead = try container.decodeIfPresent(UInt32.self, forKey: .recencyHead)
        unrecorded = try container.decodeIfPresent(String.self, forKey: .unrecorded)
        if let list = try? container.decodeIfPresent([Switch].self, forKey: .switches) {
            switches = list
        } else {
            switches = try container.decodeIfPresent(Switch.self, forKey: .switches).map { [$0] }
        }
    }
}

/// What a replay produced, checked against its expectation.
struct FixtureResult {
    let failures: [String]
    /// The final tree and every call made, as text (determinism checks).
    let digest: String

    init(session: ReplaySession, finished: Bool, expectation: FixtureExpectation) {
        let tree = session.store.snapshot
        var failures: [String] = []
        if !finished { failures.append("replay did not finish (runaway scheduling)") }
        if expectation.unrecorded != "nil" {
            failures += session.facts.divergences.map { "divergence: \($0)" }
        }
        failures += session.notListed.map { "switch: the switcher did not list \($0) when it was requested" }
        failures += Self.check(expectation.switches, reports: session.reports)
        failures += tree.violations().map { "invariant: \($0)" }
        failures += Self.check(expectation.store, tree: tree, removed: session.removed,
                               token: session.elements.token)
        if let head = expectation.recencyHead, tree.recency.first != head {
            failures.append("recency head: expected \(head), got \(tree.recency.first.map(String.init) ?? "none")")
        }
        self.failures = failures
        digest = Self.digest(tree, removed: session.removed,
                             calls: session.answers.made + session.reports.map { "report \($0)" })
    }

    private static func check(_ store: FixtureExpectation.Store?, tree: WindowTree,
                              removed: [CGWindowID], token: (AXUIElement) -> String?) -> [String] {
        guard let store = store else { return [] }
        var failures: [String] = []
        for id in store.contains ?? [] where tree.windows[id] == nil {
            failures.append("store: expected \(id) listed, it is not (store \(tree.recency))")
        }
        for id in store.absent ?? [] where tree.windows[id] != nil {
            failures.append("store: expected \(id) absent, it is listed")
        }
        for id in store.neverRemoved ?? [] where removed.contains(id) {
            failures.append("store: \(id) was removed during the replay (removed in order: \(removed))")
        }
        for (key, expected) in (store.placement ?? [:]).sorted(by: { $0.key < $1.key }) {
            let actual = CGWindowID(key).flatMap { tree.placement(of: $0) }.map(Self.name) ?? "not listed"
            if actual != expected { failures.append("placement of \(key): expected \(expected), got \(actual)") }
        }
        for (key, expected) in (store.element ?? [:]).sorted(by: { $0.key < $1.key }) {
            let actual = CGWindowID(key).flatMap { tree.windows[$0]?.membership.element }.flatMap(token) ?? "none"
            if actual != expected { failures.append("element of \(key): expected \(expected), got \(actual)") }
        }
        return failures
    }

    private static func check(_ switches: [FixtureExpectation.Switch]?, reports: [ReplaySession.Report]) -> [String] {
        guard let switches = switches else { return [] }
        var failures: [String] = []
        if switches.count != reports.count {
            failures.append("switch: expected \(switches.count) reports, got \(reports.count)")
        }
        for (expected, report) in zip(switches, reports) {
            if expected.window != report.window || expected.outcome != report.outcome {
                failures.append("switch: expected \(expected.window) \(expected.outcome), got \(report.window) "
                                + report.outcome)
            }
            if let writes = expected.writes, writes != report.writes {
                failures.append("switch \(report.window) writes: expected \(writes), got \(report.writes)")
            }
            if let element = expected.element, element != report.offered {
                failures.append("switch \(report.window): the request offered \(report.offered ?? "no element"), "
                                + "expected \(element)")
            }
            if let placement = expected.placement, placement != report.placement {
                failures.append("switch \(report.window): the request offered placement "
                                + "\(report.placement ?? "none"), expected \(placement)")
            }
        }
        return failures
    }

    static func name(_ placement: Placement) -> String {
        switch placement {
        case .onCurrentSpace: return "onCurrentSpace"
        case .minimized: return "minimized"
        case .appHidden: return "appHidden"
        case .elsewhere: return "elsewhere"
        }
    }

    private static func digest(_ tree: WindowTree, removed: [CGWindowID], calls: [String]) -> String {
        let windows = tree.recency.map { id -> String in
            let node = tree.windows[id]
            let membership = node?.membership.element == nil ? "candidate" : "confirmed"
            return "\(id):\(node.map { TraceTree.name($0.state) } ?? "?"):\(membership):\(node?.lastSeen ?? 0)"
        }
        return (["windows " + windows.joined(separator: " "), "removed \(removed)"] + calls).joined(separator: "\n")
    }
}
