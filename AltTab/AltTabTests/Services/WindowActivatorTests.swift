import XCTest
import ApplicationServices
@testable import AltTab

final class WindowActivatorTests: XCTestCase {
    var mockAccessibility: MockAccessibilityService!
    var activator: WindowActivator!
    var validPID: pid_t!

    override func setUp() {
        super.setUp()
        mockAccessibility = MockAccessibilityService()
        activator = WindowActivator(accessibilityService: mockAccessibility)

        // Use the current process PID (guaranteed to exist)
        validPID = ProcessInfo.processInfo.processIdentifier
    }

    /// Distinct AX elements: system-wide + application element for own PID.
    private func twoElements() -> (target: AXUIElement, other: AXUIElement) {
        (AXUIElementCreateApplication(validPID), AXUIElementCreateSystemWide())
    }

    func testActivate_minimizedWindow_unminimizesMatchingElementBeforeRaise() {
        let (target, other) = twoElements()
        let window = WindowInfoFactory.make(windowID: 7, ownerPID: validPID, isMinimized: true)
        mockAccessibility.stubbedAXWindows[validPID] = [other, target]
        mockAccessibility.stubWindowID(3, for: other)
        mockAccessibility.stubWindowID(7, for: target)

        activator.activate(window: window)

        XCTAssertEqual(mockAccessibility.setMinimizedCalls.count, 1)
        XCTAssertTrue(CFEqual(mockAccessibility.setMinimizedCalls[0].0, target))
        XCTAssertFalse(mockAccessibility.setMinimizedCalls[0].1)
        XCTAssertEqual(mockAccessibility.callLog, ["setMinimized(false)", "raise", "setMain"])
    }

    func testActivate_visibleWindow_doesNotUnminimize() {
        let (target, _) = twoElements()
        let window = WindowInfoFactory.make(windowID: 7, ownerPID: validPID)
        mockAccessibility.stubbedAXWindows[validPID] = [target]
        mockAccessibility.stubWindowID(7, for: target)

        activator.activate(window: window)

        XCTAssertTrue(mockAccessibility.setMinimizedCalls.isEmpty)
    }

    func testActivate_raisesAndMainsElementMatchingWindowID() {
        let (target, other) = twoElements()
        let window = WindowInfoFactory.make(windowID: 7, ownerPID: validPID)
        // Target is second: a "grab first window" bug would raise `other`.
        mockAccessibility.stubbedAXWindows[validPID] = [other, target]
        mockAccessibility.stubWindowID(3, for: other)
        mockAccessibility.stubWindowID(7, for: target)

        activator.activate(window: window)

        XCTAssertEqual(mockAccessibility.raiseWindowCalls.count, 1)
        XCTAssertTrue(CFEqual(mockAccessibility.raiseWindowCalls[0], target))
        XCTAssertEqual(mockAccessibility.setMainWindowCalls.count, 1)
        XCTAssertTrue(CFEqual(mockAccessibility.setMainWindowCalls[0], target))
    }

    func testActivate_idMismatch_fallsBackToTitleMatch() {
        let (target, other) = twoElements()
        let window = WindowInfoFactory.make(windowID: 7, ownerPID: validPID, windowTitle: "Doc")
        mockAccessibility.stubbedAXWindows[validPID] = [other, target]
        mockAccessibility.stubWindowID(3, for: other)
        mockAccessibility.stubWindowID(4, for: target)
        mockAccessibility.stubWindowTitle("Other", for: other)
        mockAccessibility.stubWindowTitle("Doc", for: target)

        activator.activate(window: window)

        XCTAssertEqual(mockAccessibility.raiseWindowCalls.count, 1)
        XCTAssertTrue(CFEqual(mockAccessibility.raiseWindowCalls[0], target))
    }

    func testActivate_noIDOrTitleMatch_raisesFirstWindowAsLastResort() {
        let (first, second) = twoElements()
        let window = WindowInfoFactory.make(windowID: 7, ownerPID: validPID, windowTitle: "Gone")
        mockAccessibility.stubbedAXWindows[validPID] = [first, second]
        mockAccessibility.stubWindowID(3, for: first)
        mockAccessibility.stubWindowID(4, for: second)

        activator.activate(window: window)

        XCTAssertEqual(mockAccessibility.raiseWindowCalls.count, 1)
        XCTAssertTrue(CFEqual(mockAccessibility.raiseWindowCalls[0], first))
    }

    func testActivate_noAXWindows_raisesNothing() {
        let window = WindowInfoFactory.make(windowID: 7, ownerPID: validPID)

        activator.activate(window: window)

        XCTAssertTrue(mockAccessibility.raiseWindowCalls.isEmpty)
        XCTAssertTrue(mockAccessibility.setMainWindowCalls.isEmpty)
    }
}
