import XCTest
@testable import AltTab

final class SwitcherViewModelTests: XCTestCase {
    var mockEnumerator: MockWindowEnumerator!
    var mockCapture: MockThumbnailCapture!
    var mockMRU: MockMRUTracker!
    var mockAccessibility: MockAccessibilityService!
    var viewModel: SwitcherViewModel!

    override func setUp() {
        super.setUp()
        mockEnumerator = MockWindowEnumerator()
        mockCapture = MockThumbnailCapture()
        mockMRU = MockMRUTracker()
        mockAccessibility = MockAccessibilityService()
        let activator = WindowActivator(accessibilityService: mockAccessibility)
        viewModel = SwitcherViewModel(
            windowEnumerator: mockEnumerator,
            thumbnailCapture: mockCapture,
            windowActivator: activator,
            mruTracker: mockMRU,
            background: Executors.immediate,
            main: Executors.immediate
        )
    }

    // MARK: - activate()

    func testActivate_loadsWindows() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        XCTAssertEqual(viewModel.windows.count, 3)
    }

    func testActivate_setsSelectedIndexTo1() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        XCTAssertEqual(viewModel.selectedIndex, 1)
    }

    func testActivate_setsSelectedIndexTo0_whenOneWindow() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 1)
        viewModel.activate()
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testActivate_setsIsActiveTrue() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        viewModel.activate()
        XCTAssertTrue(viewModel.isActive)
    }

    func testActivate_emptyWindows_doesNotActivate() {
        mockEnumerator.stubbedWindows = []
        viewModel.activate()
        XCTAssertFalse(viewModel.isActive)
    }

    func testActivate_callsOnUpdate() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        var updateCount = 0
        viewModel.onUpdate = { updateCount += 1 }
        viewModel.activate()
        XCTAssertGreaterThanOrEqual(updateCount, 1)
    }

    func testActivate_capturesThumbnails() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        viewModel.activate()
        XCTAssertEqual(mockCapture.captureCallCount, 1)
    }

    func testActivate_thumbnailCompletion_replacesWindowsAndNotifiesAsync() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        let thumb = NSImage(size: NSSize(width: 5, height: 5))
        mockCapture.stubbedResult = [
            WindowInfoFactory.make(windowID: 1, windowTitle: "Captured 1", thumbnail: thumb),
            WindowInfoFactory.make(windowID: 2, windowTitle: "Captured 2", thumbnail: thumb),
        ]
        let updated = expectation(description: "async onUpdate after capture")
        var calls = 0
        viewModel.onUpdate = {
            calls += 1
            if calls == 2 { updated.fulfill() }  // 1: sync on activate, 2: async after capture
        }

        viewModel.activate()

        XCTAssertEqual(viewModel.windows.map { $0.windowTitle }, ["Captured 1", "Captured 2"])
        XCTAssertTrue(viewModel.windows.allSatisfy { $0.thumbnail === thumb })
        wait(for: [updated], timeout: 2)
    }

    func testActivate_thumbnailCompletionAfterCancel_isIgnored() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        mockCapture.deferCompletion = true
        viewModel.activate()
        viewModel.cancel()

        var updateCount = 0
        viewModel.onUpdate = { updateCount += 1 }
        mockCapture.fireCompletion()
        let drained = expectation(description: "main drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertTrue(viewModel.windows.isEmpty, "late capture must not resurrect windows")
        XCTAssertEqual(updateCount, 0)
    }

    // MARK: - Off-main collection (R4)

    private func makeLoadingViewModel(_ background: ManualExecutor) -> SwitcherViewModel {
        SwitcherViewModel(
            windowEnumerator: mockEnumerator,
            thumbnailCapture: mockCapture,
            windowActivator: WindowActivator(accessibilityService: mockAccessibility),
            mruTracker: mockMRU,
            background: background.executor,
            main: Executors.immediate
        )
    }

    func testActivate_collectsOffMainThenOrdersOnMain() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        let realVM = SwitcherViewModel(
            windowEnumerator: mockEnumerator,
            thumbnailCapture: mockCapture,
            windowActivator: WindowActivator(accessibilityService: mockAccessibility),
            mruTracker: mockMRU
        )
        let shown = expectation(description: "list arrives on main")
        shown.assertForOverFulfill = false   // the thumbnail completion updates again
        realVM.onUpdate = { if realVM.isActive { shown.fulfill() } }

        realVM.activate()
        XCTAssertTrue(realVM.isLoading, "activate() returns before the list is collected")
        XCTAssertFalse(realVM.isActive)

        wait(for: [shown], timeout: 2)
        XCTAssertEqual(mockEnumerator.collectedOnMainThread, [false], "collection runs off main")
        XCTAssertEqual(mockEnumerator.orderedOnMainThread, [true], "MRU ordering runs on main")
        XCTAssertEqual(realVM.windows.count, 3)
    }

    func testActivate_doesNotTouchMainUntilListArrives() {
        let background = ManualExecutor()
        mockCapture.deferCompletion = true
        let vm = makeLoadingViewModel(background)
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        var updates = 0
        vm.onUpdate = { updates += 1 }

        vm.activate()
        XCTAssertEqual(mockEnumerator.enumerateWindowsCallCount, 0, "collection is queued, not run inline")
        XCTAssertEqual(updates, 0)

        background.runAll()
        XCTAssertTrue(vm.isActive)
        XCTAssertEqual(vm.selectedIndex, 1)
        XCTAssertEqual(updates, 1)
    }

    func testCycleWhileLoading_isApplied() {
        let background = ManualExecutor()
        let vm = makeLoadingViewModel(background)
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 4)

        vm.activate()
        vm.cycleNext()
        vm.cycleNext()
        vm.cyclePrevious()
        background.runAll()

        XCTAssertEqual(vm.selectedIndex, 2, "start 1, +1 +1 -1")
    }

    func testReverseWithCyclesWhileLoading_wraps() {
        let background = ManualExecutor()
        let vm = makeLoadingViewModel(background)
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)

        vm.activate(reverse: true)
        vm.cycleNext()
        background.runAll()

        XCTAssertEqual(vm.selectedIndex, 0, "last (2) + 1 wraps to 0")
    }

    func testConfirmWhileLoading_isReplayedWhenListArrives() {
        let background = ManualExecutor()
        let vm = makeLoadingViewModel(background)
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)

        vm.activate()
        vm.confirm()                              // quick Option+Tab release
        XCTAssertTrue(mockMRU.promoteToFrontCalls.isEmpty)

        background.runAll()
        XCTAssertEqual(mockMRU.promoteToFrontCalls, [2], "previous window (index 1) is activated")
        XCTAssertFalse(vm.isActive)
        XCTAssertEqual(mockCapture.captureCallCount, 0, "no thumbnails for a panel that never showed")
    }

    func testCancelWhileLoading_dropsResult() {
        let background = ManualExecutor()
        let vm = makeLoadingViewModel(background)
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)

        vm.activate()
        vm.cancel()
        background.runAll()

        XCTAssertFalse(vm.isActive)
        XCTAssertTrue(vm.windows.isEmpty)
        XCTAssertTrue(mockMRU.promoteToFrontCalls.isEmpty)
    }

    func testStaleLoad_isIgnored() {
        let background = ManualExecutor()
        let vm = makeLoadingViewModel(background)
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        vm.activate()                             // load A queued
        let loadA = background.pending
        vm.cancel()

        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2, ownerName: "B")
        vm.activate()                             // load B queued
        let loadB = background.pending.suffix(1)
        loadB.forEach { $0() }
        XCTAssertEqual(vm.windows.count, 2)

        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 5, ownerName: "A")
        loadA.forEach { $0() }                    // A arrives late
        XCTAssertEqual(vm.windows.count, 2)
        XCTAssertTrue(vm.windows.allSatisfy { $0.ownerName == "B" })
    }

    func testEmptyList_staysInactive() {
        let background = ManualExecutor()
        let vm = makeLoadingViewModel(background)
        vm.activate()
        vm.confirm()
        background.runAll()
        XCTAssertFalse(vm.isActive)
        XCTAssertFalse(vm.isLoading)
    }

    // MARK: - Session token (R2)

    func testStaleCompletionFromPreviousSession_isIgnored() {
        mockCapture.deferCompletion = true
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        mockCapture.stubbedResult = WindowInfoFactory.makeList(count: 3, ownerName: "SessionA")
        viewModel.activate()                       // session A, capture call 0
        viewModel.cancel()

        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2, ownerName: "SessionB")
        mockCapture.stubbedResult = []
        viewModel.activate()                       // session B, capture call 1
        viewModel.cycleNext()

        mockCapture.fireCompletion(at: 0)          // late result of A arrives while B is open

        XCTAssertEqual(viewModel.windows.count, 2)
        XCTAssertTrue(viewModel.windows.allSatisfy { $0.ownerName == "SessionB" })
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testCompletionFromCurrentSession_isApplied() {
        mockCapture.deferCompletion = true
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        viewModel.activate()
        viewModel.cancel()
        viewModel.activate()

        let thumb = NSImage(size: NSSize(width: 3, height: 3))
        mockCapture.stubbedResult = []
        mockCapture.fireCompletion(at: 0)
        XCTAssertTrue(viewModel.windows.allSatisfy { $0.thumbnail == nil })

        // Re-run with a thumbnail-bearing result for the current session.
        mockCapture.stubbedResult = WindowInfoFactory.makeList(count: 2).map {
            var window = $0
            window.thumbnail = thumb
            return window
        }
        viewModel.cancel()
        viewModel.activate()                       // capture call 2 = current session
        mockCapture.fireCompletion(at: 2)
        XCTAssertTrue(viewModel.windows.allSatisfy { $0.thumbnail === thumb })
    }

    func testEachActivate_startsNewSession() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        viewModel.activate()
        let first = viewModel.sessionID
        viewModel.activate()
        XCTAssertEqual(viewModel.sessionID, first + 1)
    }

    // MARK: - cycleNext()

    func testCycleNext_incrementsIndex() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        let initial = viewModel.selectedIndex
        viewModel.cycleNext()
        XCTAssertEqual(viewModel.selectedIndex, initial + 1)
    }

    func testCycleNext_wrapsToZero() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.selectWindow(at: 2)
        viewModel.cycleNext()
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testCycleNext_emptyWindows_noChange() {
        viewModel.cycleNext()
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    // MARK: - cyclePrevious()

    func testCyclePrevious_decrementsIndex() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.selectWindow(at: 2)
        viewModel.cyclePrevious()
        XCTAssertEqual(viewModel.selectedIndex, 1)
    }

    func testCyclePrevious_wrapsToLast() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.selectWindow(at: 0)
        viewModel.cyclePrevious()
        XCTAssertEqual(viewModel.selectedIndex, 2)
    }

    // MARK: - confirm()

    func testConfirm_promotesWindowInMRU() {
        let windows = WindowInfoFactory.makeList(count: 3)
        mockEnumerator.stubbedWindows = windows
        viewModel.activate()
        let selectedWindow = viewModel.windows[viewModel.selectedIndex]
        viewModel.confirm()
        XCTAssertTrue(mockMRU.promoteToFrontCalls.contains(selectedWindow.windowID))
    }

    func testConfirm_deactivates() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
        viewModel.activate()
        viewModel.confirm()
        XCTAssertFalse(viewModel.isActive)
    }

    func testConfirm_emptyWindows_cancels() {
        viewModel.confirm()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    // MARK: - cancel()

    func testCancel_resetsState() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.cancel()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertTrue(viewModel.windows.isEmpty)
        XCTAssertEqual(viewModel.selectedIndex, 0)
    }

    func testCancel_callsOnUpdate() {
        var updateCalled = false
        viewModel.onUpdate = { updateCalled = true }
        viewModel.cancel()
        XCTAssertTrue(updateCalled)
    }

    // MARK: - activate(reverse:) / confirmSelection(at:)

    func testActivateReverse_selectsLastWindow() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 4)
        viewModel.activate(reverse: true)
        XCTAssertEqual(viewModel.selectedIndex, 3)
    }

    func testConfirmSelection_promotesClickedWindowAndDeactivates() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.confirmSelection(at: 2)
        XCTAssertEqual(mockMRU.promoteToFrontCalls, [3])
        XCTAssertFalse(viewModel.isActive)
    }

    func testConfirmSelection_outOfRange_isIgnored() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.confirmSelection(at: 5)
        XCTAssertTrue(viewModel.isActive)
        XCTAssertTrue(mockMRU.promoteToFrontCalls.isEmpty)
    }

    func testConfirmSelection_whenInactive_isIgnored() {
        viewModel.confirmSelection(at: 0)
        XCTAssertTrue(mockMRU.promoteToFrontCalls.isEmpty)
    }

    // MARK: - selectWindow(at:)

    func testSelectWindow_validIndex_updatesSelection() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        viewModel.selectWindow(at: 2)
        XCTAssertEqual(viewModel.selectedIndex, 2)
    }

    func testSelectWindow_negativeIndex_noChange() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        let before = viewModel.selectedIndex
        viewModel.selectWindow(at: -1)
        XCTAssertEqual(viewModel.selectedIndex, before)
    }

    func testSelectWindow_outOfBounds_noChange() {
        mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        viewModel.activate()
        let before = viewModel.selectedIndex
        viewModel.selectWindow(at: 10)
        XCTAssertEqual(viewModel.selectedIndex, before)
    }
}
