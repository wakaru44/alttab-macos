import Cocoa
import ApplicationServices
import ScreenCaptureKit

/// Runs a unit of work somewhere (a queue in the app, inline or held in tests).
typealias WorkExecutor = (@escaping () -> Void) -> Void

// MARK: - Accessibility

protocol AccessibilityProviding: AnyObject {
    /// Applies the AX messaging timeout if it is not applied yet (fails until Accessibility is granted).
    func applyMessagingTimeoutIfNeeded()
    func axWindows(for pid: pid_t) -> [AXUIElement]
    func focusedWindow(for pid: pid_t) -> AXUIElement?
    func windowID(for element: AXUIElement) -> CGWindowID?
    func windowTitle(for element: AXUIElement) -> String?
    func isMinimized(_ element: AXUIElement) -> Bool
    func setMinimized(_ element: AXUIElement, value: Bool)
    func raiseWindow(_ element: AXUIElement)
    func setMainWindow(_ element: AXUIElement)
}

// MARK: - Window Enumeration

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

protocol ThumbnailCaching: AnyObject {
    func thumbnail(for windowID: CGWindowID) -> NSImage?
    func store(thumbnail: NSImage, for windowID: CGWindowID)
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

protocol ThumbnailCapturing: AnyObject {
    /// Delivers cached thumbnails synchronously, then fresh ones later on any thread.
    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void)
    /// Stops the background capture of the current session (switcher closed or superseded).
    func cancelCapture()
}

// MARK: - MRU Tracking

protocol MRUTracking: AnyObject {
    func promoteToFront(windowID: CGWindowID)
    func orderedIDs() -> [CGWindowID]
    func prune(validIDs: Set<CGWindowID>)
}

// MARK: - Window Tracking (Observer lifecycle)

protocol WindowTrackingService: AnyObject {
    func startTracking()
    func stopTracking()
    /// Re-arms AX observers that could not register before the Accessibility grant.
    func accessibilityGranted()
}
