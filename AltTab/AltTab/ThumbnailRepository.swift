import Cocoa

/// In-memory thumbnail cache keyed by CGWindowID. NSCache gives eviction under memory
/// pressure; the key set (NSCache cannot enumerate) lets closed windows be evicted.
/// Thread-safe: used from main and from the background capture task.
final class ThumbnailRepository: ThumbnailCaching {

    private let cache = NSCache<NSNumber, NSImage>()
    private var keys = Set<CGWindowID>()
    private let lock = NSLock()

    func thumbnail(for windowID: CGWindowID) -> NSImage? {
        cache.object(forKey: NSNumber(value: windowID))
    }

    func store(thumbnail: NSImage, for windowID: CGWindowID) {
        lock.lock()
        defer { lock.unlock() }
        keys.insert(windowID)
        cache.setObject(thumbnail, forKey: NSNumber(value: windowID))
    }

    func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        keys.removeAll()
        cache.removeAllObjects()
    }

    func removeAll(except windowIDs: Set<CGWindowID>) {
        lock.lock()
        defer { lock.unlock() }
        for id in keys.subtracting(windowIDs) {
            cache.removeObject(forKey: NSNumber(value: id))
        }
        keys.formIntersection(windowIDs)
    }
}
