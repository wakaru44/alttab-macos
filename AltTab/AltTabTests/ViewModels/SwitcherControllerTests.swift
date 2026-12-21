import XCTest
import ApplicationServices
@testable import AltTab

/// SwitcherController binds view <-> ViewModel (R1 click-to-switch, A2).
final class SwitcherControllerTests: XCTestCase {
    private var store: WindowStore!
    private var capture: MockThumbnailCapture!
    private var control: RecordingWindowControl!
    private var viewModel: SwitcherViewModel!
    private var view: MockSwitcherView!
    private var endSessionCount = 0
    private var controller: SwitcherController!

    override func setUp() {
        super.setUp()
        store = WindowStore.seeded(count: 3)
        capture = MockThumbnailCapture()
        capture.deferCompletion = true
        control = RecordingWindowControl()
        for id: Int32 in 1...3 { control.tag(TreeFacts.element(id), "W\(id)", id: CGWindowID(id)) }
        viewModel = SwitcherViewModel(store: store, thumbnailCapture: capture,
                                      switcher: syncSwitcher(), main: Executors.immediate)
        view = MockSwitcherView()
        endSessionCount = 0
        controller = SwitcherController(viewModel: viewModel, view: view,
                                         endHotkeySession: { [unowned self] in self.endSessionCount += 1 })
    }

    /// The real switch, run inline (no queue hop, no sleeping) so assertions follow the click at once.
    private func syncSwitcher() -> WindowSwitcher {
        WindowSwitcher(control: control, log: { _ in }, queue: Executors.immediate,
                       main: Executors.immediate, sleep: { _ in }, now: Date.init)
    }

    private var raised: [String] { control.log.filter { $0.hasPrefix("raise") } }

    // MARK: - Click (R1)

    func testClickOnThumbnail_activatesThatWindow() {
        controller.hotkeyDidActivate()

        view.click(2)

        XCTAssertEqual(raised, ["raise W3"], "clicked window must be raised")
        XCTAssertEqual(control.log.first, "focus 3", "exact window fronted first")
        XCTAssertEqual(store.recencyIDs.first, 3)
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(view.dismissCount, 1)
    }

    func testClickOnThumbnail_endsHotkeySession() {
        controller.hotkeyDidActivate()
        view.click(0)
        XCTAssertEqual(endSessionCount, 1)
    }

    func testClickWhenInactive_isIgnored() {
        view.click(0)
        XCTAssertEqual(endSessionCount, 0)
        XCTAssertTrue(control.log.isEmpty)
    }

    func testOptionReleaseAfterClick_doesNotActivateAgain() {
        controller.hotkeyDidActivate()
        view.click(0)
        controller.hotkeyDidConfirm()   // would only arrive if the session were not ended; must be a no-op
        XCTAssertEqual(control.log.filter { $0.hasPrefix("focus") }.count, 1)
    }

    // MARK: - Keyboard path

    func testActivate_showsViewWithPreviousWindowSelected() {
        controller.hotkeyDidActivate()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 1)
        XCTAssertEqual(view.showCalls.last?.windows.count, 3)
    }

    func testActivateReverse_selectsLastWindow() {
        controller.hotkeyDidActivateReverse()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 2)
    }

    func testCycleNextAndPrevious_updateView() {
        controller.hotkeyDidActivate()
        controller.hotkeyDidCycleNext()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 2)
        controller.hotkeyDidCyclePrevious()
        controller.hotkeyDidCyclePrevious()
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 0)
    }

    func testUpDown_moveByTheViewsColumnCount() {
        store = WindowStore.seeded(count: 7)
        viewModel = SwitcherViewModel(store: store, thumbnailCapture: capture,
                                      switcher: syncSwitcher(), main: Executors.immediate)
        controller = SwitcherController(viewModel: viewModel, view: view, endHotkeySession: {})
        view.columnCount = 3
        controller.hotkeyDidActivate()                 // index 1
        controller.hotkeyDidMoveRow(by: 1)
        XCTAssertEqual(view.showCalls.last?.selectedIndex, 4)
        controller.hotkeyDidMoveRow(by: 1)
        XCTAssertEqual(viewModel.selectedIndex, 4, "row 3 has no cell under column 1: no move")
        controller.hotkeyDidMoveRow(by: -1)
        controller.hotkeyDidMoveRow(by: -1)
        XCTAssertEqual(viewModel.selectedIndex, 1, "top row: up does nothing")
    }

    func testConfirm_activatesSelectedAndDismisses() {
        controller.hotkeyDidActivate()
        controller.hotkeyDidConfirm()
        XCTAssertEqual(raised.first, "raise W2")
        XCTAssertEqual(view.dismissCount, 1)
    }

    func testCancel_dismissesWithoutActivating() {
        controller.hotkeyDidActivate()
        controller.hotkeyDidCancel()
        XCTAssertEqual(view.dismissCount, 1)
        XCTAssertTrue(control.log.isEmpty)
    }
}
