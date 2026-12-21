import Cocoa
import ApplicationServices

// MARK: - Domain types

/// How AltTab knows a window is a real window.
enum Membership {
    /// Listed by its app through AX at least once. The element stays valid when the window moves to another
    /// Space (where AX no longer lists it) and is what activation raises.
    case confirmed(AXUIElement)
    /// Only seen in CGWindowList (e.g. on another Space since before AltTab started); admitted by the candidate
    /// filter. Becomes confirmed when AX lists it.
    case candidate

    var element: AXUIElement? {
        if case .confirmed(let element) = self { return element }
        return nil
    }
}

/// Where a window is, as stored per window. App hiding is an app fact, not stored here (see `Placement`).
enum WindowState: Equatable {
    /// Visible on the current Space.
    case onCurrentSpace
    /// In the Dock.
    case minimized
    /// Not on screen and not minimized: another Space, a fullscreen Space, or an app that is hidden.
    case elsewhere
}

/// Where a window is, as consumers see it: the window's state combined with its app's hidden flag.
/// Presentation and activation switch on this; no combination of flags can contradict it.
enum Placement: Equatable {
    case onCurrentSpace
    case minimized
    /// The app is hidden (Cmd-H). Wins over the window state: activation must unhide first.
    case appHidden
    /// Another Space or a fullscreen Space.
    case elsewhere
}

/// One running regular app. Its windows are the `WindowNode`s whose `pid` is this app's: the only app → window
/// edge, so the tree cannot disagree with itself.
struct AppNode {
    let pid: pid_t
    var name: String
    var isHidden: Bool
}

/// One switchable window.
struct WindowNode {
    /// Identity: the CGWindowID, shared by CGWindowList, ScreenCaptureKit and AX, stable across Spaces.
    let id: CGWindowID
    /// The owning app; the single tree edge.
    let pid: pid_t
    var title: String
    var membership: Membership
    var state: WindowState
    /// Last known frame; `.zero` until CG reported one.
    var bounds: CGRect
}

/// Something that happened, as data. `WindowTree.apply(_:)` is the reducer; 07-CONTEXT §5 is its table.
enum WindowEvent {
    case appLaunched(AppFact)
    case appTerminated(pid_t)
    case appHidden(pid_t, Bool)
    /// The app's focused window changed, or the app was activated (its focused window).
    case focused(AXWindowFact)
    case windowCreated(AXWindowFact)
    /// Minimized, deminimized or retitled.
    case windowChanged(AXWindowFact)
    /// An AX element was destroyed; matched against cached elements with `CFEqual` (no IPC).
    case elementDestroyed(AXUIElement)
    /// A reconciliation scan (some or all apps). A scan with an empty CG list is ignored (failed CG call).
    case scanned(SystemScan)
    /// Liveness pass: the IDs CGWindowList still has. Every window not in it is dead. Empty = failed, ignored.
    case alive(Set<CGWindowID>)
    /// The user switched to this window through AltTab.
    case switchConfirmed(CGWindowID)
}

// MARK: - Tree

/// AltTab's own window model: apps, windows (each pointing at its app) and the recency order of windows across
/// all apps. A pure value changed only by `apply(_:)`; `WindowStore` owns one behind a lock.
struct WindowTree {

    /// CG-only windows smaller than this (either side) are not taken for real windows (07-CONTEXT §4).
    static let minimumCandidateSide: CGFloat = 100

    private(set) var apps: [pid_t: AppNode] = [:]
    private(set) var windows: [CGWindowID: WindowNode] = [:]
    /// Window IDs, most recently focused first, across all apps.
    private(set) var recency: [CGWindowID] = []
    /// AltTab's own PID: never enters the tree.
    let excludedPID: pid_t

    /// - Parameter excludedPID: the PID whose windows are never tracked (AltTab itself in the app).
    init(excludedPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.excludedPID = excludedPID
    }

    // MARK: Reducer

    /// Applies one event. Returns the PID of an app whose windows should be rescanned (a destroyed element: the
    /// tracker follows up with a scan of that app), else nil.
    @discardableResult
    mutating func apply(_ event: WindowEvent) -> pid_t? {
        switch event {
        case .appLaunched(let app):
            addApp(app)
        case .appTerminated(let pid):
            removeApp(pid: pid)
        case .appHidden(let pid, let hidden):
            apps[pid]?.isHidden = hidden
        case .focused(let fact):
            upsert(fact)
            moveToFront(fact.id)
        case .windowCreated(let fact), .windowChanged(let fact):
            upsert(fact)
        case .elementDestroyed(let element):
            return removeWindow(matching: element)
        case .scanned(let scan):
            reconcile(scan)
        case .alive(let ids):
            keepOnly(alive: ids)
        case .switchConfirmed(let id):
            moveToFront(id)
        }
        return nil
    }

    // MARK: Reads

    /// The app's window IDs, most recent first (derived: the tree stores only window → app).
    func children(of pid: pid_t) -> [CGWindowID] {
        recency.filter { windows[$0]?.pid == pid }
    }

