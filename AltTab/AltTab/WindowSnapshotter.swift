import Cocoa
import ScreenCaptureKit

/// ScreenCaptureKit-backed `WindowSnapshotting`: one shareable-content fetch per call,
/// then up to `concurrency` captures in flight.
final class ScreenCaptureSnapshotter: WindowSnapshotting {

    private let maxSize: CGSize
    private let concurrency: Int

    init(maxSize: CGSize = CGSize(width: 320, height: 200), concurrency: Int = 4) {
        self.maxSize = maxSize
        self.concurrency = concurrency
    }

    func snapshots(of windowIDs: [CGWindowID]) async -> [CGWindowID: NSImage] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.current
        } catch {
            NSLog("WindowCapture: shareable content unavailable: \(error.localizedDescription)")
            return [:]
        }
        let byID = Self.uniqueIndex(content.windows) { $0.windowID }
        let targets = windowIDs.compactMap { byID[$0] }
        let maxSize = self.maxSize
        let results = await Self.boundedConcurrentMap(targets, limit: concurrency) { scWindow in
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

    /// Maps `items` with at most `limit` transforms running at once; results keep input order.
    static func boundedConcurrentMap<T, R>(
        _ items: [T], limit: Int, transform: @escaping (T) async -> R
    ) async -> [R] {
        guard !items.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, R).self) { group in
            var results = [R?](repeating: nil, count: items.count)
            var next = 0
            while next < min(max(limit, 1), items.count) {
                let index = next, item = items[index]
                group.addTask { (index, await transform(item)) }
                next += 1
            }
            while let (index, result) = await group.next() {
                results[index] = result
                if next < items.count {
                    let nextIndex = next, item = items[nextIndex]
                    group.addTask { (nextIndex, await transform(item)) }
                    next += 1
                }
            }
            return results.compactMap { $0 }
        }
    }
}
