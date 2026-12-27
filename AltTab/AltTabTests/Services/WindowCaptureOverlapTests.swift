import XCTest
@testable import AltTab

/// Codex F2 (stale captures vs. cache) and F3 (cancellation of superseded capture work).
final class WindowCaptureOverlapTests: XCTestCase {
    private let old = NSImage(size: NSSize(width: 1, height: 1))
    private let fresh = NSImage(size: NSSize(width: 2, height: 2))

    private func window(_ id: CGWindowID) -> WindowInfo { WindowInfoFactory.make(windowID: id) }

    func testOverlappingCaptures_olderFinishingLast_doesNotOverwriteNewer() async {
        let snapshotter = GatedSnapshotter()
        snapshotter.images = [[1, 2]: [1: old, 2: old], [2]: [2: fresh]]
        let capture = WindowCapture(snapshotter: snapshotter, deliver: { $0() })

        let taskA = await MainActor.run { capture.startCapture(for: [window(1), window(2)]) { _ in } }
        capture.forget(windowIDs: [1])                                                       // 1 closed
        let taskB = await MainActor.run { capture.startCapture(for: [window(2)]) { _ in } }

        snapshotter.release([2])
        await taskB?.value
        snapshotter.release([1, 2])
        await taskA?.value

        XCTAssertTrue(capture.cachedThumbnail(for: 2) === fresh, "newer image survives the late older capture")
        XCTAssertNil(capture.cachedThumbnail(for: 1), "evicted window is not re-inserted")
    }

    func testDeadWindow_isNotWrittenByTheCurrentCapture() async {
        let snapshotter = GatedSnapshotter()
        snapshotter.images = [[1, 2]: [1: fresh, 2: fresh]]
        let capture = WindowCapture(snapshotter: snapshotter, deliver: { $0() })
        let task = await MainActor.run { capture.startCapture(for: [window(1), window(2)]) { _ in } }
        capture.forget(windowIDs: [1])                  // closed while its capture is in flight
        snapshotter.release([1, 2])
        await task?.value
        XCTAssertNil(capture.cachedThumbnail(for: 1))
        XCTAssertTrue(capture.cachedThumbnail(for: 2) === fresh)
    }

    func testStaleCapture_doesNotDeliver() async {
        let snapshotter = GatedSnapshotter()
        snapshotter.images = [[1]: [1: old], [2]: [2: fresh]]
        let capture = WindowCapture(snapshotter: snapshotter, deliver: { $0() })
        var deliveriesA = 0

        let taskA = await MainActor.run { capture.startCapture(for: [window(1)]) { _ in deliveriesA += 1 } }
        let taskB = await MainActor.run { capture.startCapture(for: [window(2)]) { _ in } }
        snapshotter.release([2])
        snapshotter.release([1])
        await taskB?.value
        await taskA?.value

        XCTAssertEqual(deliveriesA, 1, "only the synchronous cached delivery; the stale fresh set is dropped")
    }

    func testNewCapture_cancelsPreviousTask() async {
        let snapshotter = GatedSnapshotter()
        let capture = WindowCapture(snapshotter: snapshotter, deliver: { $0() })
        let taskA = await MainActor.run { capture.startCapture(for: [window(1)]) { _ in } }
        _ = await MainActor.run { capture.startCapture(for: [window(2)]) { _ in } }
        snapshotter.release([1])
        await taskA?.value
        XCTAssertEqual(snapshotter.cancelledOnResume([1]), true)
        snapshotter.release([2])
    }

    func testCancelCapture_cancelsRunningTask() async {
        let snapshotter = GatedSnapshotter()
        let capture = WindowCapture(snapshotter: snapshotter, deliver: { $0() })
        let task = await MainActor.run { capture.startCapture(for: [window(1)]) { _ in } }
        await MainActor.run { capture.cancelCapture() }
        snapshotter.release([1])
        await task?.value
        XCTAssertEqual(snapshotter.cancelledOnResume([1]), true)
    }

    // MARK: - Limiter / scheduling

    private actor Probe {
        var running = 0
        var maxRunning = 0
        var started = 0
        func enter() { running += 1; started += 1; maxRunning = max(maxRunning, running) }
        func leave() { running -= 1 }
    }

    func testAsyncLimiter_boundsOverlappingCalls() async {
        let limiter = AsyncLimiter(limit: 3)
        let probe = Probe()
        let work: (Int) async -> Int = { value in
            await probe.enter()
            try? await Task.sleep(nanoseconds: 3_000_000)
            await probe.leave()
            return value
        }
        async let first = ScreenCaptureSnapshotter.limitedMap(Array(0..<10), limiter: limiter, transform: work)
        async let second = ScreenCaptureSnapshotter.limitedMap(Array(10..<20), limiter: limiter, transform: work)
        let (a, b) = await (first, second)

        XCTAssertEqual(a, Array(0..<10))
        XCTAssertEqual(b, Array(10..<20))
        let maxRunning = await probe.maxRunning
        XCTAssertLessThanOrEqual(maxRunning, 3, "two overlapping calls share one budget")
    }

    func testBoundedConcurrentMap_stopsSchedulingWhenCancelled() async {
        let probe = Probe()
        let task = Task {
            await ScreenCaptureSnapshotter.boundedConcurrentMap(Array(0..<50), limit: 2) { value -> Int in
                await probe.enter()
                try? await Task.sleep(nanoseconds: 2_000_000)
                await probe.leave()
                return value
            }
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
        task.cancel()
        _ = await task.value
        let started = await probe.started
        XCTAssertLessThan(started, 50, "no new transforms after cancellation")
    }

    func testLimitedMap_cancelledBeforePermit_skipsWork() async {
        let limiter = AsyncLimiter(limit: 1)
        await limiter.acquire()                      // hold the only permit
        let probe = Probe()
        let task = Task {
            await ScreenCaptureSnapshotter.limitedMap([1, 2, 3], limiter: limiter) { value -> Int in
                await probe.enter()
                return value
            }
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
        task.cancel()
        await limiter.release()
        let result = await task.value
        XCTAssertTrue(result.isEmpty)
        let started = await probe.started
        XCTAssertEqual(started, 0)
    }
}
