import XCTest
import ApplicationServices
@testable import AltTab

/// The per-app AX observer lifecycle (ARCH-DEEPEN C4): apps in, notifications out. Carries the 06-04/06-05
/// guarantees (retry after grant, IPC on the worker, stale results discarded, own PID never observed).
final class AppObserversTests: XCTestCase {
    private var registrar: MockAXObserverRegistrar!
    private var timeouts = 0
    private var observers: AppObservers!
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    override func setUp() {
        super.setUp()
        registrar = MockAXObserverRegistrar()
        timeouts = 0
        observers = make()
    }

    override func tearDown() {
        observers.stop()
        observers = nil
        super.tearDown()
    }

    private func make(worker: @escaping WorkExecutor = Executors.immediate) -> AppObservers {
        AppObservers(registrar: registrar, applyTimeout: { [unowned self] in self.timeouts += 1 },
                     worker: worker, main: Executors.immediate)
    }

    // MARK: Registration

    func testObserve_registersExceptSelf() {
        observers.start()
        observers.observe(pids: [4001, ownPID, 4002])
        XCTAssertEqual(observers.observedPIDs, [4001, 4002])
        XCTAssertEqual(registrar.attached.count, 2)
    }

    func testObserve_beforeStart_doesNothing() {
        observers.observe(pids: [4001])
        XCTAssertTrue(registrar.registerAttempts.isEmpty)
    }

    func testFailedRegistration_isNotKept_andRetried() {
        registrar.succeeds = false
        observers.start()
        observers.observe(pids: [4001])
        XCTAssertTrue(observers.observedPIDs.isEmpty, "nothing kept while untrusted")
        registrar.succeeds = true
        observers.observe(pids: [4001])
        XCTAssertEqual(observers.observedPIDs, [4001])
    }

    func testObserve_alreadyObserved_doesNotRegisterAgain() {
        observers.start()
        observers.observe(pids: [4001])
        observers.observe(pids: [4001])
        XCTAssertEqual(registrar.registerAttempts, [4001])
    }

    func testTimeoutApplied_beforeEachBatch() {
        var events: [String] = []
        observers = AppObservers(registrar: registrar, applyTimeout: { events.append("timeout") },
                                 worker: Executors.immediate, main: Executors.immediate)
        registrar.onRegister = { events.append("register \($0)") }
        observers.start()
        observers.observe(pids: [4001, 4002])
        XCTAssertEqual(events, ["timeout", "register 4001", "register 4002"])
    }

    func testRegistrationContext_isTheObservers() throws {
        observers.start()
        observers.observe(pids: [4001])
        let context = try XCTUnwrap(registrar.lastContext)
        XCTAssertTrue(Unmanaged<AppObservers>.fromOpaque(context).takeUnretainedValue() === observers)
    }

    // MARK: Removal

    func testForget_unregistersThatAppOnly() {
        observers.start()
        observers.observe(pids: [4001, 4002])
        observers.forget(pid: 4001)
        XCTAssertEqual(registrar.unregistered, [4001])
        XCTAssertEqual(observers.observedPIDs, [4002])
        XCTAssertEqual(registrar.detached.count, 1, "run-loop source removed")
    }

    func testStop_unregistersAll() {
        observers.start()
        observers.observe(pids: [4001, 4002])
        observers.stop()
        XCTAssertEqual(Set(registrar.unregistered), [4001, 4002])
        XCTAssertTrue(observers.observedPIDs.isEmpty)
    }

    func testDeinit_unregistersAll() {
        observers.start()
        observers.observe(pids: [4001])
        observers = make()
        XCTAssertEqual(registrar.unregistered, [4001])
    }

    // MARK: Worker / main split (06-05 F5)

    func testRegistration_runsOnWorker_attachesOnMainAfterResult() {
        let worker = ManualExecutor()
        observers = make(worker: worker.executor)
        observers.start()
        observers.observe(pids: [4001, 4002])
        XCTAssertTrue(registrar.registerAttempts.isEmpty, "no AX IPC inline")
        worker.runAll()
        XCTAssertEqual(observers.observedPIDs, [4001, 4002])
        XCTAssertEqual(registrar.attached.count, 2)
    }

