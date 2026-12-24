import XCTest
@testable import AltTab

/// P3 / Q9: bounded concurrent capture and duplicate-safe window index.
final class WindowSnapshotterTests: XCTestCase {

    private actor Probe {
        var running = 0
        var maxRunning = 0
        func enter() { running += 1; maxRunning = max(maxRunning, running) }
        func leave() { running -= 1 }
    }

    func testBoundedConcurrentMap_neverExceedsLimit_andKeepsOrder() async {
        let probe = Probe()
        let result = await ScreenCaptureSnapshotter.boundedConcurrentMap(Array(1...12), limit: 4) { value -> Int in
            await probe.enter()
            try? await Task.sleep(nanoseconds: 5_000_000)
            await probe.leave()
            return value * 10
        }
        XCTAssertEqual(result, (1...12).map { $0 * 10 })
        let maxRunning = await probe.maxRunning
        XCTAssertLessThanOrEqual(maxRunning, 4)
        XCTAssertGreaterThan(maxRunning, 1, "work actually runs concurrently")
    }

    func testBoundedConcurrentMap_emptyAndZeroLimit() async {
        let empty = await ScreenCaptureSnapshotter.boundedConcurrentMap([Int](), limit: 4) { $0 }
        XCTAssertTrue(empty.isEmpty)
        let serial = await ScreenCaptureSnapshotter.boundedConcurrentMap([1, 2, 3], limit: 0) { $0 + 1 }
        XCTAssertEqual(serial, [2, 3, 4])
    }

    func testUniqueIndex_duplicateIDs_keepFirstWithoutTrapping() {
        let items: [(CGWindowID, String)] = [(1, "a"), (2, "b"), (1, "c")]
        let index = ScreenCaptureSnapshotter.uniqueIndex(items) { $0.0 }
        XCTAssertEqual(index.count, 2)
        XCTAssertEqual(index[1]?.1, "a")
        XCTAssertEqual(index[2]?.1, "b")
    }
}