    /// The window's placement: its state, unless its app is hidden.
    func placement(of id: CGWindowID) -> Placement? {
        guard let node = windows[id], let app = apps[node.pid] else { return nil }
        if app.isHidden { return .appHidden }
        switch node.state {
        case .onCurrentSpace: return .onCurrentSpace
        case .minimized: return .minimized
        case .elsewhere: return .elsewhere
        }
    }

    /// Windows for the switcher: recency order, minimized ones after the others.
    func orderedWindows() -> [WindowInfo] {
        let infos = recency.compactMap { id -> WindowInfo? in
            guard let node = windows[id], let app = apps[node.pid], let placement = placement(of: id) else {
                return nil
            }
            return WindowInfo(windowID: node.id, ownerPID: node.pid, ownerName: app.name,
                              windowTitle: node.title, bounds: node.bounds, placement: placement,
                              axElement: node.membership.element)
        }
        return infos.filter { $0.placement != .minimized } + infos.filter { $0.placement == .minimized }
    }

    /// Broken invariants (I1-I2 of 07-CONTEXT §10); empty when the tree is consistent.
    func violations() -> [String] {
        var found: [String] = []
        if recency.count != Set(recency).count { found.append("I1: duplicate id in recency") }
        if Set(recency) != Set(windows.keys) { found.append("I1: recency and windows differ") }
        for (id, node) in windows where apps[node.pid] == nil { found.append("I1: window \(id) has no app") }
        if apps[excludedPID] != nil { found.append("I2: excluded pid tracked") }
        return found
    }

    // MARK: Mutations (private: only events change the tree)

    private mutating func addApp(_ fact: AppFact) {
        guard fact.pid != excludedPID else { return }
        apps[fact.pid] = AppNode(pid: fact.pid, name: fact.name, isHidden: fact.isHidden)
    }

    private mutating func removeApp(pid: pid_t) {
        guard apps.removeValue(forKey: pid) != nil else { return }
        let gone = Set(windows.values.filter { $0.pid == pid }.map { $0.id })
        for id in gone { windows.removeValue(forKey: id) }
        recency.removeAll { gone.contains($0) }
    }

    /// Inserts or refreshes a window AX reported (confirmed). A new window goes to the back of the recency order.
    /// Ignored when its app is unknown (quit, or not a regular app) or the ID belongs to another app.
    private mutating func upsert(_ fact: AXWindowFact) {
        guard apps[fact.pid] != nil else { return }
        let state: WindowState = fact.isMinimized ? .minimized : .onCurrentSpace
        if var node = windows[fact.id] {
            guard node.pid == fact.pid else { return }
            node.title = fact.title
            node.membership = .confirmed(fact.element)
            // AX does not say which Space; keep `elsewhere` unless the minimized flag changed the answer.
            if fact.isMinimized || node.state == .minimized { node.state = state }
            windows[fact.id] = node
            return
        }
        windows[fact.id] = WindowNode(id: fact.id, pid: fact.pid, title: fact.title,
                                      membership: .confirmed(fact.element), state: state, bounds: .zero)
        recency.append(fact.id)
    }

    private mutating func moveToFront(_ id: CGWindowID) {
        guard windows[id] != nil else { return }
        recency.removeAll { $0 == id }
        recency.insert(id, at: 0)
    }

    private mutating func removeWindow(id: CGWindowID) {
        guard windows.removeValue(forKey: id) != nil else { return }
        recency.removeAll { $0 == id }
    }

    private mutating func removeWindow(matching element: AXUIElement) -> pid_t? {
        guard let node = windows.values.first(where: { $0.membership.element.map { CFEqual($0, element) } ?? false })
        else { return nil }
        removeWindow(id: node.id)
        return node.pid
    }

    // MARK: Reconciliation

    /// Liveness pass. An empty set is a failed call, never "everything died": ignored.
    private mutating func keepOnly(alive ids: Set<CGWindowID>) {
        guard !ids.isEmpty else { return }
        for id in windows.keys where !ids.contains(id) { removeWindow(id: id) }
    }

