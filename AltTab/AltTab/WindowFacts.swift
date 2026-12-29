import Cocoa
import ApplicationServices

// MARK: - Facts

// Facts are what the system says at one moment. They are gathered on the tracker worker (AX IPC, CG calls)
// and applied to the `WindowTree` on main. Plain values: no behaviour, safe to pass across threads.

/// Monotonic acquisition stamps (07-12). Every fact is stamped when it is read from the system, so the reducer can
/// tell newer evidence from older: absence in a sample removes only windows whose last positive evidence is older
/// than that sample, and results acquired before an app quit or a window was destroyed cannot resurrect it.
/// One clock per process by default (`shared`); replay injects its own so stamps follow recorded order (08-01).
/// `@unchecked Sendable`: its only state is behind `lock` (08-05).
final class EvidenceClock: @unchecked Sendable {
    /// The process clock: every fact and store event uses it unless a store or replay injects another.
    static let shared = EvidenceClock()

    private var value: UInt64
    private let lock = NSLock()

    /// - Parameter value: the last stamp handed out (a replay starts from its checkpoint's value).
    init(startingAt value: UInt64 = 0) {
        self.value = value
    }

    /// The next stamp of this clock; strictly increasing across threads.
    func tick() -> UInt64 {
        lock.withLock {
            value += 1
            return value
        }
    }

    /// The last stamp handed out (checkpoints).
    var current: UInt64 { lock.withLock { value } }

    /// The next stamp of the shared clock.
    static func next() -> UInt64 { shared.tick() }
}

/// One running regular app.
struct AppFact: Equatable {
    let pid: pid_t
    let name: String
    let isHidden: Bool
    /// When it was read (`EvidenceClock`).
    var stamp: UInt64 = EvidenceClock.next()

    static func == (lhs: AppFact, rhs: AppFact) -> Bool {
        lhs.pid == rhs.pid && lhs.name == rhs.name && lhs.isHidden == rhs.isHidden
    }
}

/// One window as its app lists it through AX (`kAXWindowsAttribute` or a notification element).
/// AX lists real windows only, but only on the current Space (plus minimized ones).
struct AXWindowFact {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    let isMinimized: Bool
    let element: AXUIElement
    /// Whether `element` is a window: true from window lists, focus answers and a checked notification element;
    /// false when a notification's element is not a window and names none; nil in traces older than 08-09.
    var isWindow: Bool? = true
    /// When it was read (`EvidenceClock`).
    var stamp: UInt64 = EvidenceClock.next()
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

/// Which Spaces are visible and which Spaces hold each window, sampled together (07-12). Placement comes from this
/// (upstream `Windows.isShowing`: a window shows when one of its Spaces is visible); CG's on-screen bit is only the
/// fallback for windows whose membership is unknown.
struct SpaceSnapshot: Equatable {
    /// The current Space of every display.
    let visible: Set<UInt64>
    /// Window → the Spaces holding it. Windows absent here have unknown membership.
    let membership: [CGWindowID: [UInt64]]
    /// Taken before the system was asked (`EvidenceClock`): a scan and a liveness pass can deliver out of order.
    var stamp: UInt64 = EvidenceClock.next()

    static func == (lhs: SpaceSnapshot, rhs: SpaceSnapshot) -> Bool {
        lhs.visible == rhs.visible && lhs.membership == rhs.membership
    }

    /// true/false when the window's membership is known, nil otherwise.
    func isVisible(_ id: CGWindowID) -> Bool? {
        guard let spaces = membership[id], !spaces.isEmpty else { return nil }
        return !visible.isDisjoint(with: spaces)
    }
}

/// One CGWindowList sample: when it was taken, every window ID it returned (rows whose metadata does not parse
/// still count as alive), and the parsed rows.
struct CGSample {
    let stamp: UInt64
    let ids: Set<CGWindowID>
    let rows: [CGWindowFact]
}

/// A reconciliation input: some or all apps, and the whole CG window list (front to back).
struct SystemScan {
    let apps: [AppScan]
    /// Parsed rows (metadata for admission, bounds, titles).
    let cgWindows: [CGWindowFact]
    /// True when `apps` holds every running regular app: apps absent from it have quit.
    let isFull: Bool
    /// Every window ID of the CG sample, parsed or not: the liveness evidence (07-12).
    let cgIDs: Set<CGWindowID>
    /// When the CG sample was taken (before the AX sweep of the same scan).
    let cgStamp: UInt64
    /// Space visibility and membership, when available.
    let spaces: SpaceSnapshot?

