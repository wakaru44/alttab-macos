import Cocoa

/// The thumbnail module (ARCH-DEEPEN C5): cache and capture in one place, so its invariant has one home:
/// only the newest capture may write, and a window the store reported dead is never written again.
///
/// For one switcher open:
/// 1. deliver cached thumbnails synchronously (no flash on repeat opens; windows on other Spaces, of hidden apps
///    or minimized keep their last image, else the cell shows the app icon),
/// 2. re-capture the windows on the current Space in the background and deliver the fresh set on main.
/// Capturing is delegated to a `WindowSnapshotting` (ScreenCaptureKit by default).
final class WindowCapture: ThumbnailCapturing {

    /// Runs the completion on the delivery thread (main by default; inline in tests).
    typealias Deliver = (@escaping () -> Void) -> Void

    private let cache = ThumbnailCache()
    private let snapshotter: WindowSnapshotting
    private let deliver: Deliver

    /// - Parameters:
    ///   - snapshotter: Source of fresh images (ScreenCaptureKit by default).
    ///   - deliver: How to hand the final completion over (main queue by default).
    init(snapshotter: WindowSnapshotting = ScreenCaptureSnapshotter(),
         deliver: @escaping Deliver = { DispatchQueue.main.asyncHandOff($0) }) {
        self.snapshotter = snapshotter
        self.deliver = deliver
    }

    /// Background capture of the current session; cancelled when superseded or closed.
    /// Replaced (and the old one cancelled) on every capture: only the newest session may write.
    private var task: Task<Void, Never>?

    /// Delivers cached thumbnails now and fresh ones later; see the type documentation.
    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void) {
        startCapture(for: windows, completion: completion)
    }

    /// Same as captureThumbnails; returns the background task (tests await it). Call on main.
    @discardableResult
    func startCapture(for windows: [WindowInfo],
                      completion: @escaping ([WindowInfo]) -> Void) -> Task<Void, Never>? {
        task?.cancel()
        task = nil
        // The generation is taken before reading the cache: a capture older than this one can then never write.
        let generation = cache.beginGeneration()

        let withCache = windows.map { window -> WindowInfo in
            var window = window
            if let cached = self.cache.thumbnail(for: window.windowID) { window.thumbnail = cached }
            return window
        }
        completion(withCache)

        // Only windows on the current Space can be captured meaningfully (Q8); a cache hit only avoids a flash.
        let capturable = windows.filter { $0.placement == .onCurrentSpace }.map { $0.windowID }
        guard !capturable.isEmpty else { return nil }

        // Handed to the capture task (08-05): the cache is behind its lock, the snapshotter is only called from that
        // task, `deliver` runs `completion` on main, and `withCache` is a copy.
        let captured = QueueHandOff(work: CaptureWork(cache: cache, snapshotter: snapshotter, deliver: deliver,
                                                      completion: completion, withCache: withCache))
        // Detached so the work never inherits the main actor; cancellation is checked after the await because
        // the snapshotter may return a partial result when cancelled.
        let newTask = Task.detached(priority: .userInitiated) { @Sendable [captured, capturable, generation] in
            await WindowCapture.capture(captured, ids: capturable, generation: generation)
        }
        task = newTask
        return newTask
    }

    /// What one capture task needs.
    private struct CaptureWork {
        let cache: ThumbnailCache
        let snapshotter: WindowSnapshotting
        let deliver: Deliver
        let completion: ([WindowInfo]) -> Void
        let withCache: [WindowInfo]
    }

    /// The background half of `startCapture`.
    private static func capture(_ captured: QueueHandOff<CaptureWork>, ids: [CGWindowID], generation: UInt64) async {
        let work = captured.work
        let fresh = await work.snapshotter.snapshots(of: ids)
        // A superseded or cancelled capture must not touch the cache or the UI.
        guard !Task.isCancelled, work.cache.store(fresh, generation: generation) else { return }
        let updated = applying(fresh, to: work.withCache)
        let completion = work.completion
        work.deliver { completion(updated) }
    }

    /// Cancels the background capture; its results are then neither stored nor delivered.
    func cancelCapture() {
        task?.cancel()
        task = nil
    }

    /// Evicts windows the store reported dead; a capture still running will not write them back.
    func forget(windowIDs: Set<CGWindowID>) {
        cache.forget(windowIDs)
    }

    /// The cached image of a window (tests, diagnostics).
    func cachedThumbnail(for windowID: CGWindowID) -> NSImage? {
        cache.thumbnail(for: windowID)
    }

    /// Puts an image in the cache outside any capture (tests).
    func seedCache(_ image: NSImage, for windowID: CGWindowID) {
        cache.seed(image, for: windowID)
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

/// The cache behind `WindowCapture`. NSCache gives eviction under memory pressure. Thread-safe: captures finish
/// on background threads while main reads; the lock makes the generation check and the write one step.
private final class ThumbnailCache {

    private let cache = NSCache<NSNumber, NSImage>()
    private var generation: UInt64 = 0
    // Window IDs are not reused within a session, so remembering the dead ones is enough to refuse late writes.
    private var dead = Set<CGWindowID>()
    private let lock = NSLock()

    func thumbnail(for windowID: CGWindowID) -> NSImage? {
        cache.object(forKey: NSNumber(value: windowID))
    }

    /// Starts a capture generation; every earlier one can no longer write. Wraps instead of trapping.
    func beginGeneration() -> UInt64 {
        lock.withLock {
            generation &+= 1
            return generation
        }
    }

    /// Stores the batch only if `generation` is still current, skipping dead windows; returns whether accepted.
    func store(_ images: [CGWindowID: NSImage], generation: UInt64) -> Bool {
        lock.withLock {
            guard generation == self.generation else { return false }
            for (id, image) in images where !dead.contains(id) {
                cache.setObject(image, forKey: NSNumber(value: id))
            }
            return true
        }
    }

    func forget(_ ids: Set<CGWindowID>) {
        lock.withLock {
            dead.formUnion(ids)
            ids.forEach { cache.removeObject(forKey: NSNumber(value: $0)) }
        }
    }

    func seed(_ image: NSImage, for windowID: CGWindowID) {
        lock.withLock { cache.setObject(image, forKey: NSNumber(value: windowID)) }
    }
}
