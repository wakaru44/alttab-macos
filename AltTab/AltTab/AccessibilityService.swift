import Cocoa
import ApplicationServices

/// Thin wrapper over the AX C API. Sets a short global AX messaging timeout so a hung
/// app answers "cannot complete" quickly instead of blocking the caller for ~6 s.
final class AccessibilityService: AccessibilityProviding {

    /// Signature of `AXUIElementSetMessagingTimeout`, injectable so tests can fail or count calls.
    typealias TimeoutSetter = (AXUIElement, Float) -> AXError

    /// Seconds an AX message may wait for the target app before failing.
    static let defaultMessagingTimeout: Float = 0.5

    private let messagingTimeout: Float
    private let setMessagingTimeout: TimeoutSetter
    private let windowIDResolver: WindowIDLookup.Resolver?
    // Guarded by `timeoutLock`: queries arrive from main, the tracker worker and the enumeration queue.
    private var timeoutApplied = false
    private let timeoutLock = NSLock()

    /// - Parameters:
    ///   - messagingTimeout: Seconds an AX message may wait for an unresponsive app.
    ///   - setMessagingTimeout: Applies the timeout (the real AX call by default).
    ///   - windowIDResolver: AX element to CGWindowID (SPI); nil when this macOS lacks it.
    init(messagingTimeout: Float = AccessibilityService.defaultMessagingTimeout,
         setMessagingTimeout: @escaping TimeoutSetter = AXUIElementSetMessagingTimeout,
         windowIDResolver: WindowIDLookup.Resolver? = WindowIDLookup.system) {
        self.messagingTimeout = messagingTimeout
        self.setMessagingTimeout = setMessagingTimeout
        self.windowIDResolver = windowIDResolver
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

    /// All AX windows of the app. `[]` when the app has none (`noValue` / attribute unsupported); nil when AX
    /// fails (untrusted, app hung past the timeout, app gone).
    func axWindowsIfAvailable(for pid: pid_t) -> [AXUIElement]? {
        applyMessagingTimeoutIfNeeded()
        let axApp = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        switch AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) {
        case .success:
            return windowsRef as? [AXUIElement] ?? []
        case .noValue, .attributeUnsupported:
            return []
        default:
            return nil
        }
    }

    /// The app's focused window, or nil if there is none or AX fails.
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

    var canIdentifyWindows: Bool { windowIDResolver != nil }

    /// The CGWindowID of an AX window (`WindowIDLookup`); nil when the call fails or this macOS lacks the SPI.
    func windowID(for element: AXUIElement) -> CGWindowID? {
        windowIDResolver?(element)
    }

    func windowElement(for element: AXUIElement) -> AXUIElement? {
        if isWindow(element) { return element }
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &windowRef) == .success,
              let ref = windowRef, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        let window = ref as! AXUIElement // swiftlint:disable:this force_cast
        return isWindow(window) ? window : nil
    }

    private func isWindow(_ element: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success
            && roleRef as? String == kAXWindowRole
    }

    /// The AX title, nil when missing or empty.
    func windowTitle(for element: AXUIElement) -> String? {
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef) == .success,
              let title = titleRef as? String, !title.isEmpty else { return nil }
        return title
    }

    /// Whether the AX window is minimized; false if the attribute cannot be read.
    func isMinimized(_ element: AXUIElement) -> Bool {
        var minimizedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
              let isMin = minimizedRef as? Bool else { return false }
        return isMin
    }
}
