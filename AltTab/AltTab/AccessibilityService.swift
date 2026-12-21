import Cocoa
import ApplicationServices

/// Thin wrapper over the AX C API. Sets a short global AX messaging timeout so a hung
/// app answers "cannot complete" quickly instead of blocking the caller for ~6 s.
final class AccessibilityService: AccessibilityProviding {

    typealias TimeoutSetter = (AXUIElement, Float) -> AXError

    /// Seconds an AX message may wait for the target app before failing.
    static let defaultMessagingTimeout: Float = 0.5

    private let messagingTimeout: Float
    private let setMessagingTimeout: TimeoutSetter
    private var timeoutApplied = false
    private let timeoutLock = NSLock()

    init(messagingTimeout: Float = AccessibilityService.defaultMessagingTimeout,
         setMessagingTimeout: @escaping TimeoutSetter = AXUIElementSetMessagingTimeout) {
        self.messagingTimeout = messagingTimeout
        self.setMessagingTimeout = setMessagingTimeout
        applyMessagingTimeoutIfNeeded()
    }

    /// Sets the global AX timeout (system-wide element = every element of this process).
    /// Fails with kAXErrorAPIDisabled until Accessibility is granted, so it is retried
    /// before each app query until it succeeds. Thread-safe (enumeration runs off main).
    func applyMessagingTimeoutIfNeeded() {
        timeoutLock.lock()
        defer { timeoutLock.unlock() }
        guard !timeoutApplied else { return }
        timeoutApplied = setMessagingTimeout(AXUIElementCreateSystemWide(), messagingTimeout) == .success
    }

    func axWindows(for pid: pid_t) -> [AXUIElement] {
        applyMessagingTimeoutIfNeeded()
        let axApp = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { return [] }
        return windows
    }

    func focusedWindow(for pid: pid_t) -> AXUIElement? {
        applyMessagingTimeoutIfNeeded()
        let axApp = AXUIElementCreateApplication(pid)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            axApp, kAXFocusedWindowAttribute as CFString, &focusedRef
        ) == .success, let ref = focusedRef else { return nil }
        // Force cast safe: AX API guarantees AXUIElement type on .success
        return (ref as! AXUIElement) // swiftlint:disable:this force_cast
    }

    func windowID(for element: AXUIElement) -> CGWindowID? {
        var wid: CGWindowID = 0
        let result = _AXUIElementGetWindow(element, &wid)
        return result == .success && wid != 0 ? wid : nil
    }

    func windowTitle(for element: AXUIElement) -> String? {
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String, !title.isEmpty else { return nil }
        return title
    }

    func isMinimized(_ element: AXUIElement) -> Bool {
        var minimizedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
              let isMin = minimizedRef as? Bool else { return false }
        return isMin
    }

    func setMinimized(_ element: AXUIElement, value: Bool) {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, value as CFTypeRef)
    }

    func raiseWindow(_ element: AXUIElement) {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    func setMainWindow(_ element: AXUIElement) {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, true as CFTypeRef)
    }
}
