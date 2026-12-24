import XCTest
import ApplicationServices
@testable import AltTab

/// R4: a hung app must not block AX callers for the default ~6 s.
final class AccessibilityServiceTests: XCTestCase {

    func testInit_setsGlobalMessagingTimeoutOnSystemWideElement() {
        var calls: [(AXUIElement, Float)] = []
        _ = AccessibilityService(setMessagingTimeout: { element, timeout in
            calls.append((element, timeout))
            return .success
        })
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(CFEqual(calls[0].0, AXUIElementCreateSystemWide()), "system-wide element = global timeout")
        XCTAssertEqual(calls[0].1, AccessibilityService.defaultMessagingTimeout)
    }

    func testDefaultTimeout_isWellBelowAXDefault() {
        XCTAssertGreaterThan(AccessibilityService.defaultMessagingTimeout, 0)
        XCTAssertLessThanOrEqual(AccessibilityService.defaultMessagingTimeout, 1.0)
    }

    func testTimeoutFailsUntilTrusted_isRetriedOnNextQuery_thenNotAgain() {
        var results: [AXError] = [.apiDisabled, .success]
        var calls: [Float] = []
        let service = AccessibilityService(messagingTimeout: 0.1, setMessagingTimeout: { _, timeout in
            calls.append(timeout)
            return results.removeFirst()
        })
        XCTAssertEqual(calls, [0.1], "tried at init, failed (not trusted yet)")

        _ = service.axWindows(for: 999_999)
        XCTAssertEqual(calls.count, 2, "retried before the next app query")

        _ = service.focusedWindow(for: 999_999)
        _ = service.axWindows(for: 999_999)
        XCTAssertEqual(calls.count, 2, "not retried once applied")
    }

    func testQueriesOnUnknownPID_returnEmptyWithoutBlocking() {
        let service = AccessibilityService(setMessagingTimeout: { _, _ in .success })
        let start = Date()
        XCTAssertTrue(service.axWindows(for: 999_999).isEmpty)
        XCTAssertNil(service.focusedWindow(for: 999_999))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
