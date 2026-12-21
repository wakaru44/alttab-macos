import XCTest
@testable import AltTab

final class WindowTrackingIntegrationTests: XCTestCase {
    var mockAccessibility: MockAccessibilityService!
    var mockMRU: MockMRUTracker!
    var tracker: WindowTracker!

    override func setUp() {
        super.setUp()
        mockAccessibility = MockAccessibilityService()
        mockMRU = MockMRUTracker()
        tracker = WindowTracker(accessibilityService: mockAccessibility, mruTracker: mockMRU)
    }

    override func tearDown() {
        tracker.stopTracking()
        tracker = nil
        super.tearDown()
    }

    // MARK: - Observer Lifecycle (TEST-07, TEST-08)

    func testStartTracking_doesNotCrash() {
        // WindowTracker.startTracking() installs NSWorkspace observers and AXObservers
        // With mock accessibility, AXObserver creation will fail (no real apps) but shouldn't crash
        tracker.startTracking()
        // If we get here, no crash occurred
    }

    func testStopTracking_doesNotCrash() {
        tracker.startTracking()
        tracker.stopTracking()
        // Verify cleanup doesn't crash
    }

    func testStopTracking_canBeCalledMultipleTimes() {
        tracker.startTracking()
        tracker.stopTracking()
        tracker.stopTracking()
        // No crash on double stop
    }

    // MARK: - App activation -> MRU promotion (TEST-07)

    func testActivationNotification_promotesFocusedWindowInMRU() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let axApp = AXUIElementCreateApplication(ownPID)
        mockAccessibility.stubbedFocusedWindow[ownPID] = axApp
        mockAccessibility.stubWindowID(88888, for: axApp)

        tracker.startTracking()
        postWorkspaceNotification(
            NSWorkspace.didActivateApplicationNotification,
            app: NSRunningApplication.current
        )

        XCTAssertTrue(spinUntil { self.mockMRU.promoteToFrontCalls.contains(88888) },
                      "activation of an app should promote its focused window")
        XCTAssertEqual(mockMRU.promoteToFrontCalls.filter { $0 == 88888 }, [88888])
    }

    func testActivationNotification_withoutUserInfo_doesNotPromote() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let axApp = AXUIElementCreateApplication(ownPID)
        mockAccessibility.stubbedFocusedWindow[ownPID] = axApp
        mockAccessibility.stubWindowID(88888, for: axApp)

        tracker.startTracking()
        postWorkspaceNotification(NSWorkspace.didActivateApplicationNotification, app: nil)
        drainMainQueue()

        XCTAssertFalse(mockMRU.promoteToFrontCalls.contains(88888))
    }

    func testActivationNotification_appWithoutFocusedWindow_doesNotPromote() {
        // No stubbedFocusedWindow for own PID: handler must bail out quietly.
        tracker.startTracking()
        postWorkspaceNotification(
            NSWorkspace.didActivateApplicationNotification,
            app: NSRunningApplication.current
        )
        drainMainQueue()

        XCTAssertFalse(mockMRU.promoteToFrontCalls.contains(88888))
    }

    // MARK: - NSWorkspace notification handling (TEST-08)

    func testTerminateNotification_withoutUserInfo_doesNotCrashOrPromote() {
        tracker.startTracking()

        // Observed on NSWorkspace.shared.notificationCenter (not NotificationCenter.default).
        postWorkspaceNotification(NSWorkspace.didTerminateApplicationNotification, app: nil)
        drainMainQueue()

        XCTAssertTrue(mockMRU.promoteToFrontCalls.isEmpty)
    }

    // MARK: - Helpers

    private func postWorkspaceNotification(_ name: Notification.Name, app: NSRunningApplication?) {
        let userInfo: [AnyHashable: Any]? = app.map { [NSWorkspace.applicationUserInfoKey: $0] }
        NSWorkspace.shared.notificationCenter.post(
            name: name,
            object: NSWorkspace.shared,
            userInfo: userInfo
        )
    }

    /// Spins the main run loop (observers use `queue: .main`) until `condition` holds or timeout.
    private func spinUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }
}
