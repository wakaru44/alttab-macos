import XCTest
@testable import AltTab

/// The switcher on top of the window store: opening is a synchronous store read (no loading state, C2);
/// focus is recorded only when the exact window came forward (C3).
final class SwitcherViewModelTests: XCTestCase {
    private var store: WindowStore!
    private var capture: MockThumbnailCapture!
    private var switcher: MockWindowSwitcher!
    private var opens = 0
    private var viewModel: SwitcherViewModel!

    override func setUp() {
        super.setUp()
        store = WindowStore.seeded(count: 3)
        capture = MockThumbnailCapture()
        switcher = MockWindowSwitcher()
        opens = 0
        viewModel = make()
    }

    private func make(main: @escaping WorkExecutor = Executors.immediate) -> SwitcherViewModel {
        SwitcherViewModel(store: store, thumbnailCapture: capture, switcher: switcher,
                          onOpen: { [unowned self] in self.opens += 1 }, main: main)
    }

    private var shownIDs: [CGWindowID] { viewModel.windows.map { $0.windowID } }

    // MARK: - activate()

    func testActivate_showsStoreOrderSynchronously() {
        store.send(.switchConfirmed(3))
        viewModel.activate()
        XCTAssertTrue(viewModel.isActive, "no loading state: the list exists at once")
        XCTAssertEqual(shownIDs, [3, 1, 2])
    }

    func testActivate_selectsPreviousWindow() {
        viewModel.activate()
        XCTAssertEqual(viewModel.selectedIndex, 1)
    }

