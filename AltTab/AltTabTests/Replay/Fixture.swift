import CoreGraphics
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
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("trace.jsonl").path) }
            .map { Fixture(slug: $0.lastPathComponent, folder: $0) }
            .sorted { $0.slug < $1.slug }
    }()

    func lines() throws -> [TraceLine] {
        try TraceFile.decode(Data(contentsOf: folder.appendingPathComponent("trace.jsonl")))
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
        let session = try ReplaySession(lines: lines())
        let finished = session.play()
        return FixtureResult(session: session, finished: finished, expectation: try expectation())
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

        private enum CodingKeys: String, CodingKey {
            case contains, absent, neverRemoved = "never_removed", placement
        }
    }

    var store: Store?
    var recencyHead: UInt32?
    /// `"nil"`: calls the trace never saw answer nil/empty instead of failing the fixture.
    var unrecorded: String?
    /// Switch outcomes need the replayed control seam (08-02); present here, the fixture fails as unsupported.
    var switchOutcome: JSONValue?

    private enum CodingKeys: String, CodingKey {
        case store, recencyHead = "recency_head", unrecorded, switchOutcome = "switch"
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
        if expectation.switchOutcome != nil {
            failures.append("switch expectations need the replayed control seam (08-02)")
        }
        failures += tree.violations().map { "invariant: \($0)" }
        failures += Self.check(expectation.store, tree: tree, removed: session.removed)
        if let head = expectation.recencyHead, tree.recency.first != head {
            failures.append("recency head: expected \(head), got \(tree.recency.first.map(String.init) ?? "none")")
        }
        self.failures = failures
        digest = Self.digest(tree, removed: session.removed, calls: session.facts.made)
    }

    private static func check(_ store: FixtureExpectation.Store?, tree: WindowTree,
                              removed: [CGWindowID]) -> [String] {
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
