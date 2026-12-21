import Cocoa
import ApplicationServices
import ScreenCaptureKit

// MARK: - Accessibility

protocol AccessibilityProviding: AnyObject {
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
    /// Evicts every entry whose window ID is not in `windowIDs` (closed windows).
    func removeAll(except windowIDs: Set<CGWindowID>)
}

// MARK: - Thumbnail Capturing

/// Captures window images (ScreenCaptureKit in the app, a stub in tests).
protocol WindowSnapshotting: AnyObject {
    /// Images for the given windows; windows that cannot be captured are absent.
    func snapshots(of windowIDs: [CGWindowID]) async -> [CGWindowID: NSImage]
}

protocol ThumbnailCapturing: AnyObject {
    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void)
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
