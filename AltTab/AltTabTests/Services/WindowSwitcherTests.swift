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
        XCTAssertTrue(logged[0].contains("no Space move by 300ms") && logged[0].contains("round 2"), logged[0])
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
        XCTAssertEqual(slept.reduce(0, +), 1.8, accuracy: 0.11, "round 1 gives up at 300 ms, round 2 waits 1.5 s")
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

    // MARK: 08-08 SkyLight focuses an element-less window, its Space does not move

    /// Focused at once, on screen only after a raise. The element becomes acquirable with the focus.
    private func scriptElementAppearsWithFocus(landsAfterRaise: Bool = true) {
        control.observation = { [unowned self] _, log, wid, pid in
            let focused = log.contains("focus 3")
            if focused { self.control.lookup[3] = self.element }
            let raised = landsAfterRaise && log.contains("raise W3")
            return self.observation(front: focused ? pid : 99, focused: focused ? wid : 7, onScreen: raised,
                                    windowSpaces: [6], visible: [raised ? 6 : 1])
        }
    }

    func testElementless_focusedOffScreen_acquiredAndRaised_noSecondClick_noReopen() {
        scriptElementAppearsWithFocus()
        let report = switcher.switchReport(window(.elsewhere))
        XCTAssertEqual(report.outcome, .switched)
        XCTAssertEqual(writes, ["focus 3", "raise W3"])
        XCTAssertEqual(control.sequence, ["front 3", "key 3", "raise W3"], "one synthetic click")
        XCTAssertTrue(report.element.map { CFEqual($0, element) } ?? false, "the store learns the element")
        XCTAssertTrue(slept.isEmpty, "raised on the first focused sample, not after the 600 ms deadline")
    }

    func testElementless_raisedButNeverShown_stillFallsBackToReopen() {
        scriptElementAppearsWithFocus(landsAfterRaise: false)
        XCTAssertEqual(switcher.switchNow(window(.elsewhere)), .appOnly)
        XCTAssertEqual(writes, ["focus 3", "raise W3", "reopen 10"])
        XCTAssertEqual(control.sequence.filter { $0 == "key 3" }.count, 1, "never a second synthetic click")
    }

    func testElementless_focusedButStillNoElement_keepsWaitingForTheSpace() {
        control.observation = { [unowned self] sample, _, wid, pid in
            self.observation(front: pid, focused: wid, onScreen: sample > 4)
        }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere)), .switched)
        XCTAssertEqual(writes, ["focus 3"], "a slow Space move still lands without the fallback")
    }

    func testElementless_supersededBeforeTheRaise_doesNotRaise() {
        control.tag(TreeFacts.element(4), "W4", id: 4)
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        scriptElementAppearsWithFocus()
        let scripted = control.observation
        control.observation = { [unowned self] sample, log, wid, pid in
            if wid == 3, log.contains("focus 3") {
                async.switchTo(self.window(.onCurrentSpace, element: TreeFacts.element(4), id: 4), onFronted: {}) { _ in }
            }
            return scripted(sample, log, wid, pid)
        }
        XCTAssertEqual(async.switchNow(window(.elsewhere)), .superseded)
        XCTAssertEqual(writes, ["focus 3"])
    }

    // MARK: 08-12 (Codex re-review): the corrective raise needs the target in the front app; the store learns the element

    func testElementless_focusedInABackgroundApp_isNotRaised() {
        control.lookup[3] = nil
        control.observation = { [unowned self] _, log, wid, _ in
            // SkyLight did not front the app: 3 is only the window it last had focused.
            if log.contains("focus 3") { self.control.lookup[3] = self.element }
            return self.observation(front: 99, focused: wid, onScreen: false, windowSpaces: [6], visible: [1])
        }
        XCTAssertNotEqual(switcher.switchNow(window(.elsewhere)), .switched)
        XCTAssertEqual(writes, ["focus 3", "reopen 10"], "no raise from the background")
    }

    func testElementless_userLeavesDuringAcquisition_isNotRaised() {
        scriptElementAppearsWithFocus()
        let scripted = control.observation
        var left = false
        control.onAcquire = { [unowned self] in left = self.control.log.contains("focus 3") }
        control.observation = { sample, log, wid, pid in
            var seen = scripted(sample, log, wid, pid)
            if left { seen.frontPID = 99 }
            return seen
        }
        XCTAssertNotEqual(switcher.switchNow(window(.elsewhere)), .switched)
        XCTAssertFalse(writes.contains("raise W3"), "another app is in front by the time the element is there")
    }

    func testElementlessLanding_confirmsTheCandidateInTheStore() throws {
        let store = WindowStore(excludedPID: 1)
        store.send(.scanned(TreeFacts.scan([AppScan(app: TreeFacts.app(10), axWindows: [])],
                                           cg: [TreeFacts.cg(3, pid: 10, onScreen: false, title: "T")])))
        let candidate = try XCTUnwrap(store.orderedWindows().first)
        XCTAssertNil(candidate.axElement)
        scriptElementAppearsWithFocus()
        switcher.switchTo(candidate, onFronted: {}) { store.recordSwitch($0, for: candidate) }
        let held = store.orderedWindows().first?.axElement
        XCTAssertTrue(held.map { CFEqual($0, element) } ?? false, "the next switch uses the normal path")
        XCTAssertEqual(store.orderedWindows().map { $0.windowID }, [3])
    }

    /// 08-13: a focus event gives the store a newer element while the switch, which began with the old one, is still
    /// verifying. The late report must not bring the old one back.
    func testLanding_doesNotReplaceAnElementTheTrackerLearnedMeanwhile() {
        let store = WindowStore(excludedPID: 1)
        store.send(.appLaunched(TreeFacts.app(10)))
        store.send(.windowCreated(TreeFacts.ax(3, pid: 10, element: element)))
        let main = ManualExecutor(), newer = TreeFacts.element(33)
        let requested = store.orderedWindows()[0]
        make(main: main.executor).switchTo(requested, onFronted: {}) { store.recordSwitch($0, for: requested) }
        store.send(.focused(TreeFacts.ax(3, pid: 10, element: newer)))
        main.runAll()
        XCTAssertTrue(store.orderedWindows()[0].axElement.map { CFEqual($0, newer) } ?? false)
    }

    /// The element the switch started from had gone stale and was reacquired: that one is news.
    func testLanding_replacesTheStaleElementItStartedFrom() {
        let store = WindowStore(excludedPID: 1), stale = TreeFacts.element(34)
        store.send(.appLaunched(TreeFacts.app(10)))
        store.send(.windowCreated(TreeFacts.ax(3, pid: 10, element: stale)))
        control.lookup[3] = element
        let requested = store.orderedWindows()[0]
        switcher.switchTo(requested, onFronted: {}) { store.recordSwitch($0, for: requested) }
        XCTAssertTrue(store.orderedWindows()[0].axElement.map { CFEqual($0, element) } ?? false)
    }

    /// 08-13: the user goes to another app while `observe` waits on AX and the window server.
    func testObserve_readsTheFrontAppLast() {
        var front: pid_t = 10
        let system = SystemWindowControl(accessibilityService: MockAccessibilityService(), skyLight: nil, discovery: nil,
                                         spaces: nil, frontmostPID: { front },
                                         onScreenRows: { front = 99; return [] })
        XCTAssertEqual(system.observe(3, pid: 999_999).frontPID, 99, "never older than the rest of the sample")
    }

    func testElementless_reopenRefused_fails() {
        control.skyLightFocuses = false
        control.reopenWorks = false
        XCTAssertEqual(switcher.switchNow(window(.elsewhere)), .failed(.activationRefused))
    }

    // MARK: 08-10 (Codex review 3, m1): without a log the switch does the same and reads nothing extra

    /// Every step that writes, on every path. A write inside a log message would vanish in Release.
    func testWithoutALog_sameWritesAndOutcomes_noDiagnosticReads() {
        typealias Setup = (RecordingWindowControl) -> Void
        let hidden: Setup = { [element] in $0.hidden = true; $0.minimizedElements = [element] }
        let staleRaise: Setup = { [element] in $0.refuseRaise = ["W3"]; $0.lookup[3] = element }
        let covered: Setup = { control in
            control.observation = { _, log, wid, pid in
                let raises = log.filter { $0.hasPrefix("raise") }.count
                return SwitchObservation(frontPID: log.isEmpty ? 99 : pid, focusedWindow: wid, mainWindow: nil,
                                         onScreen: true, covered: raises < 2)
            }
        }
        let neverShown: Setup = { control in
            control.observation = { _, log, wid, pid in
                SwitchObservation(frontPID: log.isEmpty ? 99 : pid, focusedWindow: wid, mainWindow: nil,
                                  onScreen: false, covered: false, visibleSpaces: [1], windowSpaces: [6])
            }
        }
        let focusedNoElement: Setup = { [element] control in
            neverShown(control)
            let base = control.observation
            control.observation = { sample, log, wid, pid in
                if log.contains("focus 3") { control.lookup[3] = element }
                return base(sample, log, wid, pid)
            }
        }
        let crossSpace: Setup = { neverShown($0); $0.active = 12 }
        let cases: [(String, AXUIElement?, Setup)] = [
            ("plain", element, { _ in }), ("hidden and minimized", element, hidden), ("stale raise", element, staleRaise),
            ("covered", element, covered), ("cross-Space, never shown", element, crossSpace),
            ("no element", nil, neverShown), ("no element, focused", nil, focusedNoElement),
            ("no SkyLight", element, { $0.skyLightFocuses = false })
        ]
        for (name, element, setup) in cases {
            func run(log: ((String) -> Void)?) -> (RecordingWindowControl, SwitchOutcome) {
                let control = RecordingWindowControl()
                control.tag(self.element, "W3", id: 3)
                setup(control)
                var clock = Date(timeIntervalSince1970: 0)
                let switcher = WindowSwitcher(control: control, log: log, queue: Executors.immediate,
                                              main: Executors.immediate, sleep: { clock.addTimeInterval($0) },
                                              now: { clock })
                return (control, switcher.switchNow(window(.elsewhere, element: element)))
            }
            let (logged, loggedOutcome) = run(log: { _ in }), (silent, silentOutcome) = run(log: nil)
            XCTAssertEqual(silent.log, logged.log, name)
            XCTAssertEqual(silent.sequence, logged.sequence, name)
            XCTAssertEqual(silentOutcome, loggedOutcome, name)
            XCTAssertEqual(silent.diagnosticReads, 0, name)
        }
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
        async.switchTo(window(.onCurrentSpace, element: element), onFronted: {}) { outcomes.append($0.outcome) }
        XCTAssertTrue(writes.isEmpty, "nothing on the caller's thread")
        queue.runAll()
        XCTAssertTrue(outcomes.isEmpty)
        main.runAll()
        XCTAssertEqual(outcomes, [.switched])
    }

    func testNewerSwitchToAnotherWindow_supersedesAPendingOne() {
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        control.tag(TreeFacts.element(4), "W4", id: 4)
        var outcomes: [SwitchOutcome] = []
        async.switchTo(window(.onCurrentSpace, element: element), onFronted: {}) { outcomes.append($0.outcome) }
        async.switchTo(window(.onCurrentSpace, element: TreeFacts.element(4), id: 4), onFronted: {}) {
            outcomes.append($0.outcome)
        }
        queue.runAll()
        XCTAssertEqual(outcomes, [.superseded, .switched], "the older request stops before touching anything")
        XCTAssertEqual(writes, ["focus 4", "raise W4"])
    }

    // MARK: 07-11 cross-Space same-app (Chrome 6476 on Space 6, visible [7, 572])

    /// The logged failure: after round 1 Chrome is front with 6476 focused, but Space 6 never shows.
    private func scriptSpaceMovesOnlyAfter(focuses needed: Int) {
        control.observation = { [unowned self] _, log, wid, pid in
            let focuses = log.filter { $0.hasPrefix("focus") }.count
            if focuses >= needed {
                return self.observation(front: pid, focused: wid, onScreen: true, windowSpaces: [6], visible: [6, 572])
            }
            return self.observation(front: focuses > 0 ? pid : 20, focused: focuses > 0 ? wid : 12_261,
                                    onScreen: false, windowSpaces: [6], visible: [7, 572])
        }
    }

    func testCrossSpace_noSpaceMoveStarted_secondRoundGoesEarly() {
        scriptSpaceMovesOnlyAfter(focuses: 2)
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(focusCount, 2)
        let waitedBeforeRound2 = slept.reduce(0, +)
        XCTAssertLessThan(waitedBeforeRound2, 0.5, "round 2 at ~300 ms, not after 1.5 s (waited \(waitedBeforeRound2))")
        XCTAssertTrue(logged[0].contains("no Space move by 300ms"), logged[0])
    }

    func testCrossSpace_spaceMoveStarted_noSecondRound() {
        // A normal cross-Space switch: the visible Spaces change at once, the window shows ~500 ms later.
        control.observation = { [unowned self] sample, log, wid, pid in
            guard log.contains("focus 3") else {
                return self.observation(front: 20, focused: nil, onScreen: false, windowSpaces: [6], visible: [7, 572])
            }
            return self.observation(front: pid, focused: wid, onScreen: sample >= 6, windowSpaces: [6],
                                    visible: [6, 572])
        }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(focusCount, 1, "an animation in progress is waited for, not interrupted")
    }

    func testCrossSpace_neverMoves_givesUpAfterTwoRounds() {
        scriptSpaceMovesOnlyAfter(focuses: 99)
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .appOnly)
        XCTAssertEqual(focusCount, 2)
    }

    func testRePressOfTheSameWindow_joinsAsAnExtraRound_bothCompletionsGetTheOutcome() {
        // The founder's "two shortcuts < 1.5 s apart to the same app".
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        scriptSpaceMovesOnlyAfter(focuses: 3)
        var outcomes: [SwitchOutcome] = []
        var fronted = 0
        async.switchTo(window(.elsewhere, element: element), onFronted: { fronted += 1 }) { outcomes.append($0.outcome) }
        async.switchTo(window(.elsewhere, element: element), onFronted: { fronted += 1 }) { outcomes.append($0.outcome) }
        XCTAssertEqual(queue.pending.count, 1, "joined, not queued as a new switch")
        queue.runAll()
        XCTAssertEqual(outcomes, [.switched, .switched], "no silent loss of the committed switch")
        XCTAssertEqual(focusCount, 3, "the re-press bought one extra round")
        XCTAssertEqual(fronted, 2, "each press dismisses its panel")
        XCTAssertTrue(logged.contains { $0.contains("joins request") })
    }

    func testOriginSpaceRepair_onlyForKnownCrossSpaceWithAnotherFrontApp() {
        control.active = 7
        control.observation = { [unowned self] _, log, wid, pid in
            log.contains("focus 3") ? self.observation(front: pid, focused: wid, onScreen: true, windowSpaces: [6],
                                                       visible: [6])
                : self.observation(front: 20, focused: nil, onScreen: false, windowSpaces: [6], visible: [7])
        }
        _ = switcher.switchNow(window(.elsewhere, element: element))
        XCTAssertEqual(writes, ["focus 3", "raise W3", "restoreFront 20 space 7"])

        control = RecordingWindowControl()
        control.tag(element, "W3", id: 3)
        control.active = 7
        control.observation = { [unowned self] _, _, wid, pid in
            self.observation(front: pid, focused: wid, onScreen: true, windowSpaces: [6], visible: [6])
        }
        switcher = make()
        _ = switcher.switchNow(window(.elsewhere, element: element))
        XCTAssertFalse(writes.contains { $0.hasPrefix("restoreFront") }, "same app in front: nothing to repair")
    }

    func testOriginSpaceRepair_skippedWhenTheTargetSpaceIsUnknown() {
        control.active = 7
        control.observation = { [unowned self] _, log, wid, pid in
            self.observation(front: log.isEmpty ? 20 : pid, focused: wid, onScreen: true)
        }
        _ = switcher.switchNow(window(.elsewhere, element: element))
        XCTAssertFalse(writes.contains { $0.hasPrefix("restoreFront") }, "unknown Space must not touch the current one")
    }

    func testOnFronted_runsOnceAfterTheFrontRequest_orAtTheEnd() {
        var calls: [String] = []
        _ = switcher.switchNow(window(.elsewhere, element: element)) { calls.append("fronted after \(self.writes)") }
        XCTAssertEqual(calls, ["fronted after [\"focus 3\"]"])
        control.running = []
        var late = 0
        _ = switcher.switchNow(window(.elsewhere, element: element)) { late += 1 }
        XCTAssertEqual(late, 1, "a switch that fails before fronting still dismisses the panel")
    }

    func testDescribeInput_perDisplaySpacesAndTargetDisplay() {
        let displays = [SpacesProbe.DisplaySpaces(display: "A", current: 7, spaces: [6, 7]),
                        SpacesProbe.DisplaySpaces(display: "B", current: 572, spaces: [572])]
        let line = SystemWindowControl.describeInput(idle: 0.25, mouse: CGPoint(x: 100, y: 200), active: 572,
                                                     displays: displays, targetSpaces: [6])
        XCTAssertEqual(line, "idle=0.250s mouse=(100,200) active=572 display0 current=7 of [6, 7] "
                       + "display1 current=572 of [572] target spaces=[6] on display0")
    }

    func testDisplays_parse() {
        let raw: [NSDictionary] = [["Display Identifier": "A", "Current Space": ["id64": UInt64(7)],
                                    "Spaces": [["id64": UInt64(6)], ["id64": UInt64(7)]]],
                                   ["Display Identifier": "B"]]
        XCTAssertEqual(SpacesProbe.displays(in: raw), [SpacesProbe.DisplaySpaces(display: "A", current: 7, spaces: [6, 7])])
    }

    func testLog_hasTimestampsLiveStateObservationsAndOutcome() {
        _ = switcher.switchNow(window(.elsewhere, element: element))
        let line = logged[0]
        XCTAssertTrue(line.hasPrefix("switch 3 TestApp pid 10 placement=elsewhere confirmed: +0ms axPid=10 hidden=false "
                                     + "minimized=false; +0ms before: front=99"), line)
        XCTAssertTrue(line.contains("round 1 skylight setFront=0 makeKey=[0, 0]; raise=true; input: ctx; "
                                    + "+0ms landed: front=10 focused=3"), line)
        XCTAssertTrue(line.hasSuffix("-> switched"), line)
    }

    // MARK: 07-12 Codex 2: upstream first-attempt order, no diagnostics inside, fresh origin on retry

    func testRound_frontThenPanelThenKeyThenRaise_noDiagnosticsBetween() {
        var order: [String] = []
        _ = switcher.switchNow(window(.elsewhere, element: element)) { order = self.control.sequence + ["fronted"] }
        XCTAssertEqual(order, ["front 3", "fronted"], "the panel is dismissed right after the front call")
        XCTAssertEqual(control.sequence, ["front 3", "key 3", "raise W3"])
    }

    func testRetry_capturesAFreshOrigin_doesNotReplayTheOldRepair() {
        // Herdr (20) was front on Space 11; after round 1 the target's app (10) is front: round 2 must not restore 20.
        control.active = 11
        control.observation = { [unowned self] _, log, wid, pid in
            let fronts = log.filter { $0.hasPrefix("focus") }.count
            if fronts >= 2 { return self.observation(front: pid, focused: wid, onScreen: true, windowSpaces: [1459],
                                                     visible: [1459, 6]) }
            return self.observation(front: fronts == 0 ? 20 : pid, focused: fronts == 0 ? nil : wid, onScreen: false,
                                    windowSpaces: [1459], visible: [11, 6])
        }
        XCTAssertEqual(switcher.switchNow(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(writes.filter { $0.hasPrefix("restoreFront") }, ["restoreFront 20 space 11"],
                       "repaired once, by round 1; round 2's fresh origin has the target's app in front")
        XCTAssertTrue(logged[0].contains("round 2 re-observed: front=10"), logged[0])
    }

    // MARK: 07-12 Codex 4: superseded work never writes or publishes success

    func testSupersededBeforeStart_writesNothing() {
        control.hidden = true
        control.minimizedElements = [element]
        XCTAssertEqual(switcher.switchNow(window(.minimized, element: element), generation: 999), .superseded)
        XCTAssertTrue(writes.isEmpty, "no unhide, unminimize or front for an obsolete request")
    }

    func testSupersededDuringObserve_doesNotReturnSwitched() {
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        control.tag(TreeFacts.element(4), "W4", id: 4)
        var newer = false
        control.observation = { [unowned self] _, log, wid, pid in
            if log.contains("focus 3"), !newer {
                newer = true   // a newer request arrives while the landed sample is being read
                async.switchTo(self.window(.onCurrentSpace, element: TreeFacts.element(4), id: 4), onFronted: {}) { _ in }
            }
            return self.observation(front: pid, focused: wid, onScreen: log.contains("focus \(wid)"))
        }
        var first: SwitchReport?
        async.switchTo(window(.elsewhere, element: element), onFronted: {}) { first = $0 }
        queue.runAll()
        XCTAssertEqual(first?.outcome, .superseded, "the landed sample belongs to an obsolete request")
    }

    func testElementless_supersededBeforeReopen_noReopen_andDeferredActivationGated() {
        control.observation = { [unowned self] _, _, _, _ in self.observation(front: 99, focused: nil, onScreen: false) }
        control.skyLightFocuses = false
        _ = switcher.switchNow(window(.elsewhere))
        let gate = try? XCTUnwrap(control.reopenStillWanted)
        XCTAssertEqual(gate?(), true, "current request: the deferred activation may run")
        switcher.switchTo(window(.onCurrentSpace, element: element, id: 3), onFronted: {}) { _ in }
        XCTAssertEqual(gate?(), false, "after a newer request the deferred activation must not run")
    }

    func testPublicPath_superseded_noActivation() {
        control.skyLightFocuses = false
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element), generation: 999), .superseded)
        XCTAssertFalse(writes.contains("activate 10"))
    }

    // MARK: 07-12 Codex 5: re-presses only where a round can follow; atomic terminal decision

    func testRePressAtTheRoundCap_doesNotCutVerificationShort() {
        let queue = ManualExecutor()
        let capped = WindowSwitcher.Timing(poll: 0.1, verifyDeadline: 1.5, restoreDeadline: 1.0,
                                           elementlessDeadline: 0.6, earlyRetry: 0.3, maxRounds: 1)
        let single = WindowSwitcher(control: control, log: { [unowned self] in self.logged.append($0) },
                                    queue: queue.executor, main: Executors.immediate, timing: capped,
                                    sleep: { [unowned self] in self.clock.addTimeInterval($0) },
                                    now: { [unowned self] in self.clock })
        control.observation = { [unowned self] sample, _, wid, pid in
            self.observation(front: pid, focused: wid, onScreen: sample >= 5)   // lands at the 5th sample
        }
        var outcomes: [SwitchOutcome] = []
        single.switchTo(window(.elsewhere, element: element), onFronted: {}) { outcomes.append($0.outcome) }
        single.switchTo(window(.elsewhere, element: element), onFronted: {}) { outcomes.append($0.outcome) }
        queue.runAll()
        XCTAssertEqual(outcomes, [.switched, .switched], "no round left: the re-press waits for the same verification")
        XCTAssertEqual(focusCount, 1)
    }

    func testRePressDuringPublicPath_doesNotEndItAsUnverified() {
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        control.skyLightFocuses = false
        control.observation = { [unowned self] sample, _, wid, pid in
            self.observation(front: pid, focused: wid, onScreen: sample >= 4)
        }
        var outcomes: [SwitchOutcome] = []
        async.switchTo(window(.onCurrentSpace, element: element), onFronted: {}) { outcomes.append($0.outcome) }
        async.switchTo(window(.onCurrentSpace, element: element), onFronted: {}) { outcomes.append($0.outcome) }
        queue.runAll()
        XCTAssertEqual(outcomes, [.switched, .switched])
    }

    func testRePressAtTheTerminalDecision_buysOneMoreRound() {
        // The re-press is pending when the last allowed round misses: it is consumed atomically, one more round runs.
        let queue = ManualExecutor()
        let async = make(queue: queue.executor)
        var pressed = false
        control.observation = { [unowned self] _, log, wid, pid in
            let fronts = log.filter { $0.hasPrefix("focus") }.count
            if fronts == 2, !pressed {   // during round 2 (the last allowed), the user presses again
                pressed = true
                async.switchTo(self.window(.elsewhere, element: self.element), onFronted: {}) { _ in }
            }
            return self.observation(front: pid, focused: wid, onScreen: fronts >= 3, windowSpaces: [6],
                                    visible: fronts >= 3 ? [6] : [7])
        }
        var outcome: SwitchOutcome?
        async.switchTo(window(.elsewhere, element: element), onFronted: {}) { outcome = $0.outcome }
        queue.runAll()
        XCTAssertEqual(outcome, .switched)
        XCTAssertEqual(focusCount, 3)
    }

    // MARK: 07-12 Codex 7: a cover that persists is not a switch

    func testCoverPersistsAfterRefusedReRaise_notSwitched() {
        control.refuseRaise = ["W3"]
        control.observation = { [unowned self] _, _, wid, pid in
            self.observation(front: pid, focused: wid, onScreen: true, covered: true)
        }
        XCTAssertEqual(switcher.switchNow(window(.onCurrentSpace, element: element)), .appOnly)
        XCTAssertTrue(logged[0].contains("covered: re-raise=false"), logged[0])
    }

    // MARK: 07-12 item 9: the report carries the landed window in store terms

    func testReport_landedIDAndElement_afterRecreation() {
        control.currentIDs = [(element, 8518)]
        control.observation = { [unowned self] _, log, _, pid in
            self.observation(front: pid, focused: 8518, onScreen: log.contains("focus 8518"))
        }
        let report = switcher.switchReport(window(.elsewhere, element: element))
        XCTAssertEqual(report.outcome, .switched)
        XCTAssertEqual(report.landedID, 8518)
        XCTAssertTrue(report.element.map { CFEqual($0, element) } ?? false)
        control.running = []
        XCTAssertNil(switcher.switchReport(window(.elsewhere, element: element)).landedID)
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
        XCTAssertFalse(system.reopen(-1, stillWanted: { true }))
        XCTAssertNil(system.acquireElement(for: 1, pid: own))
        XCTAssertNil(system.windowID(of: TreeFacts.element(1)))
        XCTAssertEqual(system.elementPID(TreeFacts.element(1)), 900_001)
        XCTAssertFalse(system.isMinimized(TreeFacts.element(1)))
        XCTAssertFalse(system.unminimize(TreeFacts.element(1)))
        XCTAssertFalse(system.raise(TreeFacts.element(1)))
        XCTAssertEqual(system.frontProcess(1, pid: own), .unavailable)
        XCTAssertEqual(system.makeKey(1, pid: own), "makeKey=unavailable")
        XCTAssertFalse(system.observe(0, pid: own).onScreen)
        XCTAssertEqual(SystemWindowControl(accessibilityService: MockAccessibilityService())
            .frontProcess(1, pid: -1), .unavailable, "no process, no PSN")
    }

    func testRemoteToken_layout() {
        let token = RemoteTokenWindowDiscovery.token(pid: 0x0A0B, elementID: 7)
        XCTAssertEqual(token.count, 20)
        XCTAssertEqual(Array(token[0..<4]), [0x0B, 0x0A, 0, 0])
        XCTAssertEqual(Array(token[4..<8]), [0, 0, 0, 0])
        XCTAssertEqual(Array(token[8..<12]), [0x6F, 0x63, 0x6F, 0x63], "the 'coco' marker")
        XCTAssertEqual(Array(token[12..<20]), [7, 0, 0, 0, 0, 0, 0, 0])
    }

    func testRemoteTokenDiscovery_findsAWindowOfAnotherProcess() throws {
        // A real window of a separate helper process is the known fixture (07-12 Codex 8; 08-05: AltTab reads other
        // apps, and AX to its own process is answered in-process, where remote tokens find nothing). The discovery
        // must return an element for it. Skipped, explicitly, when the SPI is missing or AX is not trusted.
        guard let discovery = RemoteTokenWindowDiscovery.makeIfAvailable(maxElementID: 2000, budget: 1.0) else {
            throw XCTSkip("remote-token SPI missing on this macOS (canary A5 reports it as a change)")
        }
        try XCTSkipUnless(AXIsProcessTrusted(), "AX not trusted for the test host: cannot read another app's windows")
        let helper = try HelperWindowProcess()
        defer { helper.stop() }
        let wid = try XCTUnwrap(helper.windowID, "the helper process never showed its window")
        let service = AccessibilityService()
        // Precondition: plain AX reaches the helper and lists its window (else the helper, not discovery, is at fault).
        XCTAssertTrue(helper.axListsWindow(), "plain AX does not list the helper's window")
        let elements = discovery.windowElements(pid: helper.pid)
        XCTAssertTrue(elements.contains { service.windowID(for: $0) == wid },
                      "the helper's window was not found (\(elements.count) window elements)")
    }
}
