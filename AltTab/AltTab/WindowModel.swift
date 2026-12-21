import Cocoa
import ApplicationServices

// MARK: - WindowInfo

/// One window as the switcher sees it. A value type: thumbnails are applied by copying with a new image.
struct WindowInfo {
    /// CoreGraphics window ID; the key for MRU, thumbnails and AX matching.
    let windowID: CGWindowID
    /// Process ID of the owning app.
    let ownerPID: pid_t
    /// Localized name of the owning app.
    let ownerName: String
    /// Window title; may be empty (some windows have none, or Screen Recording hides it and AX has none).
    let windowTitle: String
    /// Frame in screen coordinates; `.zero` for minimized windows listed through AX.
    let bounds: CGRect
    /// True for windows found through AX that are minimized (they are not in the on-screen list).
    let isMinimized: Bool
    /// Latest captured image, nil until captured (or for minimized windows); the cell falls back to the app icon.
    var thumbnail: NSImage?

    /// Icon of the owning app, looked up on every access (cheap, but not cached; see ARCH-REVIEW P4).
    var appIcon: NSImage {
        NSRunningApplication(processIdentifier: ownerPID)?.icon
            ?? NSImage(named: NSImage.applicationIconName) ?? NSImage()
    }
}

// MARK: - Private SPI

/// Private ApplicationServices symbol that maps an `AXUIElement` window to its `CGWindowID`.
/// Declared by hand because there is no public API for this mapping; it is what lets AX windows (minimized,
/// titles, raise) be joined with CGWindowList windows. Undocumented, so it could change in a macOS release.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(
    _ element: AXUIElement,
    _ windowID: UnsafeMutablePointer<CGWindowID>
) -> AXError