    func testActivate_oneWindow_selectsIt() {
        store = WindowStore.seeded(count: 1)
        viewModel = make()
        viewModel.activate()
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testActivateReverse_selectsLast() {
        viewModel.activate(reverse: true)
        XCTAssertEqual(viewModel.selectedIndex, 2)
    }

    func testActivate_emptyStore_staysInactiveWithoutUpdate() {
        store = WindowStore.seeded(count: 0)
        viewModel = make()
        var updates = 0
        viewModel.onUpdate = { updates += 1 }
        viewModel.activate()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(updates, 0)
    }

    func testActivate_callsOnUpdate_andOnOpenEachTime() {
        capture.deferCompletion = true
        var updates = 0
        viewModel.onUpdate = { updates += 1 }
        viewModel.activate()
        XCTAssertEqual(updates, 1)
        viewModel.cancel()
        viewModel.activate()
        XCTAssertEqual(opens, 2, "the liveness refresh runs on every open")
    }

    func testActivate_minimizedWindowsListedLast() {
        store = WindowStore.seeded(count: 3, minimized: [1])
        viewModel = make()
        viewModel.activate()
        XCTAssertEqual(shownIDs, [2, 3, 1])
    }

    func testEachActivate_startsNewSession_andCancelsPreviousCapture() {
        viewModel.activate()
        let first = viewModel.sessionID
        viewModel.activate()
        XCTAssertEqual(viewModel.sessionID, first + 1)
        XCTAssertEqual(capture.cancelCaptureCount, 2)
    }

    // MARK: - Thumbnails (the only async part left)

    func testActivate_capturesThumbnailsOfShownWindows() {
        viewModel.activate()
        XCTAssertEqual(capture.captureCallCount, 1)
        XCTAssertEqual(capture.lastCapturedWindows?.map { $0.windowID }, shownIDs)
    }

    func testThumbnailCompletion_replacesWindowsAndNotifies() {
        capture.deferCompletion = true
        capture.stubbedResult = [1, 2, 3].map { WindowInfoFactory.make(windowID: $0, windowTitle: "fresh") }
        viewModel.activate()
        var updates = 0
        viewModel.onUpdate = { updates += 1 }
        capture.fireCompletion()
        XCTAssertEqual(viewModel.windows.first?.windowTitle, "fresh")
        XCTAssertEqual(updates, 1)
    }

    func testThumbnailCompletionAfterCancel_isIgnored() {
        capture.deferCompletion = true
        viewModel.activate()
        viewModel.cancel()
        capture.fireCompletion()
        XCTAssertTrue(viewModel.windows.isEmpty)
    }

    func testThumbnailCompletionFromPreviousSession_isIgnored() {
        capture.deferCompletion = true
        capture.stubbedResult = [WindowInfoFactory.make(windowID: 99)]
        viewModel.activate()
        viewModel.cancel()
        viewModel.activate()
        capture.fireCompletion(at: 0)
        XCTAssertFalse(shownIDs.contains(99))
        capture.fireCompletion(at: 1)
        XCTAssertEqual(shownIDs, [99], "the current session's completion applies")
    }

    func testThumbnailCompletion_isAppliedOnMain() {
        let main = ManualExecutor()
        viewModel = make(main: main.executor)
        capture.deferCompletion = true
        capture.stubbedResult = [WindowInfoFactory.make(windowID: 99)]
        viewModel.activate()
        capture.fireCompletion()
        XCTAssertFalse(shownIDs.contains(99), "not applied on the delivering thread")
        main.runAll()
        XCTAssertEqual(shownIDs, [99])
    }

    // MARK: - Cycling

    func testCycleNext_wraps() {
        viewModel.activate()
        viewModel.cycleNext()
        XCTAssertEqual(viewModel.selectedIndex, 2)
        viewModel.cycleNext()
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testCyclePrevious_wraps() {
        viewModel.activate(reverse: true)
        viewModel.cyclePrevious()
        XCTAssertEqual(viewModel.selectedIndex, 1)
        viewModel.selectWindow(at: 0)
        viewModel.cyclePrevious()
        XCTAssertEqual(viewModel.selectedIndex, 2)
    }

    func testCycle_whenIdle_doesNothing() {
        viewModel.cycleNext()
        viewModel.cyclePrevious()
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testSelectWindow_outOfRange_isIgnored() {
        viewModel.activate()
        viewModel.selectWindow(at: 7)
        viewModel.selectWindow(at: -1)
        XCTAssertEqual(viewModel.selectedIndex, 1)
    }

    // MARK: - Confirm (C3: focus only on success)

    func testConfirm_switchesAndRecordsFocus() {
        viewModel.activate()
        viewModel.confirm()
        XCTAssertEqual(switcher.switched, [2])
        XCTAssertEqual(store.recencyIDs.first, 2)
        XCTAssertFalse(viewModel.isActive)
    }

    func testConfirm_appOnlyOutcome_doesNotRecordFocus() {
        switcher.outcome = .appOnly
        viewModel.activate()
        viewModel.confirm()
        XCTAssertEqual(switcher.switched, [2])
        XCTAssertEqual(store.recencyIDs, [1, 2, 3], "the AX focus event will report what really got focus")
    }

    func testConfirm_failedOutcome_doesNotRecordFocus() {
        switcher.outcome = .failed(.appGone)
        viewModel.activate()
        viewModel.confirm()
        XCTAssertEqual(store.recencyIDs, [1, 2, 3])
    }

    func testConfirm_whenIdle_cancelsWithoutSwitching() {
        var updates = 0
        viewModel.onUpdate = { updates += 1 }
        viewModel.confirm()
        XCTAssertTrue(switcher.switched.isEmpty)
        XCTAssertEqual(updates, 1)
    }

    func testQuickTap_switchesToPreviousWindow() {
        viewModel.activate()   // Option+Tab pressed
        viewModel.confirm()    // Option released at once: the list already exists
        XCTAssertEqual(switcher.switched, [2])
    }

    func testTwoQuickTaps_goThereAndBack() {
        viewModel.activate()
        viewModel.confirm()
        viewModel.activate()
        viewModel.confirm()
        XCTAssertEqual(switcher.switched, [2, 1], "A→B→A: the second open sees the first switch")
    }

    func testConfirmSelection_switchesToClickedWindow() {
        viewModel.activate()
        viewModel.confirmSelection(at: 2)
        XCTAssertEqual(switcher.switched, [3])
        viewModel.confirmSelection(at: 0)
        XCTAssertEqual(switcher.switched, [3], "ignored when inactive")
    }

    // MARK: - Cancel

    func testCancel_clearsStateAndCancelsCapture() {
        viewModel.activate()
        viewModel.cancel()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertTrue(viewModel.windows.isEmpty)
        XCTAssertEqual(viewModel.selectedIndex, 0)
        XCTAssertEqual(capture.cancelCaptureCount, 2)
        XCTAssertTrue(switcher.switched.isEmpty)
    }
}