    init(apps: [AppScan], cgWindows: [CGWindowFact], isFull: Bool, cgIDs: Set<CGWindowID>? = nil,
         cgStamp: UInt64 = EvidenceClock.next(), spaces: SpaceSnapshot? = nil) {
        self.apps = apps
        self.cgWindows = cgWindows
        self.isFull = isFull
        self.cgIDs = cgIDs ?? Set(cgWindows.map { $0.id })
        self.cgStamp = cgStamp
        self.spaces = spaces
    }
}

// MARK: - Provider

/// Gathers facts. Every call may do IPC (AX) or a window-server round trip (CG): call on the tracker worker.
protocol WindowFactsProviding: AnyObject {
    /// Running regular apps, AltTab excluded.
    func runningApps() -> [AppFact]
    /// The app with this PID if it is a running regular app.
    func app(pid: pid_t) -> AppFact?
    /// The whole CG window list, front to back, stamped before the call; nil when the window server did not answer.
    func cgSample() -> CGSample?
    /// IDs of every window the window server has (liveness only), stamped; nil on failure or an empty answer.
    func liveWindowIDs() -> (ids: Set<CGWindowID>, stamp: UInt64)?
    /// Space visibility and per-window membership (SkyLight); nil when unavailable.
    func spaceSnapshot() -> SpaceSnapshot?
    /// The app's AX windows; nil when AX fails.
    func axWindows(of app: AppFact) -> [AXWindowFact]?
    /// Facts of the window a notification's element belongs to: the element itself, else the window it names
    /// (`isWindow` false when it names none); nil when no window ID can be resolved.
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
        guard let sample = cgSample(), !sample.ids.isEmpty else { return nil }
        let rows = sample.rows
        let spaces = spaceSnapshot()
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
        return SystemScan(apps: scans, cgWindows: rows, isFull: pids == nil, cgIDs: sample.ids,
                          cgStamp: sample.stamp, spaces: spaces)
    }
}

/// Real facts: NSWorkspace for apps, CGWindowList without `.optionOnScreenOnly` for liveness and bounds,
/// AX for membership, titles and minimized state.
final class SystemWindowFacts: WindowFactsProviding {

    private let accessibilityService: AccessibilityProviding
    private let discovery: RemoteTokenWindowDiscovery?
    private let spaces: SpacesProbe?
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    /// - Parameters:
    ///   - accessibilityService: AX access (timeout applied before each app scan).
    ///   - discovery: Deep discovery through remote tokens (SPI); nil keeps public behaviour.
    init(accessibilityService: AccessibilityProviding,
         discovery: RemoteTokenWindowDiscovery? = RemoteTokenWindowDiscovery.makeIfAvailable(),
         spaces: SpacesProbe? = SpacesProbe.makeIfAvailable()) {
        self.accessibilityService = accessibilityService
        self.discovery = discovery
        self.spaces = spaces
    }

    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact] {
        guard let discovery = discovery else { return [] }
        var seen = excluding
        return discovery.windowElements(pid: app.pid).compactMap { element -> AXWindowFact? in
            guard let fact = windowFact(element, pid: app.pid), seen.insert(fact.id).inserted else { return nil }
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

    func cgSample() -> CGSample? {
        // Stamped before the call: anything learned after this stamp is newer than the sample.
        let stamp = EvidenceClock.next()
        // No `.optionOnScreenOnly`: that option is what hid other Spaces, hidden apps and fullscreen windows.
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        return Self.sample(rows, stamp: stamp)
    }

    func liveWindowIDs() -> (ids: Set<CGWindowID>, stamp: UInt64)? {
        let stamp = EvidenceClock.next()
        // `CGWindowListCreate` would be cheaper, but its array holds raw IDs, not CFNumbers, which Swift cannot
        // bridge safely; reading only kCGWindowNumber from the info list costs one window-server round trip.
        guard let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        let ids = Self.sample(rows, stamp: stamp).ids
        return ids.isEmpty ? nil : (ids, stamp)
    }

    func spaceSnapshot() -> SpaceSnapshot? {
        spaces?.snapshot()
    }

    /// Raw IDs from every row with a window number, parsed rows where the metadata parses. Pure (tests).
    static func sample(_ rows: [[String: Any]], stamp: UInt64) -> CGSample {
        CGSample(stamp: stamp, ids: Set(rows.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }),
                 rows: rows.compactMap(parse))
    }

    func axWindows(of app: AppFact) -> [AXWindowFact]? {
        // Without window IDs an AX list proves nothing: no answer, so CG alone lists the windows (08-10).
        guard accessibilityService.canIdentifyWindows else { return nil }
        accessibilityService.applyMessagingTimeoutIfNeeded()
        guard let elements = accessibilityService.axWindowsIfAvailable(for: app.pid) else { return nil }
        return elements.compactMap { windowFact($0, pid: app.pid) }
    }

    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? {
        guard let window = accessibilityService.windowElement(for: element) else {
            return windowFact(element, pid: pid, isWindow: false)
        }
        return windowFact(window, pid: pid)
    }

    private func windowFact(_ element: AXUIElement, pid: pid_t, isWindow: Bool = true) -> AXWindowFact? {
        guard let id = accessibilityService.windowID(for: element) else { return nil }
        return AXWindowFact(id: id, pid: pid,
                            title: accessibilityService.windowTitle(for: element) ?? "",
                            isMinimized: accessibilityService.isMinimized(element),
                            element: element, isWindow: isWindow)
    }

    func focusedWindow(of pid: pid_t) -> AXWindowFact? {
        accessibilityService.focusedWindow(for: pid).flatMap { windowFact($0, pid: pid) }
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
