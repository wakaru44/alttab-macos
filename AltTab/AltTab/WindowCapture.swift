import Cocoa

/// Thumbnail pipeline for one switcher open:
/// 1. evict cache entries of windows that no longer exist,
/// 2. deliver cached thumbnails synchronously (no flash on repeat opens),
/// 3. re-capture every visible window in the background and deliver the fresh set on main.
/// Capturing itself is delegated to a `WindowSnapshotting` (ScreenCaptureKit by default).
final class WindowCapture: ThumbnailCapturing {

    typealias Deliver = (@escaping () -> Void) -> Void

    private let thumbnailCache: ThumbnailCaching
    private let snapshotter: WindowSnapshotting
    private let deliver: Deliver

    init(thumbnailCache: ThumbnailCaching,
         snapshotter: WindowSnapshotting = ScreenCaptureSnapshotter(),
         deliver: @escaping Deliver = { DispatchQueue.main.async(execute: $0) }) {
        self.thumbnailCache = thumbnailCache
        self.snapshotter = snapshotter
        self.deliver = deliver
    }

    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void) {
        thumbnailCache.removeAll(except: Set(windows.map { $0.windowID }))

        var windowsWithCache = windows
        for (index, window) in windows.enumerated() where !window.isMinimized {
            if let cached = thumbnailCache.thumbnail(for: window.windowID) {
                windowsWithCache[index].thumbnail = cached
            }
        }
        completion(windowsWithCache)

        // Always re-capture visible windows: a cache hit only avoids the icon flash.
        let visibleIDs = windows.filter { !$0.isMinimized }.map { $0.windowID }
        guard !visibleIDs.isEmpty else { return }

        let cache = thumbnailCache
        let snapshotter = self.snapshotter
        let deliver = self.deliver
        Task.detached(priority: .userInitiated) {
            let fresh = await snapshotter.snapshots(of: visibleIDs)
            for (windowID, image) in fresh {
                cache.store(thumbnail: image, for: windowID)
            }
            let updated = Self.applying(fresh, to: windowsWithCache)
            deliver { completion(updated) }
        }
    }

    /// Replaces thumbnails with fresh images; windows without a fresh image keep what they had.
    static func applying(_ fresh: [CGWindowID: NSImage], to windows: [WindowInfo]) -> [WindowInfo] {
        windows.map { window in
            var window = window
            if let image = fresh[window.windowID] {
                window.thumbnail = image
            }
            return window
        }
    }
}
