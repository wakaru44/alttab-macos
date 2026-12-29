import Cocoa
import ApplicationServices
import ScreenCaptureKit

/// Runs a unit of work somewhere (a queue in the app, inline or held in tests).
typealias WorkExecutor = (@escaping () -> Void) -> Void

// MARK: - Accessibility

/// Read access to the Accessibility (AX) API, behind a protocol so tests can fake windows and failures.
/// Writes (raise, unminimize) belong to the switch module's `WindowControlling` seam.
/// Every call may block for up to the AX messaging timeout when the target app is hung; call from a
/// background or worker queue where possible. Failures are silent: empty arrays, nil, or `false`.
protocol AccessibilityProviding: AnyObject {
    /// Applies the AX messaging timeout if it is not applied yet (fails until Accessibility is granted).
    func applyMessagingTimeoutIfNeeded()
    /// All AX windows of the app with this PID; nil when AX cannot answer (hung app, not trusted),
    /// `[]` when the app has no windows. Lets reconciliation tell "no windows" from "no answer".
    func axWindowsIfAvailable(for pid: pid_t) -> [AXUIElement]?
    /// The app's focused window, nil if none or on failure.
    func focusedWindow(for pid: pid_t) -> AXUIElement?
    /// Whether this macOS can map an AX element to its CGWindowID at all (`WindowIDLookup`).
    var canIdentifyWindows: Bool { get }
    /// The CGWindowID of an AX window (private SPI); nil if it cannot be resolved.
    func windowID(for element: AXUIElement) -> CGWindowID?
    /// The element itself when its role is a window, else the window it says it is in; nil when neither answers.
    /// Needed because a child element (a web area, say) also resolves to its window's ID.
    func windowElement(for element: AXUIElement) -> AXUIElement?
    /// The window's AX title; nil when missing or empty.
    func windowTitle(for element: AXUIElement) -> String?
    /// Whether the window is minimized; false if unknown.
    func isMinimized(_ element: AXUIElement) -> Bool
}

extension AccessibilityProviding {
    /// All AX windows of the app; `[]` on failure.
    func axWindows(for pid: pid_t) -> [AXUIElement] {
        axWindowsIfAvailable(for: pid) ?? []
    }
}

// MARK: - Thumbnail Capturing

/// Captures window images (ScreenCaptureKit in the app, a stub in tests).
protocol WindowSnapshotting: AnyObject {
    /// Images for the given windows; windows that cannot be captured are absent.
    func snapshots(of windowIDs: [CGWindowID]) async -> [CGWindowID: NSImage]
}

/// Produces thumbnails for a window list: cached ones at once, fresh ones later.
protocol ThumbnailCapturing: AnyObject {
    /// Delivers cached thumbnails synchronously, then fresh ones later on any thread.
    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void)
    /// Stops the background capture of the current session (switcher closed or superseded).
    func cancelCapture()
    /// Evicts windows the store reported dead; late captures may not write them back.
    func forget(windowIDs: Set<CGWindowID>)
}

// MARK: - Window Tracking (Observer lifecycle)

/// Keeps the window store current from system notifications and scans.
protocol WindowTrackingService: AnyObject {
    /// Starts observing. Idempotent.
    func startTracking()
    /// Stops observing and releases every observer.
    func stopTracking()
    /// Re-arms AX observers that could not register before the Accessibility grant.
    func accessibilityGranted()
    /// Drops windows that no longer exist (CG liveness only; called when the switcher opens).
    func refreshLiveness()
}
