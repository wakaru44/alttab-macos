import XCTest
import ApplicationServices
@testable import AltTab

/// The tracker as an adapter: system notification → `WindowEvent` → store (07-CONTEXT §5).
/// Uses a private NotificationCenter so the host app's own tracker never sees these posts, a scripted facts
/// provider and a real `WindowStore`.
final class WindowTrackerTests: XCTestCase {
    private var registrar: MockAXObserverRegistrar!
    private var facts: StubFacts!
    private var store: WindowStore!
    private var center: NotificationCenter!
    private var pids: [pid_t] = []
    private var tracker: WindowTracker!

    private let editor = TreeFacts.app(4001, name: "Editor")
    private let browser = TreeFacts.app(4002, name: "Browser")

    override func setUp() {
        super.setUp()
        registrar = MockAXObserverRegistrar()
        facts = StubFacts()
        facts.apps = [editor, browser]
        facts.ax = [4001: [TreeFacts.ax(1, pid: 4001), TreeFacts.ax(2, pid: 4001)],
                    4002: [TreeFacts.ax(3, pid: 4002)]]
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(3, pid: 4002), TreeFacts.cg(2, pid: 4001)]
        store = WindowStore(excludedPID: 1)
        center = NotificationCenter()
        pids = [4001, 4002]
        tracker = make()
    }

    override func tearDown() {
        tracker.stopTracking()
        tracker = nil
        super.tearDown()
    }

    private func make(worker: @escaping WorkExecutor = Executors.immediate,
                      liveness: @escaping WorkExecutor = Executors.immediate,
                      settle: @escaping WorkExecutor = Executors.immediate,
                      center: NotificationCenter? = nil,
                      log: ((String) -> Void)? = { _ in }) -> WindowTracker {
        WindowTracker(accessibilityService: MockAccessibilityService(), store: store, registrar: registrar,
                      facts: facts, runningAppPIDs: { [unowned self] in self.pids },
                      notificationCenter: center ?? self.center,
                      worker: worker, liveness: liveness, settle: settle, log: log, main: Executors.immediate)
    }

    private var order: [CGWindowID] { store.snapshot.recency }

    private func post(_ name: Notification.Name, app: NSRunningApplication? = .current) {
        let info: [AnyHashable: Any]? = app.map { [NSWorkspace.applicationUserInfoKey: $0] }
        center.post(name: name, object: nil, userInfo: info)
    }

    // MARK: Start, grant

    func testStart_observesAppsAndSeedsStoreFromFullScan() {
        tracker.startTracking()
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002])
        XCTAssertEqual(order, [1, 3, 2], "seeded in CG z-order")
        XCTAssertEqual(store.snapshot.violations(), [])
    }

    func testWithoutALog_asInRelease_scansReachTheStoreTheSame() {
        tracker = make(log: nil)
        tracker.startTracking()
        XCTAssertEqual(order, [1, 3, 2])
    }

    /// 08-12: what a trace checkpoint must know: work that began before it and reaches the store after it.
    func testInFlight_countsScansLivenessAndSettle_untilTheyReachTheStore() {
        let worker = ManualExecutor(), liveness = ManualExecutor(), settle = ManualExecutor()
        tracker = make(worker: worker.executor, liveness: liveness.executor, settle: settle.executor)
        tracker.startTracking()
        tracker.refreshLiveness()
        XCTAssertEqual(tracker.inFlight, 2)
        worker.runAll()
        liveness.runAll()
        XCTAssertEqual(tracker.inFlight, 0)
        facts.cg = nil                         // a scan that sends nothing is finished too
        tracker.spaceOrWakeChanged()
        worker.runAll()
        XCTAssertEqual(tracker.inFlight, 1, "the settle rescan is still to come")
        settle.runAll()
        worker.runAll()
        XCTAssertEqual(tracker.inFlight, 0)
    }

    func testStartTwice_isIdempotent() {
        tracker.startTracking()
        tracker.startTracking()
        XCTAssertEqual(registrar.registerAttempts, [4001, 4002])
    }

    func testGrant_rearmsObserversAndScans() {
        registrar.succeeds = false
        facts.failing = [4001, 4002]
        facts.cg = nil                         // before the grant nothing answers
        tracker.startTracking()
        XCTAssertTrue(tracker.observedPIDs.isEmpty)
        XCTAssertTrue(order.isEmpty)

        registrar.succeeds = true
        facts.failing = []
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(2, pid: 4001), TreeFacts.cg(3, pid: 4002)]
        tracker.accessibilityGranted()
        XCTAssertEqual(tracker.observedPIDs, [4001, 4002])
        XCTAssertEqual(Set(order), [1, 2, 3])
    }

    func testStartThenGrant_listsOtherSpaceWindowOfRegularApp() {
        // Founder H1 sequence: AltTab starts untrusted (AX fails), then Accessibility is granted.
        // Window 8 of the editor sits on another Space: never on screen, never listed by AX.
        facts.failing = [4001, 4002]
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(8, pid: 4001, onScreen: false)]
        tracker.startTracking()
        XCTAssertTrue(order.contains(8), "admitted as a candidate before the grant")

        facts.failing = []
        facts.ax = [4001: [TreeFacts.ax(1, pid: 4001)], 4002: []]
        tracker.accessibilityGranted()
        XCTAssertEqual(Set(order), [1, 8])
        XCTAssertEqual(store.orderedWindows().first { $0.windowID == 8 }?.placement, .elsewhere)
    }

    func testSpaceChange_rescansOnceMoreAfterTheTransitionSettles() {
        let settle = ManualExecutor()
        tracker = make(settle: settle.executor)
        tracker.startTracking()
        // Candidate 8 (never confirmed) is still reported on screen during the transition: not admitted yet.
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(2, pid: 4001), TreeFacts.cg(3, pid: 4002),
                    TreeFacts.cg(8, pid: 4001, onScreen: true)]
        post(NSWorkspace.activeSpaceDidChangeNotification, app: nil)
        XCTAssertFalse(order.contains(8))
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(2, pid: 4001), TreeFacts.cg(3, pid: 4002),
                    TreeFacts.cg(8, pid: 4001, onScreen: false)]
        settle.runAll()
        XCTAssertTrue(order.contains(8), "the settle scan admits it")
    }

    func testScans_areDeepExceptDestroyedRescans() {
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(2, pid: 4001), TreeFacts.cg(3, pid: 4002),
                    TreeFacts.cg(8, pid: 4001, onScreen: false, title: "on Space 2")]
        facts.discoverable = [4001: [TreeFacts.ax(8, pid: 4001, title: "on Space 2")]]
        tracker.startTracking()
        XCTAssertEqual(facts.discoveryCalls, [4001], "start scan is deep")
        XCTAssertNotNil(store.snapshot.windows[8]?.membership.element, "other-Space window confirmed at launch")

        facts.ax[4001] = [TreeFacts.ax(1, pid: 4001)]
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(3, pid: 4002),
                    TreeFacts.cg(8, pid: 4001, onScreen: false, title: "on Space 2"),
                    TreeFacts.cg(9, pid: 4001, onScreen: false, title: "new elsewhere")]
        tracker.handle(.elementDestroyed, element: TreeFacts.element(2), pid: 0)
        XCTAssertEqual(facts.discoveryCalls, [4001], "a destroyed-element rescan stays shallow")
    }

    func testEventLog_recordsSpaceChangeScanAndRejections() {
        var lines: [String] = []
        tracker = WindowTracker(accessibilityService: MockAccessibilityService(), store: store, registrar: registrar,
                                facts: facts, runningAppPIDs: { [4001, 4002] }, notificationCenter: center,
                                worker: Executors.immediate, liveness: Executors.immediate,
                                settle: { _ in }, log: { lines.append($0) }, main: Executors.immediate)
        tracker.startTracking()
        facts.cg?.append(TreeFacts.cg(30, pid: 4002, size: 40))
        post(NSWorkspace.activeSpaceDidChangeNotification, app: nil)
        XCTAssertTrue(lines.contains { $0.hasPrefix("scan start deep: 3 CG rows; AX Editor=2 Browser=1") }, "\(lines)")
        XCTAssertTrue(lines.contains(NSWorkspace.activeSpaceDidChangeNotification.rawValue))
        XCTAssertTrue(lines.contains { $0.hasPrefix("applied space/wake: store 3 -> 3") })
        XCTAssertTrue(lines.contains { $0.contains("30 Browser '' 40x40: small") }, "\(lines)")
        XCTAssertEqual(WindowTracker.describe(nil, reason: "x", deep: false), "scan x: CG failed, nothing sent")
    }

    func testGrant_beforeStart_doesNothing() {
        tracker.accessibilityGranted()
        XCTAssertTrue(registrar.registerAttempts.isEmpty)
        XCTAssertTrue(order.isEmpty)
    }

    // MARK: Workspace events

    func testActivation_focusesTheAppsFocusedWindow_andArmsObserver() {
        registrar.succeeds = false
        tracker.startTracking()
        registrar.succeeds = true
        facts.focused[4001] = TreeFacts.ax(2, pid: 4001)
        tracker.appActivated(pid: 4001)
        XCTAssertEqual(order.first, 2)
        XCTAssertEqual(tracker.observedPIDs, [4001])
    }

    func testActivation_ofNewWindow_upsertsAndFronts() {
        tracker.startTracking()
        facts.focused[4002] = TreeFacts.ax(9, pid: 4002)
        tracker.appActivated(pid: 4002)
        XCTAssertEqual(order.first, 9)
    }

    func testActivation_withoutFocusedWindow_keepsOrder() {
        tracker.startTracking()
        let before = order
        tracker.appActivated(pid: 4001)
        XCTAssertEqual(order, before)
    }

    func testLaunch_regularApp_observesAndScansIt_accessoryIgnored() {
        tracker.startTracking()
        let mail = TreeFacts.app(5001, name: "Mail")
        facts.apps.append(mail)
        facts.ax[5001] = [TreeFacts.ax(50, pid: 5001)]
        facts.cg?.append(TreeFacts.cg(50, pid: 5001))
        tracker.appLaunched(pid: 5001, isRegular: true)
        tracker.appLaunched(pid: 5002, isRegular: false)
        XCTAssertTrue(tracker.observedPIDs.contains(5001))
        XCTAssertFalse(tracker.observedPIDs.contains(5002))
        XCTAssertEqual(store.snapshot.children(of: 5001), [50])
    }

    func testTerminate_forgetsObserverAndWindows() {
        tracker.startTracking()
        tracker.appTerminated(pid: 4001)
        XCTAssertEqual(registrar.unregistered, [4001])
        XCTAssertEqual(order, [3])
    }

    func testHideUnhide_flowToPlacement() {
        tracker.startTracking()
        tracker.appHidden(pid: 4002, true)
        XCTAssertEqual(store.snapshot.placement(of: 3), .appHidden)
        tracker.appHidden(pid: 4002, false)
        XCTAssertEqual(store.snapshot.placement(of: 3), .onCurrentSpace)
    }

    func testWorkspaceNotifications_areWired() {
        tracker.startTracking()
        post(NSWorkspace.didHideApplicationNotification)
        post(NSWorkspace.didUnhideApplicationNotification)
        post(NSWorkspace.didTerminateApplicationNotification)
        post(NSWorkspace.didActivateApplicationNotification, app: nil)   // no user info: ignored
        XCTAssertEqual(Set(order), [1, 2, 3], "the host app has no windows here; nothing else changes")

        // Space change: AX on the new Space lists window 4 of the browser; window 3 is now elsewhere.
        facts.ax[4002] = [TreeFacts.ax(4, pid: 4002)]
        facts.cg = [TreeFacts.cg(4, pid: 4002), TreeFacts.cg(1, pid: 4001, onScreen: false),
                    TreeFacts.cg(2, pid: 4001, onScreen: false), TreeFacts.cg(3, pid: 4002, onScreen: false)]
        facts.ax[4001] = []
        post(NSWorkspace.activeSpaceDidChangeNotification, app: nil)
        XCTAssertEqual(Set(order), [1, 2, 3, 4], "other-Space windows stay; the new one is admitted")
        XCTAssertEqual(store.snapshot.placement(of: 3), .elsewhere)

        facts.cg = [TreeFacts.cg(4, pid: 4002)]
        post(NSWorkspace.didWakeNotification, app: nil)
        XCTAssertEqual(order, [4], "wake grooms dead windows")
    }

    // MARK: AX notifications

    func testFocusedWindowChanged_sameApp_reorders() {
        tracker.startTracking()
        let element = TreeFacts.element(2)
        facts.elementFacts = [(element, TreeFacts.ax(2, pid: 4001, element: element))]
        tracker.handle(.focusedWindowChanged, element: element, pid: 4001)
        XCTAssertEqual(store.snapshot.children(of: 4001), [2, 1], "focus inside one app counts")
    }

    func testWindowCreatedThenFocused_frontsNewWindow() {
        tracker.startTracking()
        let element = TreeFacts.element(7)
        facts.elementFacts = [(element, TreeFacts.ax(7, pid: 4001, element: element))]
        tracker.handle(.windowCreated, element: element, pid: 4001)
        XCTAssertEqual(order.last, 7)
        tracker.handle(.focusedWindowChanged, element: element, pid: 4001)
        XCTAssertEqual(order.first, 7)
    }

    func testMiniaturizeAndTitle_updateTheWindow() {
        tracker.startTracking()
        let element = TreeFacts.element(1)
        facts.elementFacts = [(element, TreeFacts.ax(1, pid: 4001, title: "Renamed", minimized: true,
                                                     element: element))]
        tracker.handle(.windowMiniaturized, element: element, pid: 4001)
        XCTAssertEqual(store.snapshot.placement(of: 1), .minimized)
        XCTAssertEqual(store.snapshot.windows[1]?.title, "Renamed")
        facts.elementFacts = [(element, TreeFacts.ax(1, pid: 4001, title: "Back", element: element))]
        tracker.handle(.windowDeminiaturized, element: element, pid: 4001)
        tracker.handle(.titleChanged, element: element, pid: 4001)
        XCTAssertEqual(store.snapshot.placement(of: 1), .onCurrentSpace)
        XCTAssertEqual(store.snapshot.windows[1]?.title, "Back")
    }

    func testNotificationForNonWindowElement_isDropped() {
        tracker.startTracking()
        let before = order
        tracker.handle(.titleChanged, element: TreeFacts.element(99), pid: 4001)
        XCTAssertEqual(order, before)
    }

    func testElementDestroyed_removesWindow_andRescansItsApp() {
        tracker.startTracking()
        facts.ax[4001] = [TreeFacts.ax(1, pid: 4001)]
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(3, pid: 4002)]
        tracker.handle(.elementDestroyed, element: TreeFacts.element(2), pid: 0)
        XCTAssertEqual(Set(order), [1, 3])
    }

    func testAXNotifications_reachTrackerThroughObservers() throws {
        tracker.startTracking()
        facts.ax[4002] = []
        facts.cg = [TreeFacts.cg(1, pid: 4001), TreeFacts.cg(2, pid: 4001)]
        let context = try XCTUnwrap(registrar.lastContext)
        let observers = Unmanaged<AppObservers>.fromOpaque(context).takeUnretainedValue()
        observers.deliver(.elementDestroyed, element: TreeFacts.element(3), pid: 4002)
        XCTAssertFalse(order.contains(3))
    }

    // MARK: Liveness (switcher open)

    func testRefreshLiveness_dropsDeadWindows() {
        tracker.startTracking()
        facts.live = [1, 3]
        tracker.refreshLiveness()
        XCTAssertEqual(Set(order), [1, 3])
    }

    func testRefreshLiveness_failedCGCall_changesNothing() {
        tracker.startTracking()
        facts.live = nil
        tracker.refreshLiveness()
        facts.live = []
        tracker.refreshLiveness()
        XCTAssertEqual(Set(order), [1, 2, 3])
    }

    func testRefreshLiveness_beforeStart_doesNothing() {
        facts.live = [1]
        tracker.refreshLiveness()
        XCTAssertTrue(order.isEmpty)
    }

    // MARK: 08-09 a scan overtaken by a liveness pass (Codex review 3, M2 and M3)

    private let elsewhere = TreeFacts.cg(8, pid: 4001, onScreen: false, title: "on Space 2")

    /// The user opens the switcher while a scan waits on AX: the liveness lane answers first, with newer evidence.
    private func scanOvertaken(by liveness: @escaping () -> Void) {
        facts.duringSweep = { [unowned self] in
            liveness()
            self.tracker.refreshLiveness()
        }
        tracker.rescan(pid: 4001)
    }

    func testLateScan_doesNotBringBackACandidateLivenessRemoved() {
        facts.cg?.append(elsewhere)
        tracker.startTracking()
        XCTAssertTrue(order.contains(8), "a candidate: no AX element")
        scanOvertaken { [unowned self] in self.facts.live = [1, 2, 3] }
        XCTAssertEqual(Set(order), [1, 2, 3], "the scan's older CG row is not evidence that 8 still exists")
    }

    func testLateScan_doesNotAdmitAWindowThatClosedBeforeTheStoreKnewIt() {
        tracker.startTracking()
        facts.cg?.append(elsewhere)
        scanOvertaken { [unowned self] in self.facts.live = [1, 2, 3] }
        XCTAssertEqual(Set(order), [1, 2, 3])
    }

    func testNewerScan_admitsAWindowAnOlderLivenessPassDidNotSee() {
        tracker.startTracking()
        facts.live = [1, 2, 3]
        tracker.refreshLiveness()
        facts.cg?.append(elsewhere)
        tracker.rescan(pid: 4001)
        XCTAssertTrue(order.contains(8), "newer positive evidence wins")
    }

    func testLateScan_doesNotMovePlacementBackToTheSpaceJustLeft() {
        facts.cg?.append(elsewhere)
        facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 2: [1], 3: [1], 8: [2]])
        tracker.startTracking()
        XCTAssertEqual(store.snapshot.placement(of: 1), .onCurrentSpace)
        scanOvertaken { [unowned self] in
            self.facts.live = [1, 2, 3, 8]
            self.facts.spaces = SpaceSnapshot(visible: [2], membership: [1: [1], 2: [1], 3: [1], 8: [2]])
        }
        XCTAssertEqual(store.snapshot.placement(of: 1), .elsewhere)
        XCTAssertEqual(store.snapshot.placement(of: 8), .onCurrentSpace)
    }

    /// 08-12: the newer snapshot does not know window 2, so its last placement stays; the older scan's CG row must not
    /// replace it either.
    func testLateScan_doesNotPlaceAWindowTheNewerSnapshotDoesNotKnow() {
        facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 2: [1], 3: [1]])
        tracker.startTracking()
        XCTAssertEqual(store.snapshot.placement(of: 2), .onCurrentSpace)
        // The scan samples while the user is on Space 2; the user is back on Space 1 before it ends.
        facts.cg = [1, 2, 3].map { TreeFacts.cg($0, pid: $0 == 3 ? 4002 : 4001, onScreen: false) }
        facts.spaces = SpaceSnapshot(visible: [2], membership: [1: [1], 2: [1], 3: [1]])
        scanOvertaken { [unowned self] in
            self.facts.live = [1, 2, 3]
            self.facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 3: [1]])
        }
        XCTAssertEqual(store.snapshot.placement(of: 1), .onCurrentSpace)
        XCTAssertEqual(store.snapshot.placement(of: 2), .onCurrentSpace)
        // A scan newer than that snapshot may place it from CG again.
        facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 3: [1]])
        tracker.rescan(pid: 4001)
        XCTAssertEqual(store.snapshot.placement(of: 2), .elsewhere)
    }

    /// 08-13: a liveness pass lands between the two samples of one scan. The scan's own Space snapshot is newer, its CG
    /// rows are older; neither snapshot knows window 2.
    func testScanStraddledByLiveness_doesNotPlaceFromItsOlderCGRows() {
        facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 2: [1], 3: [1]])
        tracker.startTracking()
        facts.cg = [1, 2, 3].map { TreeFacts.cg($0, pid: $0 == 3 ? 4002 : 4001, onScreen: false) }
        facts.betweenSamples = { [unowned self] in
            self.facts.live = [1, 2, 3]
            self.facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 3: [1]])
            self.tracker.refreshLiveness()
            self.facts.spaces = SpaceSnapshot(visible: [1], membership: [1: [1], 3: [1]])
        }
        tracker.rescan(pid: 4001)
        XCTAssertEqual(store.snapshot.placement(of: 2), .onCurrentSpace)
    }

    func testFailedCGScan_neverWipesTheStore() {
        tracker.startTracking()
        facts.cg = nil
        post(NSWorkspace.activeSpaceDidChangeNotification, app: nil)
        XCTAssertEqual(Set(order), [1, 2, 3])
    }

    // MARK: I12 generation: stale worker results are dropped

    func testFocusResolvedAfterStop_isDropped() {
        let worker = ManualExecutor()
        tracker = make(worker: worker.executor)
        tracker.startTracking()
        worker.runAll()
        facts.focused[4002] = TreeFacts.ax(9, pid: 4002)
        tracker.appActivated(pid: 4002)
        XCTAssertNotEqual(order.first, 9, "the query runs on the worker, not inline")
        tracker.stopTracking()
        worker.runAll()
        XCTAssertFalse(order.contains(9))
    }

    func testScanFromOldGeneration_isDropped() {
        let worker = ManualExecutor()
        tracker = make(worker: worker.executor)
        tracker.startTracking()                      // generation 1 scan queued
        tracker.stopTracking()
        facts.ax[4001] = [TreeFacts.ax(1, pid: 4001)]
        worker.runAll()
        worker.runAll()
        XCTAssertTrue(order.isEmpty, "a scan from a stopped generation is not applied")
    }

    func testLivenessAfterRestart_isDropped() {
        let liveness = ManualExecutor()
        tracker = make(liveness: liveness.executor)
        tracker.startTracking()
        facts.live = [1]
        tracker.refreshLiveness()
        tracker.stopTracking()
        tracker.startTracking()
        liveness.runAll()
        XCTAssertEqual(Set(order), [1, 2, 3])
    }

    func testScan_runsOnRealWorker_offMain() {
        var onMain: [Bool] = []
        tracker = WindowTracker(accessibilityService: MockAccessibilityService(), store: store,
                                registrar: registrar, facts: RecordingFacts(base: facts) { onMain.append($0) },
                                runningAppPIDs: { [4001] }, notificationCenter: center, log: { _ in })
        tracker.startTracking()
        let deadline = Date().addingTimeInterval(2)
        while order.isEmpty && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertFalse(order.isEmpty)
        XCTAssertFalse(onMain.isEmpty)
        XCTAssertFalse(onMain.contains(true), "AX scans never run on main")
    }

    // MARK: Workspace tokens (Q5, F7)

    func testStopTracking_removesEveryWorkspaceToken() {
        let spy = SpyNotificationCenter()
        tracker = make(center: spy)
        tracker.startTracking()
        tracker.stopTracking()
        XCTAssertEqual(spy.added.count, 7, "activate, launch, terminate, hide, unhide, Space, wake")
        XCTAssertEqual(Set(spy.removed), Set(spy.added))
    }

    func testDeinit_releasesTrackerAndRemovesTokens() {
        let spy = SpyNotificationCenter()
        weak var weakTracker: WindowTracker?
        autoreleasepool {
            let local = make(center: spy)
            local.startTracking()
            weakTracker = local
        }
        XCTAssertNil(weakTracker, "no retain cycle")
        XCTAssertEqual(Set(spy.removed), Set(spy.added))
        XCTAssertEqual(Set(registrar.unregistered), [4001, 4002])
    }

    func testRegularAppPIDs_onlyReturnsRegularApps() {
        for pid in WindowTracker.regularAppPIDs() {
            XCTAssertEqual(NSRunningApplication(processIdentifier: pid)?.activationPolicy ?? .regular, .regular)
        }
    }
}

/// Wraps a facts provider and reports, per scan, whether it ran on the main thread.
private final class RecordingFacts: WindowFactsProviding {
    private let base: WindowFactsProviding
    private let record: (Bool) -> Void
    init(base: WindowFactsProviding, record: @escaping (Bool) -> Void) {
        self.base = base
        self.record = record
    }
    func runningApps() -> [AppFact] { record(Thread.isMainThread); return base.runningApps() }
    func app(pid: pid_t) -> AppFact? { base.app(pid: pid) }
    func cgSample() -> CGSample? { base.cgSample() }
    func liveWindowIDs() -> (ids: Set<CGWindowID>, stamp: UInt64)? { base.liveWindowIDs() }
    func spaceSnapshot() -> SpaceSnapshot? { base.spaceSnapshot() }
    func axWindows(of app: AppFact) -> [AXWindowFact]? { base.axWindows(of: app) }
    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? { base.fact(for: element, pid: pid) }
    func focusedWindow(of pid: pid_t) -> AXWindowFact? { base.focusedWindow(of: pid) }
    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact] {
        base.discoverWindows(of: app, excluding: excluding)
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
