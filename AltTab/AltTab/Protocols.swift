import Cocoa
import ApplicationServices
import ScreenCaptureKit

/// Runs a unit of work somewhere (a queue in the app, inline or held in tests).
typealias WorkExecutor = (@escaping () -> Void) -> Void

// MARK: - Accessibility

/// Access to the Accessibility (AX) API, behind a protocol so tests can fake windows and failures.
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
    /// The CGWindowID of an AX window (private SPI); nil if it cannot be resolved.
    func windowID(for element: AXUIElement) -> CGWindowID?
    /// The window's AX title; nil when missing or empty.
    func windowTitle(for element: AXUIElement) -> String?
    /// Whether the window is minimized; false if unknown.
    func isMinimized(_ element: AXUIElement) -> Bool
    /// Minimizes (`true`) or restores (`false`) the window.
    func setMinimized(_ element: AXUIElement, value: Bool)
    /// Raises the window above its app's other windows.
    func raiseWindow(_ element: AXUIElement)
    /// Makes the window its app's main window.
    func setMainWindow(_ element: AXUIElement)
}

extension AccessibilityProviding {
    /// All AX windows of the app; `[]` on failure.
    func axWindows(for pid: pid_t) -> [AXUIElement] {
        axWindowsIfAvailable(for: pid) ?? []
    }
}

// MARK: - Window Enumeration

/// Source of the windows the switcher lists. Split so the slow, AX-bound part can run off main.
protocol WindowEnumerating: AnyObject {
    /// Collects switchable windows (CGWindowList + AX). Safe to call off main; no MRU access.
    func collectWindows() -> [WindowInfo]
    /// Prunes MRU state and sorts by it. Main thread (MRUTracker is main-thread state).
    func orderedByMRU(_ windows: [WindowInfo]) -> [WindowInfo]
}

extension WindowEnumerating {
    /// Collect and order in one call (main thread).
    func enumerateWindows() -> [WindowInfo] {
        orderedByMRU(collectWindows())
    }
}

// MARK: - Thumbnail Caching

/// Thumbnail cache keyed by window ID. Implementations must be thread-safe: captures finish on
/// background threads while the main thread reads.
protocol ThumbnailCaching: AnyObject {
    /// The cached image, nil if none.
    func thumbnail(for windowID: CGWindowID) -> NSImage?
    /// Stores one image unconditionally.
    func store(thumbnail: NSImage, for windowID: CGWindowID)
    /// Removes every entry.
    func clearAll()
    /// Starts a capture generation: evicts every entry not in `windowIDs` (closed windows)
    /// and invalidates every earlier generation. Atomic.
    func beginGeneration(keeping windowIDs: Set<CGWindowID>) -> UInt64
    /// Stores `images` only if `generation` is still the newest; atomic with the check.
    @discardableResult
    func store(_ images: [CGWindowID: NSImage], generation: UInt64) -> Bool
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
}

// MARK: - MRU Tracking

/// Most-recently-used window order. Main-thread only.
protocol MRUTracking: AnyObject {
    /// Marks the window as most recently used.
    func promoteToFront(windowID: CGWindowID)
    /// All known IDs, most recent first.
    func orderedIDs() -> [CGWindowID]
    /// Forgets IDs not in `validIDs` and appends unknown ones at the back.
    func prune(validIDs: Set<CGWindowID>)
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
