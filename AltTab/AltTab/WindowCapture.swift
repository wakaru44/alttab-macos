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

    /// Background capture of the current session; cancelled when superseded or closed.
    private var task: Task<Void, Never>?

    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void) {
        startCapture(for: windows, completion: completion)
    }

    /// Same as captureThumbnails; returns the background task (tests await it). Call on main.
    @discardableResult
    func startCapture(for windows: [WindowInfo],
                      completion: @escaping ([WindowInfo]) -> Void) -> Task<Void, Never>? {
        task?.cancel()
        task = nil
        let generation = thumbnailCache.beginGeneration(keeping: Set(windows.map { $0.windowID }))

        var windowsWithCache = windows
        for (index, window) in windows.enumerated() where !window.isMinimized {
            if let cached = thumbnailCache.thumbnail(for: window.windowID) {
                windowsWithCache[index].thumbnail = cached
            }
        }
        completion(windowsWithCache)

        // Always re-capture visible windows: a cache hit only avoids the icon flash.
        let visibleIDs = windows.filter { !$0.isMinimized }.map { $0.windowID }
        guard !visibleIDs.isEmpty else { return nil }

        let cache = thumbnailCache
        let snapshotter = self.snapshotter
        let deliver = self.deliver
        let newTask = Task.detached(priority: .userInitiated) {
            let fresh = await snapshotter.snapshots(of: visibleIDs)
            // A superseded or cancelled capture must not touch the cache or the UI.
            guard !Task.isCancelled, cache.store(fresh, generation: generation) else { return }
            let updated = Self.applying(fresh, to: windowsWithCache)
            deliver { completion(updated) }
        }
        task = newTask
        return newTask
    }

    func cancelCapture() {
        task?.cancel()
        task = nil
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
