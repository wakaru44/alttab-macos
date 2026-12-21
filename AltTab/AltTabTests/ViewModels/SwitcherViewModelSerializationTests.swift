import XCTest
@testable import AltTab

/// Codex F1: a committed switch (Option released before the list arrived) is never dropped.
/// Committed switches are applied in order; the next session is ordered by the updated MRU.
/// Codex F6: capture completions mutate ViewModel state on main only.
final class SwitcherViewModelSerializationTests: XCTestCase {
    private var enumerator: MockWindowEnumerator!
    private var capture: MockThumbnailCapture!
    private var mru: MockMRUTracker!
    private var background: ManualExecutor!
    private var viewModel: SwitcherViewModel!

    override func setUp() {
        super.setUp()
        enumerator = MockWindowEnumerator()
        capture = MockThumbnailCapture()
        capture.deferCompletion = true
        mru = MockMRUTracker()
        mru.mruOrder = [1, 2, 3]                       // window 1 is frontmost
        enumerator.mruForOrdering = mru
        enumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
        background = ManualExecutor()
        viewModel = SwitcherViewModel(
            windowEnumerator: enumerator,
            thumbnailCapture: capture,
            windowActivator: WindowActivator(accessibilityService: MockAccessibilityService()),
            mruTracker: mru,
            background: background.executor,
            main: Executors.immediate
        )
    }

    /// Option+Tab, release, before the list arrives.
    private func quickSwitch() {
        viewModel.activate()
        viewModel.confirm()
    }

    func testTwoQuickSwitches_firstListArrivesFirst_bothSwitchesHappenInOrder() {
        quickSwitch()                                  // A
        quickSwitch()                                  // B
        let loads = background.pending
        XCTAssertEqual(loads.count, 2)

        loads[0]()                                     // A's list
        XCTAssertEqual(mru.promoteToFrontCalls, [2], "A switches to the previous window")
        loads[1]()                                     // B's list
        XCTAssertEqual(mru.promoteToFrontCalls, [2, 1], "B switches back, ordered by the MRU A updated")
        XCTAssertFalse(viewModel.isActive)
        XCTAssertFalse(viewModel.isLoading)
    }

    func testTwoQuickSwitches_secondListArrivesFirst_bothSwitchesHappenInOrder() {
        quickSwitch()                                  // A
        quickSwitch()                                  // B
        let loads = background.pending

        loads[1]()                                     // B's list first: must wait for A
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty, "B may not switch before A")
        loads[0]()
        XCTAssertEqual(mru.promoteToFrontCalls, [2, 1])
        XCTAssertFalse(viewModel.isLoading)
    }

    func testThreeQuickSwitches_reverseArrival_allApplyInOrder() {
        quickSwitch()
        quickSwitch()
        quickSwitch()
        let loads = background.pending
        loads[2]()
        loads[1]()
        XCTAssertTrue(mru.promoteToFrontCalls.isEmpty)
        loads[0]()
        XCTAssertEqual(mru.promoteToFrontCalls, [2, 1, 2])
    }

    func testNewSessionAfterCommittedSwitch_isOrderedByUpdatedMRU() {
        quickSwitch()                                  // A committed
        viewModel.activate()                           // B: Option still held, panel should open
        let loads = background.pending

        loads[1]()
        XCTAssertFalse(viewModel.isActive, "B is not shown before A has switched")
        loads[0]()

        XCTAssertTrue(viewModel.isActive)
        XCTAssertEqual(viewModel.windows.map { $0.windowID }, [2, 1, 3], "ordered after A promoted window 2")
        XCTAssertEqual(viewModel.selectedIndex, 1)
    }

    func testInputForWaitingSession_isKept() {
        quickSwitch()                                  // A committed
        viewModel.activate()                           // B
        viewModel.cycleNext()                          // B: index 1 -> 2
        let loads = background.pending
        loads[1]()
        loads[0]()
        XCTAssertEqual(viewModel.selectedIndex, 2)
        viewModel.confirm()
        XCTAssertEqual(mru.promoteToFrontCalls, [2, 3])
    }

    func testCancelOfWaitingSession_keepsCommittedSwitch() {
        quickSwitch()                                  // A committed
        viewModel.activate()                           // B
        viewModel.cancel()                             // Esc on B
        background.runAll()
        XCTAssertEqual(mru.promoteToFrontCalls, [2], "A still happens")
        XCTAssertFalse(viewModel.isActive)
    }

    func testUncommittedLoad_isStillSupersededByNewActivate() {
        viewModel.activate()                           // A, never confirmed
        quickSwitch()                                  // B
        background.runAll()
        XCTAssertEqual(mru.promoteToFrontCalls, [2], "only B switches")
    }

    // MARK: - F3 (ViewModel side)

    func testCancel_cancelsThumbnailCapture() {
        viewModel.activate()
        background.runAll()
        let before = capture.cancelCaptureCount
        viewModel.cancel()
        XCTAssertEqual(capture.cancelCaptureCount, before + 1)
    }

    func testNewActivate_cancelsPreviousCapture() {
        viewModel.activate()
        background.runAll()
        let before = capture.cancelCaptureCount
        viewModel.activate()
        XCTAssertEqual(capture.cancelCaptureCount, before + 1)
    }

    // MARK: - F6

    func testThumbnailCompletionFromWorkerThread_isAppliedOnMain() {
        let realMainVM = SwitcherViewModel(
            windowEnumerator: enumerator,
            thumbnailCapture: capture,
            windowActivator: WindowActivator(accessibilityService: MockAccessibilityService()),
            mruTracker: mru,
            background: Executors.immediate,
            main: { DispatchQueue.main.async(execute: $0) }
        )
        let thumb = NSImage(size: NSSize(width: 4, height: 4))
        capture.stubbedResult = WindowInfoFactory.makeList(count: 3).map {
            var window = $0
            window.thumbnail = thumb
            return window
        }
        realMainVM.activate()
        drainMain()
        XCTAssertTrue(realMainVM.isActive)

        var updatesOffMain = 0
        realMainVM.onUpdate = { if !Thread.isMainThread { updatesOffMain += 1 } }

        let fired = DispatchSemaphore(value: 0)
        let worker = Thread { [capture] in
            capture?.fireCompletion()
            fired.signal()
        }
        worker.start()
        fired.wait()

        XCTAssertTrue(realMainVM.windows.allSatisfy { $0.thumbnail == nil },
                      "no ViewModel mutation on the worker thread")
        drainMain()
        XCTAssertTrue(realMainVM.windows.allSatisfy { $0.thumbnail === thumb }, "applied on main")
        XCTAssertEqual(updatesOffMain, 0)
    }

    private func drainMain() {
        let drained = expectation(description: "main")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }
}
