@testable import AltTab

final class MockWindowTracker: WindowTrackingService {
    var startTrackingCalled = false
    var stopTrackingCalled = false

    func startTracking() {
        startTrackingCalled = true
    }

    var accessibilityGrantedCount = 0

    func accessibilityGranted() {
        accessibilityGrantedCount += 1
    }

    func stopTracking() {
        stopTrackingCalled = true
    }
}
