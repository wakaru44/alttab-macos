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
    /// Fronts exactly this window by ID, switching Space (fullscreen included). SPI (SkyLight).
    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt
    /// The element's current CGWindowID (a window re-created by a fullscreen transition gets a new one).
    func windowID(of element: AXUIElement) -> CGWindowID?
    /// The frontmost app and its focused window, for the switch log.
    func frontmostDescription() -> String
}

/// Result of the SkyLight step.
enum FocusAttempt: Equatable {
    /// Symbols missing or the process has no PSN: the public path runs instead.
    case unavailable
    /// The SkyLight sequence ran; `detail` holds its result codes (they do not gate the switch).
    case ran(detail: String)
}

/// Switches to one window. Synchronous, main thread.
protocol WindowSwitching: AnyObject {
    func switchTo(_ window: WindowInfo) -> SwitchOutcome
}

/// One switch for every placement (07-CONTEXT §9): unhide, unminimize, then front the exact window by ID through
/// SkyLight (switches Space, fullscreen included) and raise it; only when SkyLight is unavailable, the public
/// path: raise the exact window, activate its app (which switches Space), raise again. Reports what happened and
/// logs every step (07-08).
final class WindowSwitcher: WindowSwitching {

    private let control: WindowControlling
    private let log: (String) -> Void
    private let later: WorkExecutor

    /// - Parameters:
    ///   - control: App control and AX writes.
    ///   - log: Switch log (Debug builds append to `/tmp/alttab-events.log`).
    ///   - later: Runs the "what is frontmost now" check after the switch (main, 300 ms later by default).
    init(control: WindowControlling, log: @escaping (String) -> Void = DebugEventLog.append,
         later: @escaping WorkExecutor = { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: $0) }) {
        self.control = control
        self.log = log
        self.later = later
    }

    func switchTo(_ window: WindowInfo) -> SwitchOutcome {
        var steps: [String] = []
        let outcome = run(window, steps: &steps)
        let membership = window.axElement == nil ? "candidate" : "confirmed"
        log("switch \(window.windowID) \(window.ownerName) placement=\(window.placement) \(membership): "
            + "\(steps.joined(separator: ", ")) -> \(outcome)")
        #if DEBUG
        // AX query on main just for the log: Debug builds only.
        let control = self.control, log = self.log, id = window.windowID
        later { log("switch \(id) +300ms frontmost: \(control.frontmostDescription())") }
        #endif
        return outcome
    }

    /// The switch sequence, recording each step.
    private func run(_ window: WindowInfo, steps: inout [String]) -> SwitchOutcome {
        let pid = window.ownerPID
        guard control.isRunning(pid) else { return .failed(.appGone) }
        if window.placement == .appHidden { steps.append("unhide=\(control.unhide(pid))") }

        // The cached element works across Spaces; a CG-only candidate has none and is looked up (current Space).
        let cached = window.axElement
        let element = cached ?? control.element(for: window.windowID, pid: pid)
        steps.append("element=\(cached != nil ? "cached" : element != nil ? "lookup" : "none")")

        // Stale ID (07-08): entering or leaving fullscreen re-creates the window server window under a new ID while
        // the AX element stays. Focus what the element is now.
        var targetID = window.windowID
        if let element = element, let current = control.windowID(of: element), current != targetID {
            steps.append("id \(targetID)->\(current)")
            targetID = current
        }

        if let element = element {
            // A hidden app's window may also be minimized: hiding is an app fact, so ask AX.
            let minimized = window.placement == .minimized
                || (window.placement == .appHidden && control.isMinimized(element))
            if minimized {
                guard control.unminimize(element) else { return .failed(.unminimizeRefused) }
                steps.append("unminimize")
            }
        }

        // Exact window by ID, as alt-tab-macos does: SkyLight front + make-key, then AXRaise, and no app activation
        // (activation can front the app's other, non-fullscreen window). The only way into a fullscreen Space.
        if case .ran(let detail) = control.focusWindow(targetID, pid: pid) {
            steps.append("skylight \(detail)")
            if let element = element { steps.append("raise=\(control.raise(element))") }
            return .switched
        }
        steps.append("skylight unavailable")
        return publicPath(element: element, pid: pid, steps: &steps)
    }

    /// Without SkyLight. Raise first: the window becomes its app's front window, so activation switches to its
    /// Space. Cannot enter a fullscreen Space reliably (activation may front the app's other window).
    private func publicPath(element: AXUIElement?, pid: pid_t, steps: inout [String]) -> SwitchOutcome {
        guard let element = element else {
            return control.activate(pid) ? .appOnly : .failed(.activationRefused)
        }
        let raised = control.raise(element)
        steps.append("raise=\(raised)")
        guard control.activate(pid) else { return .failed(.activationRefused) }
        steps.append("activate")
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

    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        guard let detail = skyLight?.focus(windowID: windowID, pid: pid) else { return .unavailable }
        return .ran(detail: detail)
    }

    func windowID(of element: AXUIElement) -> CGWindowID? {
        accessibilityService.windowID(for: element)
    }

    func frontmostDescription() -> String {
        guard let app = NSWorkspace.shared.frontmostApplication else { return "none" }
        let focused = accessibilityService.focusedWindow(for: app.processIdentifier)
            .flatMap { accessibilityService.windowID(for: $0) }
        return "\(app.localizedName ?? "?") pid \(app.processIdentifier) window \(focused.map(String.init) ?? "none")"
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
