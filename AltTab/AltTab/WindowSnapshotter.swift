import Cocoa
import ScreenCaptureKit

/// Counting semaphore for async code: at most `limit` permits out at once, FIFO waiters.
/// An actor makes the permit count and the waiter queue race-free without locks.
actor AsyncLimiter {
    private let limit: Int
    private var inUse = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameter limit: Maximum permits out at once; values below 1 are raised to 1.
    init(limit: Int) {
        self.limit = max(limit, 1)
    }

    /// Waits until a permit is free. Always pair with `release()`.
    func acquire() async {
        if inUse < limit {
            inUse += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }  // the releasing task hands over its permit
    }

    /// Returns a permit, or hands it straight to the oldest waiter.
    func release() {
        if waiters.isEmpty {
            inUse -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }
}

/// ScreenCaptureKit-backed `WindowSnapshotting`: one shareable-content fetch per call.
/// Captures from every call share one limiter, so overlapping opens never run more than
/// `sharedLimiter`'s permits at once; a cancelled call stops scheduling captures.
final class ScreenCaptureSnapshotter: WindowSnapshotting {

    /// Process-wide capture budget (4 concurrent ScreenCaptureKit screenshots).
    /// Why 4: enough to fill a typical window list quickly without flooding WindowServer with screenshots.
    static let sharedLimiter = AsyncLimiter(limit: 4)

    private let maxSize: CGSize
    private let limiter: AsyncLimiter

    /// - Parameters:
    ///   - maxSize: Largest thumbnail in points; images are captured at 2x for Retina and scaled to fit.
    ///   - limiter: Capture budget; the shared one by default so overlapping opens cannot exceed it.
    init(maxSize: CGSize = CGSize(width: 320, height: 200), limiter: AsyncLimiter = sharedLimiter) {
        self.maxSize = maxSize
        self.limiter = limiter
    }

    /// One `SCShareableContent` fetch, then captures for the requested IDs that exist.
    /// Fails soft: an unavailable content list (often missing Screen Recording) gives `[:]`;
    /// a window that fails to capture is omitted.
    func snapshots(of windowIDs: [CGWindowID]) async -> [CGWindowID: NSImage] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.current
        } catch {
            NSLog("WindowCapture: shareable content unavailable: \(error.localizedDescription)")
            return [:]
        }
        // Duplicate window IDs from ScreenCaptureKit must not trap (Q9), hence the tolerant index.
        let byID = Self.uniqueIndex(content.windows) { $0.windowID }
        let targets = windowIDs.compactMap { byID[$0] }
        let maxSize = self.maxSize
        let results = await Self.limitedMap(targets, limiter: limiter) { scWindow in
            await Self.captureOrNil(scWindow, maxSize: maxSize)
        }
        var images: [CGWindowID: NSImage] = [:]
        for case let (windowID, image?) in results {
            images[windowID] = image
        }
        return images
    }

    private static func captureOrNil(_ scWindow: SCWindow, maxSize: CGSize) async -> (CGWindowID, NSImage?) {
        do {
            return (scWindow.windowID, try await capture(scWindow, maxSize: maxSize))
        } catch {
            NSLog("WindowCapture: capture failed for %d: %@", scWindow.windowID, error.localizedDescription)
            return (scWindow.windowID, nil)
        }
    }

    private static func capture(_ scWindow: SCWindow, maxSize: CGSize) async throws -> NSImage {
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = Int(maxSize.width * 2)
        config.height = Int(maxSize.height * 2)
        config.scalesToFit = true
        config.showsCursor = false

        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: min(maxSize.width, CGFloat(cgImage.width)),
                         height: min(maxSize.height, CGFloat(cgImage.height)))
        )
    }

    // MARK: - Helpers (internal for tests)

    /// Indexes items by window ID; on duplicates the first item wins (never traps, unlike uniqueKeysWithValues).
    static func uniqueIndex<T>(_ items: [T], key: (T) -> CGWindowID) -> [CGWindowID: T] {
        Dictionary(items.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Maps `items` holding a `limiter` permit per transform; skips the work once cancelled.
    /// Unprocessed items are absent from the result.
    static func limitedMap<T, R>(
        _ items: [T], limiter: AsyncLimiter, transform: @escaping (T) async -> R
    ) async -> [R] {
        let results: [R?] = await boundedConcurrentMap(items, limit: items.count) { item -> R? in
            await limiter.acquire()
            guard !Task.isCancelled else {
                await limiter.release()
                return nil
            }
            let result = await transform(item)
            await limiter.release()
            return result
        }
        return results.compactMap { $0 }
    }

    /// Maps `items` with at most `limit` transforms running at once; results keep input order.
    /// Once the calling task is cancelled no further transform is started.
    static func boundedConcurrentMap<T, R>(
        _ items: [T], limit: Int, transform: @escaping (T) async -> R
    ) async -> [R] {
        guard !items.isEmpty else { return [] }
        // Each item and its result belong to one child task and go back only to this group's owner (08-05).
        typealias Result = QueueHandOff<(Int, R)>
        func job(_ index: Int) -> QueueHandOff<() async -> (Int, R)> {
            let item = items[index]
            return QueueHandOff(work: { (index, await transform(item)) })
        }
        return await withTaskGroup(of: Result.self) { group in
            var results = [R?](repeating: nil, count: items.count)
            var next = 0
            while next < min(max(limit, 1), items.count) && !Task.isCancelled {
                let work = job(next)
                group.addTask { Result(work: await work.work()) }
                next += 1
            }
            while let done = await group.next() {
                results[done.work.0] = done.work.1
                if next < items.count && !Task.isCancelled {
                    let work = job(next)
                    group.addTask { Result(work: await work.work()) }
                    next += 1
                }
            }
            return results.compactMap { $0 }
        }
    }
}
