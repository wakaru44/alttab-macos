import XCTest
import ApplicationServices
@testable import AltTab

/// The switch module (C3): one sequence for every placement, asserted as an outcome plus the recorded operations.
final class WindowSwitcherTests: XCTestCase {
    private var control: RecordingWindowControl!
    private var switcher: WindowSwitcher!
    private var logged: [String] = []
    private var later: ManualExecutor!
    private let element = TreeFacts.element(3)

    override func setUp() {
        super.setUp()
        control = RecordingWindowControl()
        control.tag(element, "W3")
        logged = []
        later = ManualExecutor()
        switcher = WindowSwitcher(control: control, log: { [unowned self] in self.logged.append($0) },
                                  later: later.executor)
    }

    private func window(_ placement: Placement, element: AXUIElement? = nil) -> WindowInfo {
        var info = WindowInfoFactory.make(windowID: 3, ownerPID: 10, placement: placement)
        info.axElement = element
        return info
    }

    func testOnCurrentSpace_raisesActivatesRaises() {
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(control.log, ["focus 3", "raise W3", "activate 10", "raise W3"])
    }

    func testElsewhere_cachedElementRaisedBeforeActivation_soTheSpaceFollowsTheWindow() {
        XCTAssertEqual(switcher.switchTo(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(control.log.dropFirst().first, "raise W3",
                       "public path: front window first, so activation switches to its Space")
    }

    func testMinimized_unminimizesFirst() {
        XCTAssertEqual(switcher.switchTo(window(.minimized, element: element)), .switched)
        XCTAssertEqual(control.log, ["unminimize W3", "focus 3", "raise W3", "activate 10", "raise W3"])
    }

    func testAppHidden_unhidesFirst() {
        XCTAssertEqual(switcher.switchTo(window(.appHidden, element: element)), .switched)
        XCTAssertEqual(control.log, ["unhide 10", "focus 3", "raise W3", "activate 10", "raise W3"])
    }

    func testAppHiddenAndMinimized_unhidesThenUnminimizes() {
        control.minimizedElements = [element]
        XCTAssertEqual(switcher.switchTo(window(.appHidden, element: element)), .switched)
        XCTAssertEqual(Array(control.log.prefix(2)), ["unhide 10", "unminimize W3"])
    }

    func testCandidateWithoutElement_isLookedUpByID() {
        control.lookup[3] = element
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace)), .switched)
        XCTAssertEqual(control.log.dropFirst().first, "raise W3")
    }

    func testNoElementAtAll_activatesAppOnly() {
        XCTAssertEqual(switcher.switchTo(window(.elsewhere)), .appOnly)
        XCTAssertEqual(control.log, ["focus 3", "activate 10"])
    }

    func testRaiseRefused_reportsAppOnly() {
        control.refuseRaise = true
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .appOnly)
        XCTAssertEqual(control.log, ["focus 3", "raise W3", "activate 10"])
    }

    func testAppGone_fails() {
        control.running = []
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .failed(.appGone))
        XCTAssertTrue(control.log.isEmpty)
    }

    func testActivationRefused_fails() {
        control.refuseActivation = true
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .failed(.activationRefused))
        XCTAssertEqual(control.log, ["focus 3", "raise W3", "activate 10"])
        XCTAssertEqual(switcher.switchTo(window(.elsewhere)), .failed(.activationRefused))
    }

    func testUnminimizeRefused_fails() {
        control.refuseUnminimize = true
        XCTAssertEqual(switcher.switchTo(window(.minimized, element: element)), .failed(.unminimizeRefused))
        XCTAssertFalse(control.log.contains("activate 10"))
    }

    func testSystemControl_smoke() {
        // The real adapter against the test host with a mock AX: no crash, no lookup hit.
        let system = SystemWindowControl(accessibilityService: MockAccessibilityService())
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertTrue(system.isRunning(own))
        XCTAssertFalse(system.isRunning(-1))
        XCTAssertNil(system.element(for: 1, pid: own))
        XCTAssertFalse(system.isMinimized(TreeFacts.element(1)))
        XCTAssertFalse(system.unminimize(TreeFacts.element(1)), "not a window: AX refuses")
        XCTAssertFalse(system.raise(TreeFacts.element(1)))
        XCTAssertFalse(system.unhide(-1))
        XCTAssertFalse(system.activate(-1))
        XCTAssertEqual(system.focusWindow(1, pid: -1), .unavailable, "no process, no PSN: public path")
        XCTAssertEqual(SystemWindowControl(accessibilityService: MockAccessibilityService(), skyLight: nil)
            .focusWindow(1, pid: own), .unavailable, "symbols missing: public path")
        XCTAssertNil(system.windowID(of: TreeFacts.element(1)))
        XCTAssertFalse(system.frontmostDescription().isEmpty)
    }

    // MARK: 07-07 SkyLight exact-window focus

    func testSkyLight_fullscreenWindow_focusedByIDThenRaised_noAppActivation() {
        control.skyLightFocuses = true
        XCTAssertEqual(switcher.switchTo(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(control.log, ["focus 3", "raise W3"], "SkyLight switches Space; no app-level activation")
    }

    func testSkyLight_candidateWithoutElement_isStillSwitchedExactly() {
        control.skyLightFocuses = true
        XCTAssertEqual(switcher.switchTo(window(.elsewhere)), .switched)
        XCTAssertEqual(control.log, ["focus 3"])
    }

    func testSkyLight_minimized_unminimizesBeforeFocus() {
        control.skyLightFocuses = true
        XCTAssertEqual(switcher.switchTo(window(.minimized, element: element)), .switched)
        XCTAssertEqual(control.log, ["unminimize W3", "focus 3", "raise W3"])
    }

    func testSkyLight_hiddenApp_unhidesFirst() {
        control.skyLightFocuses = true
        XCTAssertEqual(switcher.switchTo(window(.appHidden, element: element)), .switched)
        XCTAssertEqual(control.log.first, "unhide 10")
    }

    // MARK: 07-08 fullscreen: SkyLight codes never gate, no activation, stale IDs, switch log

    func testSkyLight_nonZeroResultCodes_stillNoActivation() {
        // The founder's failure: a non-zero setFront code used to fall back to app activation, which fronted
        // Chrome's normal window instead of its fullscreen one. Codes are logged, never gate the switch.
        control.skyLightFocuses = true
        XCTAssertEqual(switcher.switchTo(window(.elsewhere, element: element)), .switched)
        XCTAssertFalse(control.log.contains("activate 10"))
        XCTAssertTrue(logged.first?.contains("skylight setFront=1000 makeKey=[0, 0]") == true, "\(logged)")
    }

    func testFullscreenReCreatedWindow_focusesTheElementsCurrentID() {
        control.skyLightFocuses = true
        control.currentIDs = [(element, 8518)]           // store still says 3; fullscreen re-created it
        XCTAssertEqual(switcher.switchTo(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(control.log, ["focus 8518", "raise W3"])
        XCTAssertTrue(logged.first?.contains("id 3->8518") == true)
    }

    func testUnchangedID_isFocusedAsIs() {
        control.skyLightFocuses = true
        control.currentIDs = [(element, 3)]
        _ = switcher.switchTo(window(.onCurrentSpace, element: element))
        XCTAssertEqual(control.log.first, "focus 3")
    }

    func testSwitchLog_recordsTargetStepsOutcome_thenFrontmostLater() {
        control.skyLightFocuses = true
        let info = WindowInfo(windowID: 3, ownerPID: 10, ownerName: "Chrome", windowTitle: "Doc", bounds: .zero,
                          placement: .elsewhere, axElement: element)
        _ = switcher.switchTo(info)
        XCTAssertEqual(logged, ["switch 3 Chrome placement=elsewhere confirmed: element=cached, "
                                + "skylight setFront=1000 makeKey=[0, 0], raise=true -> switched"])
        later.runAll()
        XCTAssertEqual(logged.last, "switch 3 +300ms frontmost: Front pid 10 window 3")
    }

    func testSwitchLog_publicPathAndFailures() {
        _ = switcher.switchTo(window(.onCurrentSpace, element: element))
        XCTAssertTrue(logged[0].hasSuffix("element=cached, skylight unavailable, raise=true, activate -> switched"),
                      logged[0])
        control.running = []
        _ = switcher.switchTo(window(.elsewhere))
        XCTAssertTrue(logged[1].contains("candidate: ") && logged[1].contains("appGone"), logged[1])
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
