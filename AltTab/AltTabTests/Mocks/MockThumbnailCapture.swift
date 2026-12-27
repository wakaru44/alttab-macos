import Cocoa
@testable import AltTab

final class MockThumbnailCapture: ThumbnailCapturing {
    var stubbedResult: [WindowInfo] = []
    var captureCallCount = 0
    var lastCapturedWindows: [WindowInfo]?

    /// When true, completions are held until `fireCompletion(at:)` is called.
    var deferCompletion = false
    private var pendingCompletions: [(() -> Void)?] = []

    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void) {
        captureCallCount += 1
        lastCapturedWindows = windows
        let result = stubbedResult.isEmpty ? windows : stubbedResult
        if deferCompletion {
            pendingCompletions.append { completion(result) }
        } else {
            completion(result)
        }
    }

    /// Fires the held completion of capture call `index` (0-based); nil fires every pending one in order.
    var cancelCaptureCount = 0

    func cancelCapture() {
        cancelCaptureCount += 1
    }

    private(set) var forgotten: [Set<CGWindowID>] = []

    func forget(windowIDs: Set<CGWindowID>) {
        forgotten.append(windowIDs)
    }

    func fireCompletion(at index: Int? = nil) {
        let indices = index.map { [$0] } ?? Array(pendingCompletions.indices)
        for i in indices {
            let pending = pendingCompletions[i]
            pendingCompletions[i] = nil
            pending?()
        }
    }
}
