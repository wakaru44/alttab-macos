import XCTest
@testable import AltTab

final class WindowEnumerationServiceTests: XCTestCase {
    var mockAccessibility: MockAccessibilityService!
    var mockMRU: MockMRUTracker!
    var service: WindowEnumerationService!

    override func setUp() {
        super.setUp()
        mockAccessibility = MockAccessibilityService()
        mockMRU = MockMRUTracker()
        service = WindowEnumerationService(accessibilityService: mockAccessibility, mruTracker: mockMRU)
    }

    // MARK: - Self-exclusion (pure, hermetic)

    func testRemovingWindows_ownedByPID_dropsOnlyThatPID() {
        let windows = [
            WindowInfoFactory.make(windowID: 1, ownerPID: 10),
            WindowInfoFactory.make(windowID: 2, ownerPID: 20),
            WindowInfoFactory.make(windowID: 3, ownerPID: 10),
        ]
        let result = WindowEnumerationService.removingWindows(ownedBy: 10, from: windows)
        XCTAssertEqual(result.map { $0.windowID }, [2])
    }

    func testRemovingWindows_doesNotFilterByOwnerName() {
        // Regression: self filter is PID-only; a foreign app named "AltTab" is kept.
        let windows = [WindowInfoFactory.make(windowID: 1, ownerPID: 20, ownerName: "AltTab")]
        let result = WindowEnumerationService.removingWindows(ownedBy: 10, from: windows)
        XCTAssertEqual(result.map { $0.windowID }, [1])
    }

    func testEnumerateWindows_excludesSelfPID() {
        // Smoke over the real pipeline: whatever the host shows, nothing of ours is returned.
        let selfPID = ProcessInfo.processInfo.processIdentifier
        XCTAssertTrue(service.enumerateWindows().allSatisfy { $0.ownerPID != selfPID })
    }

    // MARK: - Sorting (pure, hermetic)

    func testSortedByMRU_visibleBeforeMinimized() {
        // Minimized window is first in MRU order but must still come last.
        let windows = [
            WindowInfoFactory.make(windowID: 1, isMinimized: true),
            WindowInfoFactory.make(windowID: 2),
            WindowInfoFactory.make(windowID: 3),
        ]
        let result = WindowEnumerationService.sortedByMRU(windows, mruOrder: [1, 2, 3])
        XCTAssertEqual(result.map { $0.windowID }, [2, 3, 1])
    }

    func testSortedByMRU_ordersByMRUWithinGroup() {
        let windows = WindowInfoFactory.makeList(count: 3)
        let result = WindowEnumerationService.sortedByMRU(windows, mruOrder: [3, 1, 2])
        XCTAssertEqual(result.map { $0.windowID }, [3, 1, 2])
    }

    func testSortedByMRU_unknownIDsGoLast() {
        let windows = WindowInfoFactory.makeList(count: 3)
        let result = WindowEnumerationService.sortedByMRU(windows, mruOrder: [2])
        XCTAssertEqual(result.first?.windowID, 2)
        XCTAssertEqual(Set(result.map { $0.windowID }), [1, 2, 3])
    }

    // MARK: - MRU integration

    func testEnumerateWindows_prunesMRUTrackerOnce() {
        _ = service.enumerateWindows()
        XCTAssertEqual(mockMRU.pruneCalls.count, 1, "Should call prune exactly once")
    }

    func testEnumerateWindows_prunesWithReturnedWindowIDs() {
        let windows = service.enumerateWindows()
        XCTAssertEqual(mockMRU.pruneCalls.count, 1)
        XCTAssertEqual(mockMRU.pruneCalls.first, Set(windows.map { $0.windowID }),
                       "Pruned IDs should match returned window IDs")
    }

    // MARK: - Invariants of the real pipeline (hold on any host)

    func testEnumerateWindows_visibleWindowsHavePositiveBounds() {
        for window in service.enumerateWindows() where !window.isMinimized {
            XCTAssertTrue(window.bounds.width > 0 && window.bounds.height > 0,
                          "Visible window \(window.windowID) should have positive bounds")
        }
    }

    func testEnumerateWindows_noDuplicateWindowIDs() {
        let ids = service.enumerateWindows().map { $0.windowID }
        XCTAssertEqual(ids.count, Set(ids).count, "Should have no duplicate window IDs")
    }
}
