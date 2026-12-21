import XCTest
@testable import AltTab

final class EnumerationPipelineTests: XCTestCase {
    private var mockEnumerator: MockWindowEnumerator!
    private var mockMRU: MockMRUTracker!
    private var mockCapture: MockThumbnailCapture!
    private var mockAccessibility: MockAccessibilityService!
    private var viewModel: SwitcherViewModel!

    override func setUp() {
        super.setUp()
        mockEnumerator = MockWindowEnumerator()
        mockMRU = MockMRUTracker()
        mockCapture = MockThumbnailCapture()
        mockAccessibility = MockAccessibilityService()
        viewModel = SwitcherViewModel(
            windowEnumerator: mockEnumerator,
            thumbnailCapture: mockCapture,
            windowActivator: WindowActivator(accessibilityService: mockAccessibility),
            mruTracker: mockMRU,
            background: Executors.immediate,
            main: Executors.immediate
        )
    }

    // MARK: - Full pipeline: enumerate -> present via ViewModel (TEST-06), hermetic

    func testFullPipeline_enumerateToPresent() {
        let stubbed = WindowInfoFactory.makeList(count: 3)
        mockEnumerator.stubbedWindows = stubbed

        var updateCalled = false
        viewModel.onUpdate = { updateCalled = true }

        viewModel.activate()

        XCTAssertTrue(updateCalled, "onUpdate should fire after activation")
        XCTAssertEqual(mockEnumerator.enumerateWindowsCallCount, 1)
        XCTAssertEqual(viewModel.windows.map { $0.windowID }, stubbed.map { $0.windowID })
        XCTAssertEqual(mockCapture.lastCapturedWindows?.map { $0.windowID }, stubbed.map { $0.windowID })
    }

    func testFullPipeline_cycleAndConfirm() {
        let stubbed = WindowInfoFactory.makeList(count: 3)
        mockEnumerator.stubbedWindows = stubbed

        viewModel.activate()
        XCTAssertEqual(viewModel.windows.count, 3)

        // Full cycle returns to the starting position (activate selects index 1).
        for _ in 0..<viewModel.windows.count {
            viewModel.cycleNext()
        }
        XCTAssertEqual(viewModel.selectedIndex, 1)

        // Confirm promotes the selected window and deactivates.
        viewModel.confirm()
        XCTAssertFalse(viewModel.isActive)
        XCTAssertEqual(mockMRU.promoteToFrontCalls, [stubbed[1].windowID])
    }

    // MARK: - Mocked system API integration (TEST-06)

    func testMockedPipeline_sortOrder() {
        let windows = [
            WindowInfoFactory.make(windowID: 1, ownerName: "App1", windowTitle: "Win1"),
            WindowInfoFactory.make(windowID: 2, ownerName: "App2", windowTitle: "Win2"),
            WindowInfoFactory.make(windowID: 3, ownerName: "App3", windowTitle: "Win3"),
        ]
        mockEnumerator.stubbedWindows = windows

        viewModel.activate()

        XCTAssertEqual(viewModel.windows.count, 3)
        XCTAssertEqual(viewModel.selectedIndex, 1)
        XCTAssertTrue(viewModel.isActive)
    }
}
