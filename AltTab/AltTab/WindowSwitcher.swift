import Cocoa
import ApplicationServices

/// What a switch achieved. The store records focus only for `.switched` (ARCH-DEEPEN C3): when only the app came
/// forward, the AX focus notification reports which window really got focus.
enum SwitchOutcome: Equatable {
    /// That exact window was raised and its app activated.
    case switched
    /// The window could not be raised (no element, or AX refused); its app was activated instead.
    case appOnly
    /// Nothing switched.
    case failed(SwitchFailure)
}

enum SwitchFailure: Equatable {
    case appGone
    case unminimizeRefused
    case activationRefused
}

/// The write side of a switch: app control and AX writes (system adapter in the app, recording adapter in tests).
/// Every call may block for up to the AX messaging timeout on a hung app.
protocol WindowControlling: AnyObject {
    func isRunning(_ pid: pid_t) -> Bool
    /// Unhides a hidden (Cmd-H) app.
    @discardableResult func unhide(_ pid: pid_t) -> Bool
    /// Activates the app; macOS switches to the Space of its front window.
    func activate(_ pid: pid_t) -> Bool
    /// Finds the window's AX element by ID among the app's AX windows (current Space only).
    func element(for windowID: CGWindowID, pid: pid_t) -> AXUIElement?
    func isMinimized(_ element: AXUIElement) -> Bool
    func unminimize(_ element: AXUIElement) -> Bool
    /// Makes the window its app's main window and raises it.
    @discardableResult func raise(_ element: AXUIElement) -> Bool
    /// Fronts exactly this window by ID, switching Space (fullscreen included). SPI (SkyLight); false when it is
    /// unavailable or refused, and the caller falls back to the public path.
    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> Bool
}

/// Switches to one window. Synchronous, main thread.
protocol WindowSwitching: AnyObject {
    func switchTo(_ window: WindowInfo) -> SwitchOutcome
}

/// One switch for every placement (07-CONTEXT §9): unhide, unminimize, then front the exact window by ID through
/// SkyLight (switches Space, fullscreen included) and raise it; when SkyLight is unavailable or refuses, the public
/// path: raise the exact window, activate its app (which switches Space), raise again. Reports what happened.
final class WindowSwitcher: WindowSwitching {

    private let control: WindowControlling

    init(control: WindowControlling) {
        self.control = control
    }

    func switchTo(_ window: WindowInfo) -> SwitchOutcome {
        let pid = window.ownerPID
        guard control.isRunning(pid) else { return .failed(.appGone) }
        if window.placement == .appHidden { control.unhide(pid) }

        // The cached element works across Spaces; a CG-only candidate has none and is looked up (current Space).
        guard let element = window.axElement ?? control.element(for: window.windowID, pid: pid) else {
            // No element (a candidate not yet confirmed): SkyLight can still front it by ID.
            if control.focusWindow(window.windowID, pid: pid) { return .switched }
            return control.activate(pid) ? .appOnly : .failed(.activationRefused)
        }
        // A hidden app's window may also be minimized: hiding is an app fact, so ask AX.
        let minimized = window.placement == .minimized
            || (window.placement == .appHidden && control.isMinimized(element))
        if minimized, !control.unminimize(element) { return .failed(.unminimizeRefused) }

        // Exact window by ID (07-07): the only way into a fullscreen Space; AX raise keeps it in front of its app.
        if control.focusWindow(window.windowID, pid: pid) {
            control.raise(element)
            return .switched
        }

        // Public path. Raise first: the window becomes its app's front window, so activation switches to its Space.
        let raised = control.raise(element)
        guard control.activate(pid) else { return .failed(.activationRefused) }
        guard raised else { return .appOnly }
        // Some apps re-front their previous key window on activation.
        control.raise(element)
        return .switched
    }
}

/// System adapter: NSRunningApplication for app control, AX for window writes.
final class SystemWindowControl: WindowControlling {

    private let accessibilityService: AccessibilityProviding
    private let skyLight: SkyLightWindowFocus?

    /// - Parameter skyLight: Exact-window focus (SPI); nil keeps the public path only.
    init(accessibilityService: AccessibilityProviding,
         skyLight: SkyLightWindowFocus? = SkyLightWindowFocus.makeIfAvailable()) {
        self.accessibilityService = accessibilityService
        self.skyLight = skyLight
    }

    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> Bool {
        skyLight?.focus(windowID: windowID, pid: pid) ?? false
    }

    func isRunning(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
    }

    func unhide(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.unhide() ?? false
    }

    func activate(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activate() ?? false
    }

    func element(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        accessibilityService.axWindows(for: pid).first { accessibilityService.windowID(for: $0) == windowID }
    }

    func isMinimized(_ element: AXUIElement) -> Bool {
        accessibilityService.isMinimized(element)
    }

    func unminimize(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, false as CFTypeRef) == .success
    }

    func raise(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, true as CFTypeRef)
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }
}