    /// Grooms the tree against a scan (07-CONTEXT §6). For each scanned app:
    /// 1. AX-listed windows are upserted (AX proves membership and liveness);
    /// 2. known windows AX does not list are kept while CG still has them. A confirmed window (AX vouched for it
    ///    once) dies only when CG no longer has it. A candidate that is on screen while AX answered without it is
    ///    not a window and is dropped;
    /// 3. CG-only windows never seen are added as candidates iff they pass the candidate filter;
    /// 4. when AX failed, known windows alive in CG are kept and candidates need not be off screen.
    /// A full scan also removes apps that are no longer running. Survivors keep their relative order; new
    /// windows are appended in CG z-order (front to back).
    ///
    /// Why confirmed windows ignore the on-screen flag (07-05): right after a Space switch, AX already lists only
    /// the new Space while CG can still report the windows of the Space just left as on screen. Dropping them
    /// then lost every window of the previous Space until the next scan.
    private mutating func reconcile(_ scan: SystemScan) {
        // An empty CG list means the window-server call failed (there are always windows): ignore the scan,
        // or it would drop every window AX cannot see right now (other Spaces, hidden apps).
        guard !scan.cgWindows.isEmpty else { return }
        let cgByID = Dictionary(scan.cgWindows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let zIndex = Dictionary(scan.cgWindows.enumerated().map { ($1.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        var added: [CGWindowID] = []

        if scan.isFull {
            let running = Set(scan.apps.map { $0.app.pid })
            for pid in apps.keys where !running.contains(pid) { removeApp(pid: pid) }
        }
        for appScan in scan.apps where appScan.app.pid != excludedPID {
            addApp(appScan.app)
            added += reconcile(appScan, cgByID: cgByID, cgWindows: scan.cgWindows,
                               namesAvailable: Self.namesAvailable(in: scan.cgWindows))
        }

        // Newly seen windows were appended in scan order; reorder just that tail by CG z-order.
        guard added.count > 1 else { return }
        let addedSet = Set(added)
        let tail = recency.filter { addedSet.contains($0) }
            .sorted { (zIndex[$0] ?? Int.max) < (zIndex[$1] ?? Int.max) }
        recency = recency.filter { !addedSet.contains($0) } + tail
    }

    /// Reconciles one app; returns the IDs it added.
    private mutating func reconcile(_ scan: AppScan, cgByID: [CGWindowID: CGWindowFact],
                                    cgWindows: [CGWindowFact], namesAvailable: Bool) -> [CGWindowID] {
        let pid = scan.app.pid
        let axAnswered = scan.axWindows != nil
        // AX also lists panels and palettes; a window the window server puts on another layer is not switchable.
        let axFacts = (scan.axWindows ?? []).filter { fact in
            fact.pid == pid && (cgByID[fact.id].map { $0.layer == 0 } ?? true)
        }
        let axIDs = Set(axFacts.map { $0.id })
        var added: [CGWindowID] = []

        for fact in axFacts {
            let isNew = windows[fact.id] == nil
            upsert(fact)
            if isNew, windows[fact.id] != nil { added.append(fact.id) }
        }

        dropUnlisted(of: pid, axIDs: axIDs, axAnswered: axAnswered, cgByID: cgByID)

        for row in cgWindows where row.pid == pid && windows[row.id] == nil && !axIDs.contains(row.id) {
            guard Self.candidateRejection(row, axAnswered: axAnswered, namesAvailable: namesAvailable) == nil
            else { continue }
            windows[row.id] = WindowNode(id: row.id, pid: pid, title: row.title, membership: .candidate,
                                         state: row.isOnScreen ? .onCurrentSpace : .elsewhere, bounds: row.bounds)
            recency.append(row.id)
            added.append(row.id)
        }

        // CG refreshes geometry and on-screen state of every surviving window; AX titles win over CG names.
        for id in children(of: pid) {
            guard let row = cgByID[id], var node = windows[id] else { continue }
            node.bounds = row.bounds
            if node.state != .minimized { node.state = row.isOnScreen ? .onCurrentSpace : .elsewhere }
            if node.title.isEmpty { node.title = row.title }
            windows[id] = node
        }
        return added
    }

    /// Rule 2 of `reconcile`: known windows AX does not list die when CG no longer has them; a never-confirmed
    /// candidate also dies when it is on screen while AX answered without it.
    private mutating func dropUnlisted(of pid: pid_t, axIDs: Set<CGWindowID>, axAnswered: Bool,
                                       cgByID: [CGWindowID: CGWindowFact]) {
        for id in children(of: pid) where !axIDs.contains(id) {
            guard let row = cgByID[id] else { removeWindow(id: id); continue }
            let isCandidate = windows[id]?.membership.element == nil
            if isCandidate && axAnswered && row.isOnScreen { removeWindow(id: id) }
        }
    }

    /// Why a CG row AltTab has never seen in AX is not taken for a real window, or nil when it is admitted
    /// (07-CONTEXT §4). `namesAvailable`: the scan carries window names (Screen Recording granted), so an untitled
    /// row is an app's helper surface (e.g. the 500×500 off-screen windows many apps keep), not a user window.
    static func candidateRejection(_ row: CGWindowFact, axAnswered: Bool, namesAvailable: Bool) -> String? {
        if row.layer != 0 { return "layer \(row.layer)" }
        if row.bounds.width < minimumCandidateSide || row.bounds.height < minimumCandidateSide { return "small" }
        if row.alpha <= 0 { return "transparent" }
        if axAnswered && row.isOnScreen { return "on screen but not an AX window" }
        if namesAvailable && row.title.isEmpty { return "untitled while names are available" }
        return nil
    }

    /// Whether CG returned window names at all (it strips them without Screen Recording).
    static func namesAvailable(in rows: [CGWindowFact]) -> Bool {
        rows.contains { !$0.title.isEmpty }
    }
}
