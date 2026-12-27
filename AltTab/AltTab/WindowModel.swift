import Cocoa
import ApplicationServices

// MARK: - WindowInfo

/// One window as the switcher sees it. A value type: thumbnails are applied by copying with a new image.
struct WindowInfo {
    /// CoreGraphics window ID; the key for the window store, thumbnails and AX matching.
    let windowID: CGWindowID
    /// Process ID of the owning app.
    let ownerPID: pid_t
    /// Localized name of the owning app.
    let ownerName: String
    /// Window title; may be empty (some windows have none, or Screen Recording hides it and AX has none).
    let windowTitle: String
    /// Frame in screen coordinates; `.zero` for minimized windows listed through AX.
    let bounds: CGRect
    /// Where the window is (current Space, minimized, hidden app, elsewhere). Drives ordering and activation.
    var placement: Placement = .onCurrentSpace
    /// AX element cached by the window store (confirmed windows); valid across Spaces. nil for CG-only candidates.
    var axElement: AXUIElement?
    /// Latest captured image, nil until captured (or for minimized windows); the cell falls back to the app icon.
    var thumbnail: NSImage?
    /// Icon to use instead of the running app's. Only the screenshot test sets it (fake windows have no process).
    var iconOverride: NSImage?

    /// True when the window is in the Dock.
    var isMinimized: Bool { placement == .minimized }

    /// Icon of the owning app, looked up on every access (cheap, but not cached; see ARCH-REVIEW P4).
    var appIcon: NSImage {
        iconOverride
            ?? NSRunningApplication(processIdentifier: ownerPID)?.icon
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
