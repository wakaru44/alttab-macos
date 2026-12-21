import Cocoa
import ApplicationServices
@testable import AltTab

final class MockAccessibilityService: AccessibilityProviding {
    var stubbedAXWindows: [pid_t: [AXUIElement]] = [:]
    var stubbedFocusedWindow: [pid_t: AXUIElement] = [:]

    // Use arrays of tuples since AXUIElement is not Hashable
    private var windowIDMap: [(AXUIElement, CGWindowID)] = []
    private var windowTitleMap: [(AXUIElement, String)] = []
    private var minimizedElements: [AXUIElement] = []

    // Spy tracking
    var raiseWindowCalls: [AXUIElement] = []
    var setMainWindowCalls: [AXUIElement] = []
    var setMinimizedCalls: [(AXUIElement, Bool)] = []
    /// Ordered log of mutating calls: "setMinimized(true|false)", "raise", "setMain".
    var callLog: [String] = []

    var raiseWindowCalled: Bool { !raiseWindowCalls.isEmpty }
    var setMainWindowCalled: Bool { !setMainWindowCalls.isEmpty }

    func stubWindowID(_ id: CGWindowID, for element: AXUIElement) {
        windowIDMap.append((element, id))
    }

    func stubWindowTitle(_ title: String, for element: AXUIElement) {
        windowTitleMap.append((element, title))
    }

    func stubMinimized(_ element: AXUIElement) {
        minimizedElements.append(element)
    }

    var applyTimeoutCount = 0
    /// Called on every applyMessagingTimeoutIfNeeded(), on the calling thread (ordering tests).
    var onApplyTimeout: (() -> Void)?

    func applyMessagingTimeoutIfNeeded() {
        applyTimeoutCount += 1
        onApplyTimeout?()
    }

    /// PIDs whose AX window query fails (hung or untrusted app).
    var failingPIDs = Set<pid_t>()

    func axWindowsIfAvailable(for pid: pid_t) -> [AXUIElement]? {
        failingPIDs.contains(pid) ? nil : stubbedAXWindows[pid] ?? []
    }

    func focusedWindow(for pid: pid_t) -> AXUIElement? {
        stubbedFocusedWindow[pid]
    }

    func windowID(for element: AXUIElement) -> CGWindowID? {
        windowIDMap.first(where: { CFEqual($0.0, element) })?.1
    }

    func windowTitle(for element: AXUIElement) -> String? {
        windowTitleMap.first(where: { CFEqual($0.0, element) })?.1
    }

    func isMinimized(_ element: AXUIElement) -> Bool {
        minimizedElements.contains(where: { CFEqual($0, element) })
    }

    func setMinimized(_ element: AXUIElement, value: Bool) {
        setMinimizedCalls.append((element, value))
        callLog.append("setMinimized(\(value))")
    }

    func raiseWindow(_ element: AXUIElement) {
        raiseWindowCalls.append(element)
        callLog.append("raise")
    }

    func setMainWindow(_ element: AXUIElement) {
        setMainWindowCalls.append(element)
        callLog.append("setMain")
    }
}
