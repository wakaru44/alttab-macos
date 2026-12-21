import XCTest
import ApplicationServices
@testable import AltTab

/// The switch module (C3): one sequence for every placement, asserted as an outcome plus the recorded operations.
final class WindowSwitcherTests: XCTestCase {
    private var control: RecordingWindowControl!
    private var switcher: WindowSwitcher!
    private let element = TreeFacts.element(3)

    override func setUp() {
        super.setUp()
        control = RecordingWindowControl()
        control.tag(element, "W3")
        switcher = WindowSwitcher(control: control)
    }

    private func window(_ placement: Placement, element: AXUIElement? = nil) -> WindowInfo {
        var info = WindowInfoFactory.make(windowID: 3, ownerPID: 10, placement: placement)
        info.axElement = element
        return info
    }

    func testOnCurrentSpace_raisesActivatesRaises() {
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .switched)
        XCTAssertEqual(control.log, ["raise W3", "activate 10", "raise W3"])
    }

    func testElsewhere_cachedElementRaisedBeforeActivation_soTheSpaceFollowsTheWindow() {
        XCTAssertEqual(switcher.switchTo(window(.elsewhere, element: element)), .switched)
        XCTAssertEqual(control.log.first, "raise W3", "front window first: activation switches to its Space")
    }

    func testMinimized_unminimizesFirst() {
        XCTAssertEqual(switcher.switchTo(window(.minimized, element: element)), .switched)
        XCTAssertEqual(control.log, ["unminimize W3", "raise W3", "activate 10", "raise W3"])
    }

    func testAppHidden_unhidesFirst() {
        XCTAssertEqual(switcher.switchTo(window(.appHidden, element: element)), .switched)
        XCTAssertEqual(control.log, ["unhide 10", "raise W3", "activate 10", "raise W3"])
    }

    func testAppHiddenAndMinimized_unhidesThenUnminimizes() {
        control.minimizedElements = [element]
        XCTAssertEqual(switcher.switchTo(window(.appHidden, element: element)), .switched)
        XCTAssertEqual(Array(control.log.prefix(2)), ["unhide 10", "unminimize W3"])
    }

    func testCandidateWithoutElement_isLookedUpByID() {
        control.lookup[3] = element
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace)), .switched)
        XCTAssertEqual(control.log.first, "raise W3")
    }

    func testNoElementAtAll_activatesAppOnly() {
        XCTAssertEqual(switcher.switchTo(window(.elsewhere)), .appOnly)
        XCTAssertEqual(control.log, ["activate 10"])
    }

    func testRaiseRefused_reportsAppOnly() {
        control.refuseRaise = true
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .appOnly)
        XCTAssertEqual(control.log, ["raise W3", "activate 10"])
    }

    func testAppGone_fails() {
        control.running = []
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .failed(.appGone))
        XCTAssertTrue(control.log.isEmpty)
    }

    func testActivationRefused_fails() {
        control.refuseActivation = true
        XCTAssertEqual(switcher.switchTo(window(.onCurrentSpace, element: element)), .failed(.activationRefused))
        XCTAssertEqual(control.log, ["raise W3", "activate 10"])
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
    }
}
