import XCTest
import ApplicationServices
@testable import AltTab

/// The switch module (07-09, corrected per 07-CODEX-SWITCH-REVIEW and alt-tab-macos `Window.applyFocus`):
/// preflight, restore first, exact SkyLight focus + AXRaise, verified outcome. Asserted at the seam: recorded
/// writes in order, scripted observations, outcomes.
final class WindowSwitcherTests: XCTestCase {
    private var control: RecordingWindowControl!
    private var switcher: WindowSwitcher!
    private var logged: [String] = []
    private var fallbacks: [pid_t] = []
    private var clock = Date(timeIntervalSince1970: 1000)
    private var slept: [TimeInterval] = []
    private let element = TreeFacts.element(3)

    override func setUp() {
        super.setUp()
        control = RecordingWindowControl()
        control.tag(element, "W3", id: 3)
        logged = []
        fallbacks = []
        slept = []
        switcher = make()
    }

    private func make(queue: @escaping WorkExecutor = Executors.immediate,
                      main: @escaping WorkExecutor = Executors.immediate) -> WindowSwitcher {
        WindowSwitcher(control: control, log: { [unowned self] in self.logged.append($0) }, queue: queue, main: main,
                       sleep: { [unowned self] in self.clock.addTimeInterval($0); self.slept.append($0) },
                       now: { [unowned self] in self.clock },
                       onAppFallback: { [unowned self] in self.fallbacks.append($0) })
    }

    private func window(_ placement: Placement, element: AXUIElement? = nil, id: CGWindowID = 3) -> WindowInfo {
        var info = WindowInfoFactory.make(windowID: id, ownerPID: 10, placement: placement)
        info.axElement = element
        return info
    }

    private func observation(front: pid_t?, focused: CGWindowID?, onScreen: Bool, covered: Bool = false,
                             windowSpaces: [UInt64] = [], visible: [UInt64] = []) -> SwitchObservation {
        SwitchObservation(frontPID: front, focusedWindow: focused, mainWindow: nil, onScreen: onScreen,
                          covered: covered, visibleSpaces: visible, windowSpaces: windowSpaces)
    }

    private var writes: [String] { control.log }
    private var focusCount: Int { writes.filter { $0.hasPrefix("focus") }.count }

    // MARK: Placement paths and order (restore before SkyLight)

    func testCurrentSpace_exactFocusThenRaise_verified() {
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3"], "no kAXMain pre-write, no app activation")
    }

    func testOtherSpaceAndFullscreen_sameExactPath() {
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3"])
    }

    func testMinimized_restoredBeforeSkyLight_andAwaited() {
        control.minimizedElements = [element]
        XCTAssertEqual(switcher.switchNow(window(.minimized, element: element)), .switched)
        XCTAssertEqual(writes, ["unminimize W3", "focus 3", "raise W3"])
        XCTAssertTrue(logged[0].contains("unminimized=true"), logged[0])
    }

    func testMinimizedIsReadLive_evenWhenTheCachedPlacementSaysOtherwise() {
        // The Steam case: the store said "current Space"; the window was really minimized.
        control.minimizedElements = [element]
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(writes.first, "unminimize W3")
    }

    func testHiddenIsReadLive_andUnhiddenFirst() {
        control.hidden = true
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(writes, ["unhide 10", "focus 3", "raise W3"])
    }

    func testHiddenAndMinimized_unhideThenUnminimizeThenFocus() {
        control.hidden = true
        control.minimizedElements = [element]
        _ = switcher.switchNow(window(.appHidden, element: element))
        XCTAssertEqual(writes, ["unhide 10", "unminimize W3", "focus 3", "raise W3"])
    }

    func testRestoreNotObservedInTime_waitsBoundedThenContinues() {
        control.minimizedElements = [element]
        control.unminimizeTakesEffect = false
        _ = switcher.switchNow(window(.minimized, element: element))
        XCTAssertEqual(writes.prefix(2), ["unminimize W3", "focus 3"])
        XCTAssertTrue(logged[0].contains("unminimized=false"), logged[0])
        XCTAssertGreaterThanOrEqual(slept.reduce(0, +), 0.99, "waited the restore deadline")
    }

