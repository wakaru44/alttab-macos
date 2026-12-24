import Cocoa
import ApplicationServices

// MARK: - Facts

// Facts are what the system says at one moment. They are gathered on the tracker worker (AX IPC, CG calls)
// and applied to the `WindowTree` on main. Plain values: no behaviour, safe to pass across threads.

/// One running regular app.
struct AppFact: Equatable {
    let pid: pid_t
    let name: String
    let isHidden: Bool
}

/// One window as its app lists it through AX (`kAXWindowsAttribute` or a notification element).
/// AX lists real windows only, but only on the current Space (plus minimized ones).
struct AXWindowFact {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let isMinimized: Bool
    let element: AXUIElement
}

/// One row of `CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements])`.
/// Sees every Space, hidden apps, minimized and fullscreen windows, plus non-window surfaces.
struct CGWindowFact: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let bounds: CGRect
    let isOnScreen: Bool
    let alpha: Double
    /// `kCGWindowName`; empty without Screen Recording.
    let title: String
}

/// One app's scan. `axWindows == nil` means AX could not answer (hung app, not trusted): AX gets no vote.
struct AppScan {
    let app: AppFact
    let axWindows: [AXWindowFact]?
}

/// A reconciliation input: some or all apps, and the whole CG window list (front to back).
struct SystemScan {
    let apps: [AppScan]
    let cgWindows: [CGWindowFact]
    /// True when `apps` holds every running regular app: apps absent from it have quit.
    let isFull: Bool
}

// MARK: - Provider

/// Gathers facts. Every call may do IPC (AX) or a window-server round trip (CG): call on the tracker worker.
protocol WindowFactsProviding: AnyObject {
    /// Running regular apps, AltTab excluded.
    func runningApps() -> [AppFact]
    /// The app with this PID if it is a running regular app.
    func app(pid: pid_t) -> AppFact?
    /// The whole CG window list, front to back; nil when the window server did not answer.
    func cgWindows() -> [CGWindowFact]?
    /// IDs of every window the window server has (liveness only); nil on failure.
    func liveWindowIDs() -> Set<CGWindowID>?
    /// The app's AX windows; nil when AX fails.
    func axWindows(of app: AppFact) -> [AXWindowFact]?
    /// Facts of one AX window element (from a notification); nil when its ID cannot be resolved.
    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact?
    /// The app's focused window; nil when it has none or AX fails.
    func focusedWindow(of pid: pid_t) -> AXWindowFact?
    /// Deep discovery (07-07, SPI): the app's windows AX does not list (other Spaces, fullscreen Spaces), minus
    /// `excluding`. `[]` when the SPI is unavailable. Expensive (bounded): only when CG shows unconfirmed rows.
    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact]
}

extension WindowFactsProviding {
    /// Scans the given apps (all running apps when `pids` is nil) and the CG list; nil when CG failed.
    /// `deep`: for apps with CG rows that look like windows (admission filter, on-screen rule aside) but that AX
    /// did not list and the store has not confirmed (`confirmed`), also run deep discovery, so windows on other
    /// Spaces get an element and a title without being visited.
    func scan(pids: [pid_t]? = nil, deep: Bool = false, confirmed: Set<CGWindowID> = []) -> SystemScan? {
        guard let rows = cgWindows(), !rows.isEmpty else { return nil }
        let namesAvailable = WindowTree.namesAvailable(in: rows)
        let apps = pids.map { $0.compactMap { app(pid: $0) } } ?? runningApps()
        let scans = apps.map { app -> AppScan in
            guard var listed = axWindows(of: app) else { return AppScan(app: app, axWindows: nil) }
            let known = confirmed.union(listed.map { $0.id })
            let unconfirmed = rows.contains { row in
                row.pid == app.pid && !known.contains(row.id)
                    && WindowTree.candidateRejection(row, axAnswered: false, namesAvailable: namesAvailable) == nil
            }
            if deep && unconfirmed { listed += discoverWindows(of: app, excluding: known) }
            return AppScan(app: app, axWindows: listed)
        }
        return SystemScan(apps: scans, cgWindows: rows, isFull: pids == nil)
    }
}

