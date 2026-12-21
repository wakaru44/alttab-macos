import Cocoa
@testable import AltTab

final class MockThumbnailCache: ThumbnailCaching {
    var cache: [CGWindowID: NSImage] = [:]
    var clearAllCalled = false

    func thumbnail(for windowID: CGWindowID) -> NSImage? {
        cache[windowID]
    }

    func store(thumbnail: NSImage, for windowID: CGWindowID) {
        cache[windowID] = thumbnail
    }

    var generation: UInt64 = 0

    func beginGeneration(keeping windowIDs: Set<CGWindowID>) -> UInt64 {
        cache = cache.filter { windowIDs.contains($0.key) }
        generation += 1
        return generation
    }

    func store(_ images: [CGWindowID: NSImage], generation: UInt64) -> Bool {
        guard generation == self.generation else { return false }
        images.forEach { cache[$0.key] = $0.value }
        return true
    }

    func clearAll() {
        cache.removeAll()
        clearAllCalled = true
    }
}
