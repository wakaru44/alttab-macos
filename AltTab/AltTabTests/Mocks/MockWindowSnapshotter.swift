import Cocoa
@testable import AltTab

final class MockWindowSnapshotter: WindowSnapshotting {
    var stubbedImages: [CGWindowID: NSImage] = [:]
    private let lock = NSLock()
    private var _requests: [[CGWindowID]] = []

    var requests: [[CGWindowID]] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    private func record(_ windowIDs: [CGWindowID]) {
        lock.withLock { _requests.append(windowIDs) }
    }

    func snapshots(of windowIDs: [CGWindowID]) async -> [CGWindowID: NSImage] {
        record(windowIDs)
        return stubbedImages.filter { windowIDs.contains($0.key) }
    }
}
