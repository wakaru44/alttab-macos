import XCTest
@testable import AltTab

/// 08-06: the hang watchdog saves a trace on a real main-thread stall; MetricKit payloads land next to the traces;
/// signpost helpers pass work through unchanged.
final class ObservabilityTests: XCTestCase {

    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("observability-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func savedTraces() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix(".jsonl.gz") }
    }

    private func spin(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    private func recorderAndWatchdog() -> (TraceRecorder, HangWatchdog) {
        let queue = DispatchQueue(label: "test.hang-recorder")
        let origin = DispatchTime.now().uptimeNanoseconds
        let recorder = TraceRecorder(queue: { queue.asyncHandOff($0) },
                                     nowNs: { DispatchTime.now().uptimeNanoseconds - origin },
                                     directory: directory, bundleID: { _ in nil },
                                     header: { TraceHeader(source: "recorded") })
        recorder.checkpoint(tree: WindowTree(excludedPID: 1), clock: 0, tracker: "start")
        let watchdog = HangWatchdog { stall in recorder.trigger("hang", note: "main thread stalled \(stall / 1_000_000) ms") }
        return (recorder, watchdog)
    }

    func testForcedHalfSecondMainStall_savesATraceWithAHangMark() throws {
        let (_, watchdog) = recorderAndWatchdog()
        watchdog.start()
        defer { watchdog.stop() }
        spin(0.3)                                   // the watchdog's pings are answered
        Thread.sleep(forTimeInterval: 0.5)          // main does not answer for 500 ms
        spin(3) { !savedTraces().isEmpty }
        let file = try XCTUnwrap(savedTraces().first, "no trace saved for a 500 ms stall")
        XCTAssertTrue(file.lastPathComponent.hasSuffix("-hang.jsonl.gz"))
        let lines = try TraceFile.decode(XCTUnwrap(Gzip.decompress(Data(contentsOf: file))))
        let marks = lines.compactMap { line -> TraceMark? in
            if case .mark(let mark) = line { return mark }
            return nil
        }
        let hang = try XCTUnwrap(marks.first { $0.trigger == "hang" })
        let stalled = Int(hang.text.components(separatedBy: " ").dropLast().last ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(stalled, 400, hang.text)
    }

    func testResponsiveMainThread_savesNothing() {
        let (_, watchdog) = recorderAndWatchdog()
        watchdog.start()
        defer { watchdog.stop() }
        spin(1)
        XCTAssertTrue(savedTraces().isEmpty)
    }

    func testMetricKitPayloads_areWrittenNextToTheTraces_withUniqueNames() throws {
        let sink = MetricKitSink(directory: directory)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try XCTUnwrap(sink.write(Data(#"{"hangDiagnostics":[]}"#.utf8), kind: "diagnostic", date: date))
        let second = try XCTUnwrap(sink.write(Data("{}".utf8), kind: "diagnostic", date: date))
        XCTAssertNotEqual(first, second, "two payloads in the same second do not overwrite each other")
        XCTAssertEqual(try Data(contentsOf: first), Data(#"{"hangDiagnostics":[]}"#.utf8))
        XCTAssertEqual(MetricKitSink.defaultDirectory.deletingLastPathComponent(),
                       TraceRecorder.defaultDirectory.deletingLastPathComponent(), "next to the traces")
    }

    func testSignposts_passWorkThrough() {
        XCTAssertEqual(Signposts.scan("test") { 42 }, 42)
        let round = Signposts.beginRound(1)
        Signposts.endRound(round)
        let wholeSwitch = Signposts.beginSwitch(7)
        Signposts.endSwitch(wholeSwitch, outcome: "switched")
    }
}
