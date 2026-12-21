import XCTest
@testable import AltTab

/// R3: fresh thumbnails on every open, closed windows evicted (WindowCapture with a stub snapshotter).
final class WindowCaptureTests: XCTestCase {
    private var cache: ThumbnailRepository!
    private var snapshotter: MockWindowSnapshotter!
    private var capture: WindowCapture!

    private let old = NSImage(size: NSSize(width: 1, height: 1))
    private let fresh = NSImage(size: NSSize(width: 2, height: 2))

    override func setUp() {
        super.setUp()
        cache = ThumbnailRepository()
        snapshotter = MockWindowSnapshotter()
        capture = WindowCapture(thumbnailCache: cache, snapshotter: snapshotter)
    }

    /// Runs one capture and returns every delivered window list (sync first, then the async one).
    private func run(_ windows: [WindowInfo], expectAsync: Bool = true) -> [[WindowInfo]] {
        var deliveries: [[WindowInfo]] = []
        let done = expectation(description: "async delivery")
        done.isInverted = !expectAsync
        capture.captureThumbnails(for: windows) { list in
            deliveries.append(list)
            if deliveries.count == 2 { done.fulfill() }
        }
        wait(for: [done], timeout: expectAsync ? 2 : 0.2)
        return deliveries
    }

    func testCachedThumbnailDeliveredFirst_thenReplacedByFreshCapture() {
        cache.store(thumbnail: old, for: 1)
        snapshotter.stubbedImages = [1: fresh]

        let deliveries = run([WindowInfoFactory.make(windowID: 1)])

        XCTAssertTrue(deliveries[0][0].thumbnail === old, "cached image shown immediately")
        XCTAssertTrue(deliveries[1][0].thumbnail === fresh, "fresh capture replaces it")
        XCTAssertTrue(cache.thumbnail(for: 1) === fresh, "cache updated")
    }

    func testCachedWindow_isStillRecaptured() {
        cache.store(thumbnail: old, for: 1)
        _ = run([WindowInfoFactory.make(windowID: 1), WindowInfoFactory.make(windowID: 2)])
        XCTAssertEqual(snapshotter.requests, [[1, 2]])
    }

    func testClosedWindows_areEvictedFromCache() {
        cache.store(thumbnail: old, for: 1)
        cache.store(thumbnail: old, for: 99)
        _ = run([WindowInfoFactory.make(windowID: 1)])
        XCTAssertNil(cache.thumbnail(for: 99))
        XCTAssertNotNil(cache.thumbnail(for: 1))
    }

    func testMinimizedWindows_areNotCaptured() {
        _ = run([WindowInfoFactory.make(windowID: 1), WindowInfoFactory.make(windowID: 2, isMinimized: true)])
        XCTAssertEqual(snapshotter.requests, [[1]])
    }

    func testOnlyMinimizedWindows_noBackgroundCapture() {
        let deliveries = run([WindowInfoFactory.make(windowID: 2, isMinimized: true)], expectAsync: false)
        XCTAssertEqual(deliveries.count, 1)
        XCTAssertTrue(snapshotter.requests.isEmpty)
    }

    func testFailedCapture_keepsCachedImage() {
        cache.store(thumbnail: old, for: 1)
        snapshotter.stubbedImages = [:]
        let deliveries = run([WindowInfoFactory.make(windowID: 1)])
        XCTAssertTrue(deliveries[1][0].thumbnail === old)
    }

    func testAsyncDelivery_happensOnMainThread() {
        let onMain = expectation(description: "main")
        var calls = 0
        capture.captureThumbnails(for: [WindowInfoFactory.make(windowID: 1)]) { _ in
            calls += 1
            if calls == 2 {
                XCTAssertTrue(Thread.isMainThread)
                onMain.fulfill()
            }
        }
        wait(for: [onMain], timeout: 2)
    }

    func testApplying_onlyReplacesWindowsWithFreshImages() {
        let windows = [WindowInfoFactory.make(windowID: 1, thumbnail: old), WindowInfoFactory.make(windowID: 2)]
        let result = WindowCapture.applying([2: fresh], to: windows)
        XCTAssertTrue(result[0].thumbnail === old)
        XCTAssertTrue(result[1].thumbnail === fresh)
    }
}
