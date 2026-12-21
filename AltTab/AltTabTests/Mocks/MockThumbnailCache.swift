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

    var removeAllExceptCalls: [Set<CGWindowID>] = []

    func removeAll(except windowIDs: Set<CGWindowID>) {
        removeAllExceptCalls.append(windowIDs)
        cache = cache.filter { windowIDs.contains($0.key) }
    }

    func clearAll() {
        cache.removeAll()
        clearAllCalled = true
    }
}
