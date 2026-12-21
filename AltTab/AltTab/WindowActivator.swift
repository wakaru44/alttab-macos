import Cocoa
import ApplicationServices

/// Brings one window to the front: unminimize, activate its app, raise that exact window through AX.
/// Concrete on purpose (ARCH-REVIEW A1 is open): tests drive it with a mock `AccessibilityProviding`.
final class WindowActivator {

    private let accessibilityService: AccessibilityProviding

    /// - Parameter accessibilityService: AX access used to unminimize and raise the window.
    init(accessibilityService: AccessibilityProviding) {
        self.accessibilityService = accessibilityService
    }

    /// Switches to `window`. Does nothing if its owning app has gone.
    func activate(window: WindowInfo) {
        guard let app = NSRunningApplication(processIdentifier: window.ownerPID) else { return }

        // 1. Unminimize if needed
        // A minimized window cannot be raised, so it is unminimized before the app is activated.
        if window.isMinimized {
            unminimize(window: window)
        }

        // 2. Activate the owning application
        // `activate()` alone only fronts the app, not the chosen window; step 3 raises the right one.
        app.activate()

        // 3. Raise the specific window via AXUIElement
        raiseWindow(window: window)
    }

    // MARK: - Unminimize

    private func unminimize(window: WindowInfo) {
        let axWindows = accessibilityService.axWindows(for: window.ownerPID)

        for axWindow in axWindows {
            guard let wid = accessibilityService.windowID(for: axWindow),
                  wid == window.windowID else { continue }
            accessibilityService.setMinimized(axWindow, value: false)
            break
        }
    }

    // MARK: - Raise Window

    /// Matches the AX window by CGWindowID, then by title, then falls back to the app's first window.
    /// The ID match is exact; the fallbacks exist because AX and CGWindowList IDs cannot always be joined.
    private func raiseWindow(window: WindowInfo) {
        let axWindows = accessibilityService.axWindows(for: window.ownerPID)

        // Try to match by CGWindowID first
        for axWindow in axWindows {
            guard let wid = accessibilityService.windowID(for: axWindow),
                  wid == window.windowID else { continue }
            accessibilityService.raiseWindow(axWindow)
            accessibilityService.setMainWindow(axWindow)
            return
        }

        // Fallback: match by title
        for axWindow in axWindows {
            guard let title = accessibilityService.windowTitle(for: axWindow),
                  title == window.windowTitle, !title.isEmpty else { continue }
            accessibilityService.raiseWindow(axWindow)
            accessibilityService.setMainWindow(axWindow)
            return
        }

        // Last resort: better to raise the app's first window than to leave the user where they were.
        // Last resort: raise the first window
        if let firstWindow = axWindows.first {
            accessibilityService.raiseWindow(firstWindow)
            accessibilityService.setMainWindow(firstWindow)
        }
    }
}
