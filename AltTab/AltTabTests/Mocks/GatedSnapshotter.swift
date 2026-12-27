import Cocoa
@testable import AltTab

/// Snapshotter whose calls block until the test releases them, keyed by the requested IDs.
/// Records whether the calling task was cancelled when it resumed.
final class GatedSnapshotter: WindowSnapshotting {
    var images: [[CGWindowID]: [CGWindowID: NSImage]] = [:]
    private let lock = NSLock()
    private var gates: [[CGWindowID]: CheckedContinuation<Void, Never>] = [:]
    private var released: Set<[CGWindowID]> = []
    private var _cancelledOnResume: [[CGWindowID]: Bool] = [:]

    func cancelledOnResume(_ request: [CGWindowID]) -> Bool? {
        lock.withLock { _cancelledOnResume[request] }
    }

    func release(_ request: [CGWindowID]) {
        let gate: CheckedContinuation<Void, Never>? = lock.withLock {
            released.insert(request)
            return gates.removeValue(forKey: request)
        }
        gate?.resume()
    }

    private func park(_ request: [CGWindowID], _ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow: Bool = lock.withLock {
            if released.contains(request) { return true }
            gates[request] = continuation
            return false
        }
        if resumeNow { continuation.resume() }
    }

    private func record(_ request: [CGWindowID], cancelled: Bool) {
        lock.withLock { _cancelledOnResume[request] = cancelled }
    }

    func snapshots(of windowIDs: [CGWindowID]) async -> [CGWindowID: NSImage] {
        await withCheckedContinuation { park(windowIDs, $0) }
        record(windowIDs, cancelled: Task.isCancelled)
        return images[windowIDs] ?? [:]
    }
}