    func testUnminimizeRefused_fails() {
        control.minimizedElements = [element]
        control.refuseUnminimize = true
        XCTAssertEqual(switcher.switchNow(window(.minimized, element: element)), .failed(.unminimizeRefused))
        XCTAssertEqual(focusCount, 0)
    }

    func testAppGone_fails() {
        control.running = []
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .failed(.appGone))
        XCTAssertTrue(writes.isEmpty)
    }

    // MARK: Identity: stale element, re-created window

    func testStaleCachedElement_isReacquiredByID() {
        let stale = TreeFacts.element(40)                 // no current ID: stale
        control.tag(TreeFacts.element(41), "fresh", id: 3)
        control.lookup[3] = TreeFacts.element(41)
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: stale)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise fresh"])
        XCTAssertTrue(logged[0].contains("cached element stale") && logged[0].contains("acquire=true"), logged[0])
    }

    func testCandidate_elementAcquiredBeforeFocus() {
        control.lookup[3] = element
        XCTAssertEqual(switcher.switchNow(window(.elsewhere)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3"])
    }

    func testFullscreenRecreatedWindow_focusesTheElementsCurrentID() {
        control.currentIDs = [(element, 8518)]
        control.observation = { _, log, _, pid in
            SwitchObservation(frontPID: pid, focusedWindow: 8518, mainWindow: nil,
                              onScreen: log.contains("focus 8518"), covered: false)
        }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(writes.first, "focus 8518")
        XCTAssertTrue(logged[0].contains("id 3->8518"))
    }

    func testIDRefreshedAfterRestore() {
        control.minimizedElements = [element]
        control.idAfterUnminimize = 77
        control.observation = { _, log, wid, pid in
            SwitchObservation(frontPID: pid, focusedWindow: wid, mainWindow: nil, onScreen: log.contains("focus 77"),
                              covered: false)
        }
        XCTAssertEqual(switcher.switchNow(window(.minimized, element: element)), .switched)
        XCTAssertEqual(writes, ["unminimize W3", "focus 77", "raise W3"])
        XCTAssertTrue(logged[0].contains("id 3->77"), logged[0])
    }

    func testRaiseFails_reacquiresAndRaisesAgain() {
        control.refuseRaise = ["W3"]
        control.tag(TreeFacts.element(42), "fresh", id: 3)
        control.lookup[3] = TreeFacts.element(42)
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3", "raise fresh"])
    }

    // MARK: Verification and retries

    func testLandedAtOnce_noRetry() {
        _ = switcher.switchNow(window(.elsewhere, element: element))
        XCTAssertEqual(focusCount, 1)
        XCTAssertEqual(control.samples, 2, "one sample before, one after")
    }

    func testFocusedButSpaceNeverShown_oneMoreSkyLightRound() {
        // The founder's VS Code case: focus moved, the display did not.
        control.observation = { [unowned self] _, log, wid, pid in
            let second = log.filter { $0.hasPrefix("focus") }.count >= 2
            return self.observation(front: pid, focused: wid, onScreen: second)
        }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(focusCount, 2)
        XCTAssertFalse(writes.contains("activate 10"), "never the app's default window")
        XCTAssertTrue(logged[0].contains("missed after 1500ms") && logged[0].contains("round 2"), logged[0])
    }

    func testNeverShown_afterTwoRounds_unverifiedOrAppOnly_neverSwitched() {
        control.observation = { [unowned self] _, _, _, pid in self.observation(front: pid, focused: nil, onScreen: false) }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .appOnly)
        control.observation = { [unowned self] _, _, _, _ in self.observation(front: 99, focused: nil, onScreen: false) }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .unverified)
    }

    func testOnScreenButNotFocused_noSecondSyntheticClick() {
        control.observation = { [unowned self] _, _, _, pid in self.observation(front: pid, focused: 1, onScreen: true) }
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .appOnly)
        XCTAssertEqual(focusCount, 1)
    }

    func testCovered_reRaisedOnce() {
        control.observation = { [unowned self] _, log, wid, pid in
            let raises = log.filter { $0.hasPrefix("raise") }.count
            return self.observation(front: pid, focused: wid, onScreen: true, covered: raises < 2)
        }
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3", "raise W3"])
        XCTAssertTrue(logged[0].contains("covered: re-raise=true"))
    }

    func testSpaceKnownNotVisible_isNotLanded() {
        let obs = observation(front: 10, focused: 3, onScreen: true, windowSpaces: [5], visible: [1])
        XCTAssertFalse(obs.landed(3, pid: 10))
        XCTAssertTrue(observation(front: 10, focused: 3, onScreen: true, windowSpaces: [5], visible: [5]).landed(3, pid: 10))
        XCTAssertTrue(observation(front: 10, focused: 3, onScreen: true).landed(3, pid: 10), "unknown Space: CG decides")
        XCTAssertFalse(observation(front: 11, focused: 3, onScreen: true).landed(3, pid: 10), "helper process in front")
    }

    func testVerify_pollsUntilTheDeadline() {
        control.observation = { [unowned self] _, _, _, _ in self.observation(front: 99, focused: nil, onScreen: false) }
        _ = switcher.switchNow(window(.elsewhere, element: element))
        XCTAssertEqual(slept.reduce(0, +), 3.0, accuracy: 0.11, "two rounds of 1.5 s at 100 ms samples")
    }

    // MARK: AX-less windows (Steam/CEF): app-level fallback

    func testElementless_skyLightMisses_reopensApp_appOnly_rescans() {
        control.observation = { [unowned self] _, log, _, pid in
            self.observation(front: log.contains("reopen 10") ? pid : 12_092, focused: nil, onScreen: false)
        }
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace)), .appOnly)
        XCTAssertEqual(writes, ["focus 3", "reopen 10"])
        XCTAssertEqual(fallbacks, [10], "the tracker rescans the app")
    }

    func testElementless_skyLightLands_noReopen() {
        XCTAssertEqual(switcher.switchNow(window(.elsewhere)), .switched)
        XCTAssertEqual(writes, ["focus 3"])
        XCTAssertTrue(fallbacks.isEmpty)
    }

    func testElementless_reopenRefused_fails() {
        control.skyLightFocuses = false
        control.reopenWorks = false
        XCTAssertEqual(switcher.switchNow(window(.elsewhere)), .failed(.activationRefused))
    }

    // MARK: Without SkyLight

    func testSkyLightUnavailable_publicPath() {
        control.skyLightFocuses = false
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3", "activate 10", "raise W3"])
    }

    func testSkyLightUnavailable_activationRefused_fails() {
        control.skyLightFocuses = false
        control.refuseActivation = true
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .failed(.activationRefused))
    }

    // MARK: Async, superseding, log

    func testSwitchTo_runsOnQueue_deliversOnMain() {
        let queue = ManualExecutor(), main = ManualExecutor()
        let async = make(queue: queue.executor, main: main.executor)
        var outcomes: [SwitchOutcome] = []
        async.switchTo(window(.onCurrentSpace, element: element)) { outcomes.append($0) }
        XCTAssertTrue(writes.isEmpty, "nothing on the caller's thread")
        queue.runAll()
        XCTAssertTrue(outcomes.isEmpty)
        main.runAll()
        XCTAssertEqual(outcomes, [.switched])
    }

    func testNewerSwitch_supersedesAPendingOne() {
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        var outcomes: [SwitchOutcome] = []
        async.switchTo(window(.onCurrentSpace, element: element)) { outcomes.append($0) }
        async.switchTo(window(.onCurrentSpace, element: element)) { outcomes.append($0) }
        queue.runAll()
        XCTAssertEqual(outcomes, [.superseded, .switched], "the older request stops before touching anything")
        XCTAssertEqual(focusCount, 1)
    }

    func testLog_hasTimestampsLiveStateObservationsAndOutcome() {
        _ = switcher.switchNow(window(.elsewhere, element: element))
        let line = logged[0]
        XCTAssertTrue(line.hasPrefix("switch 3 TestApp pid 10 placement=elsewhere confirmed: +0ms axPid=10 hidden=false "
                                     + "minimized=false; +0ms before: front=99"), line)
        XCTAssertTrue(line.contains("round 1 skylight setFront=0 makeKey=[0, 0]; +0ms raise=true; +0ms landed: front=10 "
                                    + "focused=3"), line)
        XCTAssertTrue(line.hasSuffix("-> switched"), line)
    }

    // MARK: System adapter (pure parts, smoke)

    func testIsCovered_byAnotherAppsWindowAbove() {
        let target = TreeFacts.cg(3, pid: 10, size: 400)
        let above = TreeFacts.cg(4, pid: 20, size: 400)
        let small = CGWindowFact(id: 5, pid: 20, layer: 0, bounds: CGRect(x: 10, y: 20, width: 50, height: 50),
                                 isOnScreen: true, alpha: 1, title: "")
        XCTAssertTrue(SystemWindowControl.isCovered(3, frontToBack: [above, target]))
        XCTAssertFalse(SystemWindowControl.isCovered(3, frontToBack: [target, above]), "below does not cover")
        XCTAssertFalse(SystemWindowControl.isCovered(3, frontToBack: [small, target]), "less than half")
        XCTAssertFalse(SystemWindowControl.isCovered(3, frontToBack: [TreeFacts.cg(6, pid: 10), target]),
                       "own app's window is the app's business")
        XCTAssertFalse(SystemWindowControl.isCovered(3, frontToBack: [above]), "not on screen")
    }

    func testVisibleSpaces_parse() {
        let displays: [NSDictionary] = [["Current Space": ["id64": UInt64(5)]], ["Current Space": ["id64": UInt64(9)]],
                                        ["Spaces": []]]
        XCTAssertEqual(SpacesProbe.visibleSpaces(in: displays), [5, 9])
    }

    func testSystemControl_smoke() {
        let system = SystemWindowControl(accessibilityService: MockAccessibilityService(), skyLight: nil,
                                         discovery: nil, spaces: SpacesProbe.makeIfAvailable())
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertTrue(system.isRunning(own))
        XCTAssertFalse(system.isRunning(-1))
        XCTAssertFalse(system.isAppHidden(-1))
        XCTAssertFalse(system.unhide(-1))
        XCTAssertFalse(system.activate(-1))
        XCTAssertFalse(system.reopen(-1))
        XCTAssertNil(system.acquireElement(for: 1, pid: own))
        XCTAssertNil(system.windowID(of: TreeFacts.element(1)))
        XCTAssertEqual(system.elementPID(TreeFacts.element(1)), 900_001)
        XCTAssertFalse(system.isMinimized(TreeFacts.element(1)))
        XCTAssertFalse(system.unminimize(TreeFacts.element(1)))
        XCTAssertFalse(system.raise(TreeFacts.element(1)))
        XCTAssertEqual(system.focusWindow(1, pid: own), .unavailable)
        XCTAssertFalse(system.observe(0, pid: own).onScreen)
        XCTAssertEqual(SystemWindowControl(accessibilityService: MockAccessibilityService())
            .focusWindow(1, pid: -1), .unavailable, "no process, no PSN")
    }

    func testMakeKeyWindowRecords_layout() {
        let records = SkyLightWindowFocus.makeKeyWindowRecords(windowID: 0x0102_0304)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.map { $0.count }, [0xF8, 0xF8])
        XCTAssertEqual(records.map { $0[0x08] }, [0x01, 0x02])
        XCTAssertEqual(Array(records[0][0x3C..<0x40]), [0x04, 0x03, 0x02, 0x01], "window ID little-endian")
        XCTAssertEqual(Array(records[1][0x20..<0x30]), [UInt8](repeating: 0xFF, count: 0x10))
        XCTAssertEqual(records[0][0x04], 0xF8)
        XCTAssertEqual(records[0][0x3A], 0x10)
    }

    func testRemoteToken_layout() {
        let token = RemoteTokenWindowDiscovery.token(pid: 0x0A0B, elementID: 7)
        XCTAssertEqual(token.count, 20)
        XCTAssertEqual(Array(token[0..<4]), [0x0B, 0x0A, 0, 0])
        XCTAssertEqual(Array(token[4..<8]), [0, 0, 0, 0])
        XCTAssertEqual(Array(token[8..<12]), [0x6F, 0x63, 0x6F, 0x63], "the 'coco' marker")
        XCTAssertEqual(Array(token[12..<20]), [7, 0, 0, 0, 0, 0, 0, 0])
    }

    func testRemoteTokenDiscovery_realSPI_smoke() {
        // Against the test host itself (no windows in a test host): must not crash, finds nothing or windows only.
        guard let discovery = RemoteTokenWindowDiscovery.makeIfAvailable(maxElementID: 50, budget: 0.05) else {
            return   // SPI missing on this macOS: the public behaviour applies
        }
        _ = discovery.windowElements(pid: ProcessInfo.processInfo.processIdentifier)
    }
}
