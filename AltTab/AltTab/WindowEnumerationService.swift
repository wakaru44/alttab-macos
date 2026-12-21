import Cocoa
import ApplicationServices

/// Lists the windows the switcher offers. Split in two so the slow part can run off main:
/// `collectWindows()` touches only CGWindowList and AX (no shared state); `orderedByMRU(_:)` touches the
/// main-thread-only MRU. Sources: on-screen windows from CGWindowList plus minimized ones from AX.
final class WindowEnumerationService: WindowEnumerating {

    private let accessibilityService: AccessibilityProviding
    private let mruTracker: MRUTracking
    // Our own windows (switcher panel, settings) are filtered by PID, never by name: names can collide.
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    /// - Parameters:
    ///   - accessibilityService: AX access for minimized windows and title fallback.
    ///   - mruTracker: Order used by `orderedByMRU(_:)`.
    init(accessibilityService: AccessibilityProviding, mruTracker: MRUTracking) {
        self.accessibilityService = accessibilityService
        self.mruTracker = mruTracker
    }

    /// Collects every switchable window, unordered. Safe off main; AX calls are bounded by the global AX timeout.
    func collectWindows() -> [WindowInfo] {
        var windows: [WindowInfo] = []
        var seenIDs = Set<CGWindowID>()

        // `.optionOnScreenOnly` is why windows on other Spaces, fullscreen apps and hidden apps are missing (R8).
        // 1. On-screen windows from CGWindowList
        // 1. On-screen windows from CGWindowList
        if let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] {
            for info in infoList {
                guard let window = parseWindowInfo(info, isMinimized: false) else { continue }
                guard !seenIDs.contains(window.windowID) else { continue }
                seenIDs.insert(window.windowID)
                windows.append(window)
            }
        }

        // Minimized windows are not "on screen", so CGWindowList cannot see them: ask AX instead.
        // 2. Minimized windows via AXUIElement
        // 2. Minimized windows via AXUIElement
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular
        }
        for app in runningApps {
            let axWindows = accessibilityService.axWindows(for: app.processIdentifier)
            for axWindow in axWindows {
                guard accessibilityService.isMinimized(axWindow) else { continue }
                guard let windowID = accessibilityService.windowID(for: axWindow),
                      !seenIDs.contains(windowID) else { continue }
                seenIDs.insert(windowID)

                let title = accessibilityService.windowTitle(for: axWindow) ?? ""
                windows.append(WindowInfo(
                    windowID: windowID,
                    ownerPID: app.processIdentifier,
                    ownerName: app.localizedName ?? "Unknown",
                    windowTitle: title,
                    bounds: .zero,
                    isMinimized: true,
                    thumbnail: nil
                ))
            }
        }

        // 3. Remove own windows (PID-only check, no fragile string matching)
        return Self.removingWindows(ownedBy: selfPID, from: windows)
    }

    /// 4. Sort by MRU (visible before minimized), pruning MRU to the windows that still exist.
    /// Main thread only: the MRU is unsynchronised state.
    func orderedByMRU(_ windows: [WindowInfo]) -> [WindowInfo] {
        mruTracker.prune(validIDs: Set(windows.map { $0.windowID }))
        return Self.sortedByMRU(windows, mruOrder: mruTracker.orderedIDs())
    }

    // MARK: - Pure helpers (internal for tests)

    /// Drops every window owned by `pid` (PID-only check, no string matching).
    static func removingWindows(ownedBy pid: pid_t, from windows: [WindowInfo]) -> [WindowInfo] {
        windows.filter { $0.ownerPID != pid }
    }

    /// Visible windows first, then minimized; within each group by MRU position.
    static func sortedByMRU(_ windows: [WindowInfo], mruOrder: [CGWindowID]) -> [WindowInfo] {
        windows.sorted { lhs, rhs in
            if lhs.isMinimized != rhs.isMinimized { return !lhs.isMinimized }
            let idxA = mruOrder.firstIndex(of: lhs.windowID) ?? Int.max
            let idxB = mruOrder.firstIndex(of: rhs.windowID) ?? Int.max
            return idxA < idxB
        }
    }

    // MARK: - Private

    /// Turns one CGWindowList entry into a `WindowInfo`, or nil if it is not a normal user window.
    private func parseWindowInfo(_ info: [String: Any], isMinimized: Bool) -> WindowInfo? {
        guard let windowID = info[kCGWindowNumber as String] as? CGWindowID,
              let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
              let ownerName = info[kCGWindowOwnerName as String] as? String else {
            return nil
        }

        // Rejects are logged (WindowEnum: Filtered ...) because over-filtering was a past bug (68 % dropped).
        // Layer 0 = normal windows. Filter non-zero layers (system chrome, menubar, dock, etc.)
        guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else {
            let layerVal = info[kCGWindowLayer as String] as? Int ?? -1
            NSLog("WindowEnum: Filtered windowID=\(windowID) owner=\(ownerName) reason=layer(\(layerVal))")
            return nil
        }

        guard let boundsDict = info[kCGWindowBounds as String] as? [String: CGFloat],
              let posX = boundsDict["X"], let posY = boundsDict["Y"],
              let width = boundsDict["Width"], let height = boundsDict["Height"],
              width > 0, height > 0 else {
            NSLog("WindowEnum: Filtered windowID=\(windowID) owner=\(ownerName) reason=bounds")
            return nil
        }

        // Without Screen Recording the window name is stripped; AX titles need only Accessibility, so fall back.
        var title = info[kCGWindowName as String] as? String ?? ""
        if title.isEmpty {
            title = axWindowTitle(for: windowID, pid: ownerPID)
        }

        return WindowInfo(
            windowID: windowID, ownerPID: ownerPID, ownerName: ownerName,
            windowTitle: title, bounds: CGRect(x: posX, y: posY, width: width, height: height),
            isMinimized: isMinimized, thumbnail: nil
        )
    }

    /// Looks the window up through AX by its ID and returns its title (empty if not found).
    private func axWindowTitle(for targetID: CGWindowID, pid: pid_t) -> String {
        for axWindow in accessibilityService.axWindows(for: pid) {
            guard let wid = accessibilityService.windowID(for: axWindow),
                  wid == targetID else { continue }
            return accessibilityService.windowTitle(for: axWindow) ?? ""
        }
        return ""
    }
}
