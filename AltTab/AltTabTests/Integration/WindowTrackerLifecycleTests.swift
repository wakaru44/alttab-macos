import XCTest
import ApplicationServices
@testable import AltTab

/// Q4 / Q5: observers removed by token, AX observers re-armed after the Accessibility grant.
/// Uses a private NotificationCenter so the host app's own tracker never sees these posts.
final class WindowTrackerLifecycleTests: XCTestCase {
    private var accessibility: MockAccessibilityService!
    private var mru: MockMRUTracker!
    private var registrar: MockAXObserverRegistrar!
    private var center: NotificationCenter!
    private var pids: [pid_t] = []
    private var tracker: WindowTracker!

    private let ownPID = ProcessInfo.processInfo.processIdentifier

    override func setUp() {
        super.setUp()
        accessibility = MockAccessibilityService()
        mru = MockMRUTracker()
        registrar = MockAXObserverRegistrar()
        center = NotificationCenter()
        pids = [4001, 4002]
        tracker = WindowTracker(accessibilityService: accessibility, mruTracker: mru, registrar: registrar,
                                runningAppPIDs: { [unowned self] in self.pids }, notificationCenter: center)
    }

    override func tearDown() {
        tracker.stopTracking()
        tracker = nil
        super.tearDown()
    }

    private func stubFocusedWindow(_ windowID: CGWindowID) {
        let element = AXUIElementCreateApplication(ownPID)
        accessibility.stubbedFocusedWindow[ownPID] = element
        accessibility.stubWindowID(windowID, for: element)
    }

    private func postActivation() {
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        drainMain()
    }

    private func drainMain() {
        let drained = expectation(description: "main")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    // MARK: - Q5 workspace observers

    func testStopTracking_removesWorkspaceObservers() {
        stubFocusedWindow(77)
        tracker.startTracking()
        postActivation()
        XCTAssertEqual(mru.promoteToFrontCalls, [77])

        tracker.stopTracking()
        postActivation()
        XCTAssertEqual(mru.promoteToFrontCalls, [77], "no observer left after stopTracking")
    }

    func testStartTrackingTwice_promotesOnce() {
        stubFocusedWindow(77)
        tracker.startTracking()
        tracker.startTracking()
        postActivation()
        XCTAssertEqual(mru.promoteToFrontCalls, [77])
        XCTAssertEqual(registrar.registerAttempts, [4001, 4002])
    }

    func testRestartAfterStop_observesAgain() {
        stubFocusedWindow(77)
        tracker.startTracking()
        tracker.stopTracking()
        tracker.startTracking()
        postActivation()
        XCTAssertEqual(mru.promoteToFrontCalls, [77])
    }

    func testDeinit_removesObservers() {
        stubFocusedWindow(77)
        tracker.startTracking()
        tracker = WindowTracker(accessibilityService: accessibility, mruTracker: mru,
                                registrar: registrar, runningAppPIDs: { [] }, notificationCenter: center)
        postActivation()
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty, "deallocated tracker's observers are gone")
    }

    // MARK: - Q4 AX observers

    func testStartTracking_registersRunningAppsExceptSelf() {
        pids = [4001, ownPID, 4002]
        tracker.startTracking()
        XCTAssertEqual(registrar.observedPIDsSorted, [4001, 4002])
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002])
    }

    func testFailedRegistration_isRetriedOnAccessibilityGranted() {
        registrar.succeeds = false
        tracker.startTracking()
        XCTAssertTrue(tracker.observedPIDs.isEmpty, "nothing kept while untrusted")

        registrar.succeeds = true
        tracker.accessibilityGranted()

        XCTAssertEqual(tracker.observedPIDs, [4001, 4002])
    }

    func testAccessibilityGranted_doesNotDuplicateObservers() {
        tracker.startTracking()
        tracker.accessibilityGranted()
        XCTAssertEqual(registrar.registerAttempts, [4001, 4002])
    }

    func testAccessibilityGranted_beforeStart_doesNothing() {
        tracker.accessibilityGranted()
        XCTAssertTrue(registrar.registerAttempts.isEmpty)
    }

    func testAccessibilityGranted_picksUpAppsLaunchedMeanwhile() {
        tracker.startTracking()
        pids.append(4003)
        tracker.accessibilityGranted()
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002, 4003])
    }

    func testTerminate_unregistersObserver() {
        tracker.startTracking()
        tracker.stopTracking()
        XCTAssertEqual(Set(registrar.unregistered), [4001, 4002])
        XCTAssertTrue(tracker.observedPIDs.isEmpty)
    }

    func testTerminateNotification_unregistersThatApp() {
        pids = [ownPID]
        registrar.succeeds = true
        tracker.startTracking()
        tracker.appLaunched(pid: ownPID, isRegular: true)   // force an observer for our own pid
        XCTAssertEqual(tracker.observedPIDs, [ownPID])

        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        drainMain()
        XCTAssertEqual(registrar.unregistered, [ownPID])
        XCTAssertTrue(tracker.observedPIDs.isEmpty)
    }

    func testLaunch_regularApp_registers_accessoryApp_doesNot() {
        tracker.startTracking()
        tracker.appLaunched(pid: 5001, isRegular: true)
        tracker.appLaunched(pid: 5002, isRegular: false)
        XCTAssertTrue(tracker.observedPIDs.contains(5001))
        XCTAssertFalse(tracker.observedPIDs.contains(5002))
    }

    func testActivation_armsMissingObserver() {
        registrar.succeeds = false
        tracker.startTracking()
        registrar.succeeds = true
        tracker.appActivated(pid: 4001)
        XCTAssertEqual(tracker.observedPIDs, [4001])
    }

    func testFocusedWindowCallback_promotesWindow() {
        let element = AXUIElementCreateSystemWide()
        accessibility.stubWindowID(55, for: element)
        tracker.handleFocusedWindowChanged(element)
        XCTAssertEqual(mru.promoteToFrontCalls, [55])

        tracker.handleFocusedWindowChanged(AXUIElementCreateApplication(1))   // no window ID
        XCTAssertEqual(mru.promoteToFrontCalls, [55])
    }

    func testRegistrationContext_isTheTracker() throws {
        tracker.startTracking()
        let context = try XCTUnwrap(registrar.lastContext)
        XCTAssertTrue(Unmanaged<WindowTracker>.fromOpaque(context).takeUnretainedValue() === tracker)
    }

    func testRegularAppPIDs_onlyReturnsRegularApps() {
        for pid in WindowTracker.regularAppPIDs() {
            XCTAssertEqual(NSRunningApplication(processIdentifier: pid)?.activationPolicy ?? .regular, .regular)
        }
    }
}

private extension MockAXObserverRegistrar {
    var observedPIDsSorted: [pid_t] { registered.keys.sorted() }
}
