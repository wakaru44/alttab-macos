import Cocoa
@testable import AltTab

final class MockThumbnailCapture: ThumbnailCapturing {
    var stubbedResult: [WindowInfo] = []
    var captureCallCount = 0
    var lastCapturedWindows: [WindowInfo]?

    /// When true, the completion is held until `fireCompletion()` is called.
    var deferCompletion = false
    private var pendingCompletion: (() -> Void)?

    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void) {
        captureCallCount += 1
        lastCapturedWindows = windows
        let result = stubbedResult.isEmpty ? windows : stubbedResult
        if deferCompletion {
            pendingCompletion = { completion(result) }
        } else {
            completion(result)
        }
    }

    func fireCompletion() {
        let pending = pendingCompletion
        pendingCompletion = nil
        pending?()
    }
}
