import XCTest
import ApplicationServices
@testable import AltTab

/// SwitcherController binds view <-> ViewModel (R1 click-to-switch, A2).
final class SwitcherControllerTests: XCTestCase {
    private var enumerator: MockWindowEnumerator!
    private var capture: MockThumbnailCapture!
    private var mru: MockMRUTracker!
    private var accessibility: MockAccessibilityService!
    private var viewModel: SwitcherViewModel!
    private var view: MockSwitcherView!
    private var endSessionCount = 0
    private var controller: SwitcherController!

    private let ownPID = ProcessInfo.processInfo.processIdentifier

    override func setUp() {
        super.setUp()
        enumerator = MockWindowEnumerator()
        capture = MockThumbnailCapture()
        capture.deferCompletion = true
        mru = MockMRUTracker()
        accessibility = MockAccessibilityService()
        viewModel = SwitcherViewModel(
            windowEnumerator: enumerator,
            thumbnailCapture: capture,
            windowActivator: WindowActivator(accessibilityService: accessibility),
            mruTracker: mru,
            background: Executors.immediate,
            main: Executors.immediate
        )
        view = MockSwitcherView()
        endSessionCount = 0
        controller = SwitcherController(viewModel: viewModel, view: view,
                                         endHotkeySession: { [unowned self] in self.endSessionCount += 1 })
    }

    /// Three windows of the test process, each backed by a distinct AX element.
    private func stubThreeLiveWindows() -> [AXUIElement] {
        enumerator.stubbedWindows = (1...3).map {
            WindowInfoFactory.make(windowID: CGWindowID($0), ownerPID: ownPID, windowTitle: "W\($0)")
        }
        let elements = [AXUIElementCreateApplication(ownPID), AXUIElementCreateSystemWide(),
                        AXUIElementCreateApplication(1)]
        for (index, element) in elements.enumerated() {
            accessibility.stubWindowID(CGWindowID(index + 1), for: element)
        }
        accessibility.stubbedAXWindows[ownPID] = elements
        return elements
    }

    // MARK: - Click (R1)

    func testClickOnThumbnail_activatesThatWindow() {
        let elements = stubThreeLiveWindows()
        controller.hotkeyDidActivate()

        view.click(2)

        XCTAssertEqual(accessibility.raiseWindowCalls.count, 1)
        XCTAssertTrue(CFEqual(accessibility.raiseWindowCalls[0], elements[2]), "clicked window must be raised")
        XCTAssertEqual(mru.promoteToFrontCalls.last, 3)
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(view.dismissCount, 1)
    }

    func testClickOnThumbnail_endsHotkeySession() {
        _ = stubThreeLiveWindows()
        controller.hotkeyDidActivate()
        view.click(0)
        XCTAssertEqual(endSessionCount, 1)
    }

    func testClickWhenInactive_isIgnored() {
        _ = stubThreeLiveWindows()
        view.click(0)
        XCTAssertEqual(endSessionCount, 0)
        XCTAssertTrue(accessibility.raiseWindowCalls.isEmpty)
    }

    func testOptionReleaseAfterClick_doesNotActivateAgain() {
        _ = stubThreeLiveWindows()
        controller.hotkeyDidActivate()
        view.click(0)
        controller.hotkeyDidConfirm()   // would only arrive if the session were not ended; must be a no-op
        XCTAssertEqual(accessibility.raiseWindowCalls.count, 1)
    }

    // MARK: - Keyboard path

    func testActivate_showsViewWithPreviousWindowSelected() {
        _ = stubThreeLiveWindows()
        controller.hotkeyDidActivate()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 1)
        XCTAssertEqual(view.showCalls.last?.windows.count, 3)
    }

    func testActivateReverse_selectsLastWindow() {
        _ = stubThreeLiveWindows()
        controller.hotkeyDidActivateReverse()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 2)
    }

    func testCycleNextAndPrevious_updateView() {
        _ = stubThreeLiveWindows()
        controller.hotkeyDidActivate()
        controller.hotkeyDidCycleNext()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 2)
        controller.hotkeyDidCyclePrevious()
        controller.hotkeyDidCyclePrevious()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 0)
    }

    func testConfirm_activatesSelectedAndDismisses() {
        let elements = stubThreeLiveWindows()
        controller.hotkeyDidActivate()
        controller.hotkeyDidConfirm()
        XCTAssertTrue(CFEqual(accessibility.raiseWindowCalls.first, elements[1]))
        XCTAssertEqual(view.dismissCount, 1)
    }

    func testCancel_dismissesWithoutActivating() {
        _ = stubThreeLiveWindows()
        controller.hotkeyDidActivate()
        controller.hotkeyDidCancel()
        XCTAssertEqual(view.dismissCount, 1)
        XCTAssertTrue(accessibility.raiseWindowCalls.isEmpty)
    }
}
