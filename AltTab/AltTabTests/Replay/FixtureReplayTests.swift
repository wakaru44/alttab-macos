import Foundation
import Testing
@testable import AltTab

/// Recorded (or reconstructed) macOS behaviour replayed through the real store and tracker (08-01, ADR 0005).
/// One test case per fixture folder; a failure names the fixture, what the founder saw, where the trace came from
/// and the first divergent call.
@Suite("Fixture replay")
struct FixtureReplayTests {

    @Test("Fixtures are bundled")
    func fixturesAreBundled() {
        #expect(!Fixture.all.isEmpty, "no Fixtures/<slug>/trace.jsonl in the test bundle")
    }

    @Test("Fixture replays to its expected outcome", arguments: Fixture.all)
    func replay(_ fixture: Fixture) throws {
        let result = try fixture.replay()
        let context = try Self.context(fixture)
        for failure in result.failures {
            Issue.record("\(fixture.slug): \(failure)\n  saw: \(fixture.summary)\n  \(context)")
        }
    }

    /// The same trace gives the same tree and the same calls every time (no flake: 100 runs).
    @Test("Fixture replay is deterministic", arguments: Fixture.all)
    func deterministic(_ fixture: Fixture) throws {
        let lines = try fixture.lines()
        let first = try fixture.replay(lines).digest
        for run in 2...100 {
            let digest = try fixture.replay(lines).digest
            guard digest == first else {
                Issue.record("\(fixture.slug): run \(run) differs from run 1\n--- run 1\n\(first)\n--- run \(run)\n\(digest)")
                return
            }
        }
    }

    /// `TEST_RUNNER_ALTTAB_REPLAY_TRACE=<saved .jsonl.gz or .jsonl>`: replays a trace saved by the Debug app and
    /// fails on any divergence (the founder-machine round trip of 08-02). Off in normal runs.
    @Test("A saved trace replays without divergences",
          .enabled(if: ProcessInfo.processInfo.environment["ALTTAB_REPLAY_TRACE"] != nil))
    func savedTrace() throws {
        let path = try #require(ProcessInfo.processInfo.environment["ALTTAB_REPLAY_TRACE"])
        var data = try Data(contentsOf: URL(fileURLWithPath: path))
        if path.hasSuffix(".gz") { data = try #require(Gzip.decompress(data), "not gzip: \(path)") }
        let session = try ReplaySession(lines: TraceFile.decode(data))
        #expect(session.play(), "replay did not finish")
        for divergence in session.answers.divergences { Issue.record("divergence: \(divergence)") }
        let tree = session.store.snapshot
        print("replayed \(path): \(tree.windows.count) windows, \(session.reports.count) switch reports, "
              + "\(session.answers.made.count) calls, \(session.answers.divergences.count) divergences")
    }

    /// Imported (recorded) fixtures are `trace.jsonl.gz`: the loader reads them like plain ones.
    @Test("A gzipped fixture loads like a plain one")
    func gzippedFixture() throws {
        let plain = try #require(Fixture.all.first { $0.slug.hasPrefix("07-05") })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = try Data(contentsOf: plain.folder.appendingPathComponent("trace.jsonl"))
        try #require(Gzip.compress(data)).write(to: folder.appendingPathComponent("trace.jsonl.gz"))
        let packed = Fixture(slug: "packed", folder: folder)
        #expect(try packed.lines().count == plain.lines().count)
    }

    private static func context(_ fixture: Fixture) throws -> String {
        let header = try fixture.lines().lazy.compactMap { line -> TraceHeader? in
            if case .header(let header) = line { return header }
            return nil
        }.first
        let source = header?.source ?? "unknown source"
        return "trace: \(source), macOS \(header?.macos ?? "unknown"), git \(header?.git ?? "unknown")"
    }
}