/// Real facts: NSWorkspace for apps, CGWindowList without `.optionOnScreenOnly` for liveness and bounds,
/// AX for membership, titles and minimized state.
final class SystemWindowFacts: WindowFactsProviding {

    private let accessibilityService: AccessibilityProviding
    private let discovery: RemoteTokenWindowDiscovery?
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    /// - Parameters:
    ///   - accessibilityService: AX access (timeout applied before each app scan).
    ///   - discovery: Deep discovery through remote tokens (SPI); nil keeps public behaviour.
    init(accessibilityService: AccessibilityProviding,
         discovery: RemoteTokenWindowDiscovery? = RemoteTokenWindowDiscovery.makeIfAvailable()) {
        self.accessibilityService = accessibilityService
        self.discovery = discovery
    }

    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact] {
        guard let discovery = discovery else { return [] }
        var seen = excluding
        return discovery.windowElements(pid: app.pid).compactMap { element -> AXWindowFact? in
            guard let fact = fact(for: element, pid: app.pid), seen.insert(fact.id).inserted else { return nil }
            return fact
        }
    }

    func runningApps() -> [AppFact] {
        NSWorkspace.shared.runningApplications.compactMap(appFact)
    }

    func app(pid: pid_t) -> AppFact? {
        NSRunningApplication(processIdentifier: pid).flatMap(appFact)
    }

    private func appFact(_ app: NSRunningApplication) -> AppFact? {
        guard app.activationPolicy == .regular, app.processIdentifier != selfPID, !app.isTerminated else {
            return nil
        }
        return AppFact(pid: app.processIdentifier, name: app.localizedName ?? "Unknown", isHidden: app.isHidden)
    }

    func cgWindows() -> [CGWindowFact]? {
        // No `.optionOnScreenOnly`: that option is what hid other Spaces, hidden apps and fullscreen windows.
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        return rows.compactMap(Self.parse)
    }

    func liveWindowIDs() -> Set<CGWindowID>? {
        // `CGWindowListCreate` would be cheaper, but its array holds raw IDs, not CFNumbers, which Swift cannot
        // bridge safely; reading only kCGWindowNumber from the info list costs one window-server round trip.
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]], !rows.isEmpty else { return nil }
        return Set(rows.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    func axWindows(of app: AppFact) -> [AXWindowFact]? {
        accessibilityService.applyMessagingTimeoutIfNeeded()
        guard let elements = accessibilityService.axWindowsIfAvailable(for: app.pid) else { return nil }
        return elements.compactMap { fact(for: $0, pid: app.pid) }
    }

    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? {
        guard let id = accessibilityService.windowID(for: element) else { return nil }
        return AXWindowFact(id: id, pid: pid,
                            title: accessibilityService.windowTitle(for: element) ?? "",
                            isMinimized: accessibilityService.isMinimized(element),
                            element: element)
    }

    func focusedWindow(of pid: pid_t) -> AXWindowFact? {
        accessibilityService.focusedWindow(for: pid).flatMap { fact(for: $0, pid: pid) }
    }

    /// Parses one CGWindowList row; nil when a required key is missing. Pure (tests).
    static func parse(_ row: [String: Any]) -> CGWindowFact? {
        guard let id = row[kCGWindowNumber as String] as? CGWindowID,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let layer = row[kCGWindowLayer as String] as? Int else { return nil }
        var bounds = CGRect.zero
        if let dict = row[kCGWindowBounds as String] as? NSDictionary,
           let rect = CGRect(dictionaryRepresentation: dict as CFDictionary) {
            bounds = rect
        }
        return CGWindowFact(
            id: id, pid: pid, layer: layer, bounds: bounds,
            isOnScreen: row[kCGWindowIsOnscreen as String] as? Bool ?? false,
            alpha: row[kCGWindowAlpha as String] as? Double ?? 1,
            title: row[kCGWindowName as String] as? String ?? ""
        )
    }
}