    func testRealQueue_registersOffMainThread() {
        observers = AppObservers(registrar: registrar, applyTimeout: {},
                                 worker: { WindowTracker.axQueue.async(execute: $0) },
                                 main: { DispatchQueue.main.async(execute: $0) })
        observers.start()
        observers.observe(pids: [4001])
        let deadline = Date().addingTimeInterval(2)
        while observers.observedPIDs.isEmpty && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(observers.observedPIDs, [4001])
        XCTAssertEqual(registrar.registerOnMainThread, [false])
    }

    func testDuplicateWhilePending_registersOnce() {
        let worker = ManualExecutor()
        observers = make(worker: worker.executor)
        observers.start()
        observers.observe(pids: [4001, 4002])
        observers.observe(pids: [4001])
        worker.runAll()
        XCTAssertEqual(registrar.registerAttempts.sorted(), [4001, 4002])
    }

    func testStopBeforeWorkerResult_discardsObserver() {
        let worker = ManualExecutor()
        observers = make(worker: worker.executor)
        observers.start()
        observers.observe(pids: [4001, 4002])
        observers.stop()
        worker.runAll()                               // registration completes after stop
        worker.runAll()                               // discard runs on the worker too
        XCTAssertTrue(observers.observedPIDs.isEmpty)
        XCTAssertTrue(registrar.attached.isEmpty, "never attached to the run loop")
        XCTAssertEqual(Set(registrar.unregistered), [4001, 4002], "and unregistered")
    }

    func testRestartBeforeWorkerResult_keepsOnlyNewGeneration() {
        let worker = ManualExecutor()
        observers = make(worker: worker.executor)
        observers.start()
        observers.observe(pids: [4001, 4002])
        observers.stop()
        observers.start()
        observers.observe(pids: [4001, 4002])
        worker.runAll()
        worker.runAll()
        XCTAssertEqual(observers.observedPIDs, [4001, 4002])
        XCTAssertEqual(registrar.attached.count, 2)
    }

    // MARK: Notifications out

    func testNotificationNames_mapBothWays() {
        for kind in AXWindowNotification.allCases {
            XCTAssertEqual(AXWindowNotification(name: kind.name), kind)
        }
        XCTAssertNil(AXWindowNotification(name: "AXSomethingElse"))
    }

    func testHandle_deliversKindElementAndPid_whileActive() {
        var received: [(AXWindowNotification, pid_t)] = []
        observers.onNotification = { kind, _, pid in received.append((kind, pid)) }
        observers.handle(name: kAXWindowCreatedNotification, element: AXUIElementCreateApplication(4321))
        XCTAssertTrue(received.isEmpty, "inactive observers deliver nothing")

        observers.start()
        observers.handle(name: kAXWindowCreatedNotification, element: AXUIElementCreateApplication(4321))
        observers.handle(name: "AXUnknown", element: AXUIElementCreateApplication(4321))
        XCTAssertEqual(received.map { $0.0 }, [.windowCreated])
        XCTAssertEqual(received.map { $0.1 }, [4321], "pid read locally from the element")
    }

    // MARK: 07-12 Codex 6: per-registration tokens

    func testForgetWhileRegistering_cancelsTheRegistration() {
        let worker = ManualExecutor()
        observers = make(worker: worker.executor)
        observers.start()
        observers.observe(pids: [4001])
        observers.forget(pid: 4001)                    // the app quit while registration is in flight
        worker.runAll()
        worker.runAll()
        XCTAssertTrue(observers.observedPIDs.isEmpty, "never attached after quit")
        XCTAssertEqual(registrar.unregistered, [4001], "and unregistered")
    }

    func testStaleCompletion_doesNotClearANewerRegistration() {
        let worker = ManualExecutor()
        observers = make(worker: worker.executor)
        observers.start()
        observers.observe(pids: [4001])                // registration A
        observers.forget(pid: 4001)                    // cancelled
        observers.observe(pids: [4001])                // registration B (the app came back / a retry)
        XCTAssertEqual(registrar.registerAttempts, [], "both still queued")
        worker.runAll()                                // A and B complete, in order
        worker.runAll()
        XCTAssertEqual(observers.observedPIDs, [4001], "B is attached; A's late completion neither attached nor "
                       + "cleared B's marker")
        XCTAssertEqual(registrar.attached.count, 1)
    }
}
