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
        tracker = makeTracker()
    }

    private func makeTracker(worker: @escaping WorkExecutor = Executors.immediate,
                             center: NotificationCenter? = nil) -> WindowTracker {
        WindowTracker(accessibilityService: accessibility, mruTracker: mru, registrar: registrar,
                      runningAppPIDs: { [unowned self] in self.pids }, notificationCenter: center ?? self.center,
                      worker: worker, main: Executors.immediate)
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
                                registrar: registrar, runningAppPIDs: { [] }, notificationCenter: center,
                                worker: Executors.immediate, main: Executors.immediate)
        postActivation()
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty, "deallocated tracker's observers are gone")
    }

    // MARK: - Q4 AX observers

    func testStartTracking_registersRunningAppsExceptSelf() {
        pids = [4001, ownPID, 4002]
        tracker.startTracking()
        XCTAssertEqual(registrar.registered.keys.sorted(), [4001, 4002])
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

    func testTerminate_unregistersThatAppOnly() {
        tracker.startTracking()
        tracker.appTerminated(pid: 4001)
        XCTAssertEqual(registrar.unregistered, [4001])
        XCTAssertEqual(tracker.observedPIDs, [4002])
        XCTAssertEqual(registrar.detached.count, 1, "run-loop source removed")
    }

    func testTerminateNotification_isWired() {
        tracker.startTracking()
        center.post(name: NSWorkspace.didTerminateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current])
        drainMain()
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002], "own pid was never observed; others untouched")
    }

    func testOwnPID_isNeverObserved() {
        tracker.startTracking()
        tracker.appLaunched(pid: ownPID, isRegular: true)
        tracker.appActivated(pid: ownPID)
        XCTAssertFalse(registrar.registerAttempts.contains(ownPID))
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

    // MARK: - Codex F5: AX IPC off main

    func testRegistration_runsOnWorkerNotInline() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        tracker.startTracking()
        XCTAssertTrue(registrar.registerAttempts.isEmpty, "no AX IPC inline on main")

        worker.runAll()
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002])
        XCTAssertEqual(registrar.attached.count, 2, "attached (run loop) after the worker result")
    }

    func testRegistration_realQueue_isOffMainThread() {
        tracker = WindowTracker(accessibilityService: accessibility, mruTracker: mru, registrar: registrar,
                                runningAppPIDs: { [4001] }, notificationCenter: center)
        tracker.startTracking()
        let deadline = Date().addingTimeInterval(2)
        while tracker.observedPIDs.isEmpty && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(tracker.observedPIDs, [4001])
        XCTAssertEqual(registrar.registerOnMainThread, [false])
    }

    func testTimeoutApplied_beforeRegistration() {
        var events: [String] = []
        accessibility.onApplyTimeout = { events.append("timeout") }
        registrar.onRegister = { events.append("register \($0)") }
        registrar.succeeds = false
        tracker.startTracking()
        registrar.succeeds = true
        tracker.accessibilityGranted()
        XCTAssertEqual(events, ["timeout", "register 4001", "register 4002",
                                "timeout", "register 4001", "register 4002"])
    }

    func testFocusQuery_runsOnWorker_promotesOnMain() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        stubFocusedWindow(77)
        tracker.startTracking()
        worker.runAll()

        tracker.appActivated(pid: ownPID)
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty, "focused-window query not inline")
        worker.runAll()
        XCTAssertEqual(mru.promoteToFrontCalls, [77])
    }

    func testFocusChangeCallback_resolvesOnWorker() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        let element = AXUIElementCreateSystemWide()
        accessibility.stubWindowID(55, for: element)
        tracker.handleFocusedWindowChanged(element)
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty)
        worker.runAll()
        XCTAssertEqual(mru.promoteToFrontCalls, [55])
    }

    func testStopBeforeWorkerResult_discardsObserver() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        tracker.startTracking()
        tracker.stopTracking()
        worker.runAll()                               // registration completes after stop
        worker.runAll()                               // discard runs on the worker too
        XCTAssertTrue(tracker.observedPIDs.isEmpty)
        XCTAssertTrue(registrar.attached.isEmpty, "never attached to the run loop")
        XCTAssertEqual(Set(registrar.unregistered), [4001, 4002], "and unregistered")
    }

    func testRestartBeforeWorkerResult_keepsOnlyNewGeneration() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        tracker.startTracking()                       // generation 1 registration queued
        tracker.stopTracking()
        tracker.startTracking()                       // generation 2 registration queued
        worker.runAll()
        worker.runAll()
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002])
        XCTAssertEqual(registrar.attached.count, 2)
    }

    func testPromotionAfterStop_isDropped() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        stubFocusedWindow(77)
        tracker.startTracking()
        tracker.appActivated(pid: ownPID)
        tracker.stopTracking()
        worker.runAll()
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty)
    }

    func testDuplicateInstallWhilePending_registersOnce() {
        let worker = ManualExecutor()
        tracker = makeTracker(worker: worker.executor)
        tracker.startTracking()
        tracker.accessibilityGranted()                // same pids still pending
        tracker.appActivated(pid: 4001)
        worker.runAll()
        XCTAssertEqual(registrar.registerAttempts.sorted(), [4001, 4002])
    }

    // MARK: - Codex F7: deinit removes every token

    func testDeinit_removesEveryWorkspaceToken() {
        let spy = SpyNotificationCenter()
        weak var weakTracker: WindowTracker?
        autoreleasepool {
            let local = makeTracker(center: spy)
            local.startTracking()
            weakTracker = local
        }
        XCTAssertNil(weakTracker, "tracker is released (no retain cycle)")
        XCTAssertEqual(spy.added.count, 3)
        XCTAssertEqual(Set(spy.removed), Set(spy.added), "every token added is removed on deinit")
    }

    func testStopTracking_removesEveryWorkspaceToken() {
        let spy = SpyNotificationCenter()
        tracker = makeTracker(center: spy)
        tracker.startTracking()
        tracker.stopTracking()
        XCTAssertEqual(Set(spy.removed), Set(spy.added))
        XCTAssertEqual(spy.added.count, 3)
    }
}

/// Records observer tokens handed out and removed.
final class SpyNotificationCenter: NotificationCenter {
    private(set) var added: [ObjectIdentifier] = []
    private(set) var removed: [ObjectIdentifier] = []

    override func addObserver(forName name: NSNotification.Name?, object obj: Any?, queue: OperationQueue?,
                              using block: @escaping @Sendable (Notification) -> Void) -> NSObjectProtocol {
        let token = super.addObserver(forName: name, object: obj, queue: queue, using: block)
        added.append(ObjectIdentifier(token))
        return token
    }

    override func removeObserver(_ observer: Any) {
        removed.append(ObjectIdentifier(observer as AnyObject))
        super.removeObserver(observer)
    }
}
