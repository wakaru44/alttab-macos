import Cocoa

/// In-memory thumbnail cache keyed by CGWindowID. NSCache gives eviction under memory
/// pressure; the key set (NSCache cannot enumerate) lets closed windows be evicted.
/// Captures are tagged with a generation: only the newest generation may write, so an
/// older capture that finishes late can neither re-insert an evicted window nor
/// overwrite a newer image. Thread-safe: every mutation and check runs under one lock.
final class ThumbnailRepository: ThumbnailCaching {

    private let cache = NSCache<NSNumber, NSImage>()
    private var keys = Set<CGWindowID>()
    private var generation: UInt64 = 0
    private let lock = NSLock()

    func thumbnail(for windowID: CGWindowID) -> NSImage? {
        cache.object(forKey: NSNumber(value: windowID))
    }

    func store(thumbnail: NSImage, for windowID: CGWindowID) {
        lock.withLock { insert(thumbnail, for: windowID) }
    }

    func clearAll() {
        lock.withLock {
            keys.removeAll()
            cache.removeAllObjects()
        }
    }

    func beginGeneration(keeping windowIDs: Set<CGWindowID>) -> UInt64 {
        lock.withLock {
            for id in keys.subtracting(windowIDs) {
                cache.removeObject(forKey: NSNumber(value: id))
            }
            keys.formIntersection(windowIDs)
            generation &+= 1
            return generation
        }
    }

    @discardableResult
    func store(_ images: [CGWindowID: NSImage], generation: UInt64) -> Bool {
        lock.withLock {
            guard generation == self.generation else { return false }
            for (id, image) in images {
                insert(image, for: id)
            }
            return true
        }
    }

    private func insert(_ image: NSImage, for windowID: CGWindowID) {
        keys.insert(windowID)
        cache.setObject(image, forKey: NSNumber(value: windowID))
    }
}
