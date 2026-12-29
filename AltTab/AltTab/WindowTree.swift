import Cocoa
import ApplicationServices

// MARK: - Tree

/// AltTab's own window model: apps, windows (each pointing at its app) and the recency order of windows across
/// all apps. A pure value changed only by `apply(_:)`; `WindowStore` owns one behind a lock.
struct WindowTree {

    private(set) var apps: [pid_t: AppNode] = [:]
    private(set) var windows: [CGWindowID: WindowNode] = [:]
    /// Window IDs, most recently focused first, across all apps.
    private(set) var recency: [CGWindowID] = []
    /// AltTab's own PID: never enters the tree.
    let excludedPID: pid_t
    /// Apps that quit, with the stamp of the event: older facts about them are ignored (07-12, no resurrection).
    private(set) var terminated: [pid_t: UInt64] = [:]
    /// Windows whose element was destroyed, with the stamp of the event.
    private(set) var destroyed: [CGWindowID: UInt64] = [:]
    /// The newest Space snapshot: placement for every known window (07-12).
    private(set) var spaces: SpaceSnapshot?
    /// The newest successful CG sample (08-09): older evidence for an ID it lacks is stale, whether or not the store
    /// knew the window, so a scan overtaken by a liveness pass cannot bring a closed window back. It only refuses
    /// admission; it removes nothing. Not in trace checkpoints: a replay starts without one.
    private var newestSample: (stamp: UInt64, ids: Set<CGWindowID>)?

    /// - Parameter excludedPID: the PID whose windows are never tracked (AltTab itself in the app).
    init(excludedPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.excludedPID = excludedPID
    }

    // MARK: Reducer

    /// Applies one event. `stamp` is when the event happened (terminate, destroy): facts acquired before it about
    /// that app or window are stale. Returns the PID of an app whose windows should be rescanned (a destroyed
    /// element: the tracker follows up with a scan of that app), else nil.
    /// One case per event, each delegating to a mutation: the switch is the event table, so its case count is the
    /// complexity the linter sees.
    @discardableResult
    // swiftlint:disable:next cyclomatic_complexity
    mutating func apply(_ event: WindowEvent, at stamp: UInt64 = EvidenceClock.next()) -> pid_t? {
        switch event {
        case .appLaunched(let app):
            if !isStale(app) { addApp(app) }
        case .appTerminated(let pid):
            removeApp(pid: pid)
            terminated[pid] = stamp
        case .appHidden(let pid, let hidden):
            apps[pid]?.isHidden = hidden
        case .focused(let fact):
            upsert(fact, isWindow: fact.isWindow != false)
            moveToFront(fact.id)
        case .windowCreated(let fact):
            upsert(fact, isWindow: fact.isWindow != false, replacesElement: false)
        case .windowChanged(let fact):
            // Titles change on child elements too: only a checked window element counts as the window's (08-09).
            upsert(fact, isWindow: fact.isWindow == true, replacesElement: false)
        case .elementDestroyed(let element):
            return destroy(matching: element, at: stamp)
        case .scanned(let scan):
            reconcile(scan)
        case .alive(let ids, let sampled):
            keepOnly(alive: ids, sampledAt: sampled)
        case .spaces(let snapshot):
            applySpaces(snapshot)
        case .switchConfirmed(let id):
            moveToFront(id)
        case .switchLanded(let requested, let landed, let element):
            land(requested, as: landed, element: element)
        }
        return nil
    }

    /// The window whose cached element was destroyed leaves; a tombstone keeps older facts from bringing it back.
    private mutating func destroy(matching element: AXUIElement, at stamp: UInt64) -> pid_t? {
        guard let node = windows.values.first(where: { $0.membership.element.map { CFEqual($0, element) } ?? false })
        else { return nil }
        destroyed[node.id] = stamp
        removeWindow(id: node.id)
        return node.pid
    }

    /// A verified switch: rekey a re-created window to the landed ID, then front it.
    private mutating func land(_ requested: CGWindowID, as landed: CGWindowID, element: AXUIElement?) {
        if let element = element { rekey(requested, to: landed, element: element) }
        moveToFront(windows[landed] != nil ? landed : requested)
    }

    /// A fact acquired before its app quit or its window was destroyed.
    private func isStale(_ app: AppFact) -> Bool {
        terminated[app.pid].map { app.stamp < $0 } ?? false
    }

    private func isStale(_ fact: AXWindowFact) -> Bool {
        (terminated[fact.pid].map { fact.stamp < $0 } ?? false) || isGone(fact.id, since: fact.stamp)
    }

    /// Newer evidence than `stamp` says the window does not exist: its element was destroyed, or a CG sample lacks it.
    private func isGone(_ id: CGWindowID, since stamp: UInt64) -> Bool {
        (destroyed[id].map { stamp < $0 } ?? false)
            || (newestSample.map { stamp < $0.stamp && !$0.ids.contains(id) } ?? false)
    }

    private mutating func remember(sample ids: Set<CGWindowID>, at stamp: UInt64) {
        if newestSample.map({ $0.stamp < stamp }) ?? true { newestSample = (stamp, ids) }
    }

    /// Snapshots come from two lanes (scan and liveness): only one at least as new as the last is accepted (08-09).
    private mutating func accept(_ snapshot: SpaceSnapshot) {
        if spaces.map({ $0.stamp <= snapshot.stamp }) ?? true { spaces = snapshot }
    }

    // MARK: Reads

    /// The app's window IDs, most recent first (derived: the tree stores only window → app).
    func children(of pid: pid_t) -> [CGWindowID] {
        recency.filter { windows[$0]?.pid == pid }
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
    /// Ignored when its app is unknown (quit, or not a regular app), the ID belongs to another app, or the fact is
    /// older than the app's termination or the window's destruction. The same element under a new ID (a fullscreen
    /// transition re-created the window) rekeys the existing node instead of adding a twin (07-12 item 9).
    ///
    /// `replacesElement: false` (window-created and title or minimize notifications): the notification's element
    /// can be a child of the window, such as a web area whose title changed. Its window ID resolves to the parent
    /// window, but raising it does not bring the window forward. Such a fact never replaces a confirmed window's
    /// different element; it only counts as evidence that the window lives (stale-element, 2026-12-29: every
    /// `appOnly` switch used an element seen only in title changes). Focus answers and scans (AX window lists,
    /// discovery) name window elements and do replace it.
    ///
    /// `isWindow: false` (08-09): the element is not known to be a window. It also never confirms a candidate and
    /// never adds a window; an unknown window waits for its own notification or the next scan.
    private mutating func upsert(_ fact: AXWindowFact, isWindow: Bool = true, replacesElement: Bool = true) {
        guard apps[fact.pid] != nil, !isStale(fact) else { return }
        rekeyIfRecreated(fact)
        // A visible-or-not answer from the newest Space snapshot beats the "AX listed it, so it is here" guess.
        let unminimized = spaces?.isVisible(fact.id).map { $0 ? WindowState.onCurrentSpace : .elsewhere }
        let state: WindowState = fact.isMinimized ? .minimized : unminimized ?? .onCurrentSpace
        if var node = windows[fact.id] {
            guard node.pid == fact.pid else { return }
            let kept = node.membership.element
            let isKept = kept.map { CFEqual($0, fact.element) } ?? false
            if !isKept, !isWindow || (!replacesElement && kept != nil) {
                // Title and an unminimized answer describe the child, not the window: keep the window's own.
                node.lastSeen = max(node.lastSeen, fact.stamp)
                if fact.isMinimized { node.state = .minimized }
                windows[fact.id] = node
                return
            }
            node.title = fact.title
            node.membership = .confirmed(fact.element)
            node.lastSeen = max(node.lastSeen, fact.stamp)
            // AX does not say which Space; keep the placement unless minimized changed or the snapshot knows better.
            if fact.isMinimized || node.state == .minimized || unminimized != nil { node.state = state }
            windows[fact.id] = node
            return
        }
        guard isWindow else { return }
        windows[fact.id] = WindowNode(id: fact.id, pid: fact.pid, title: fact.title,
                                      membership: .confirmed(fact.element), state: state, bounds: .zero,
                                      lastSeen: fact.stamp)
        recency.append(fact.id)
    }

    /// If another node of the same app holds this fact's element, it is the same window under a new ID.
    private mutating func rekeyIfRecreated(_ fact: AXWindowFact) {
        guard let old = windows.values.first(where: { node in
            node.id != fact.id && node.pid == fact.pid
                && (node.membership.element.map { CFEqual($0, fact.element) } ?? false)
        }) else { return }
        rekey(old.id, to: fact.id, element: fact.element)
    }

    /// Moves a node to its current ID, keeping its recency position. Not a removal (ADR 0003): the window is the
    /// same one, proven by its AX element. If the new ID is already a node (a twin), the twin is merged away.
    private mutating func rekey(_ old: CGWindowID, to new: CGWindowID, element: AXUIElement) {
        // The same ID: only the element is news (a candidate that a switch acquired and landed, 08-12).
        guard old != new else { windows[new]?.membership = .confirmed(element); return }
        guard var node = windows[old] else { return }
        if let twin = windows[new] {
            guard twin.pid == node.pid else { return }
            node.lastSeen = max(node.lastSeen, twin.lastSeen)
            recency.removeAll { $0 == new }
        }
        windows.removeValue(forKey: old)
        windows[new] = WindowNode(id: new, pid: node.pid, title: node.title, membership: .confirmed(element),
                                  state: node.state, bounds: node.bounds, lastSeen: node.lastSeen)
        if let index = recency.firstIndex(of: old) { recency[index] = new }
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

    // MARK: Reconciliation

    /// Liveness pass. An empty set is a failed call, never "everything died": ignored. Absence removes only windows
    /// whose newest positive evidence is older than the sample (07-12); presence refreshes that evidence.
    private mutating func keepOnly(alive ids: Set<CGWindowID>, sampledAt sampled: UInt64) {
        guard !ids.isEmpty else { return }
        remember(sample: ids, at: sampled)
        for (id, node) in windows {
            if ids.contains(id) {
                windows[id]?.lastSeen = max(node.lastSeen, sampled)
            } else if node.lastSeen < sampled {
                removeWindow(id: id)
            }
        }
    }

    /// Placement from Space membership for every known window (07-12, upstream `Windows.isShowing`). Minimized keeps
    /// precedence; windows with unknown membership keep their last placement (CG's on-screen bit is their fallback).
    private mutating func applySpaces(_ snapshot: SpaceSnapshot) {
        accept(snapshot)
        guard let newest = spaces else { return }
        for (id, node) in windows where node.state != .minimized {
            guard let visible = newest.isVisible(id) else { continue }
            windows[id]?.state = visible ? .onCurrentSpace : .elsewhere
        }
    }

    /// Grooms the tree against a scan (07-CONTEXT §6). For each scanned app:
    /// 1. AX-listed windows are upserted (AX proves membership and liveness);
    /// 2. no window is removed because AX did not list it or because CG says it is on screen: a window leaves
    ///    only on evidence that it is gone (CG no longer has its ID; app terminated and element destroyed are
    ///    separate events);
    /// 3. CG-only windows never seen are added as candidates iff they pass the candidate filter;
    /// 4. when AX failed, known windows alive in CG are kept and candidates need not be off screen.
    /// A full scan also removes apps that are no longer running. Survivors keep their relative order; new
    /// windows are appended in CG z-order (front to back).
    ///
    /// Why (07-05, 07-06): right after a Space switch AX already lists only the new Space while CG can still report
    /// the windows of the Space just left as on screen. Removing on "not in AX" or "on screen" lost them.
    /// Admission rules (candidate filter) still apply; removal rules do not use them.
    private mutating func reconcile(_ scan: SystemScan) {
        // An empty CG list means the window-server call failed (there are always windows): ignore the scan,
        // or it would drop every window AX cannot see right now (other Spaces, hidden apps).
        guard !scan.cgIDs.isEmpty else { return }
        let cgByID = Dictionary(scan.cgWindows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let zIndex = Dictionary(scan.cgWindows.enumerated().map { ($1.id, $0) },
                                uniquingKeysWith: { first, _ in first })
        var added: [CGWindowID] = []

        if let snapshot = scan.spaces { accept(snapshot) }
        // An overtaken scan's on-screen bits are older than the newest snapshot: they place nothing (08-12).
        let isNewest = spaces.map { $0.stamp <= max(scan.cgStamp, scan.spaces?.stamp ?? 0) } ?? true
        for appScan in scan.apps where appScan.app.pid != excludedPID && !isStale(appScan.app) {
            addApp(appScan.app)
            added += reconcile(appScan, cgByID: cgByID, cgWindows: scan.cgWindows,
                               namesAvailable: Self.namesAvailable(in: scan.cgWindows), stamp: scan.cgStamp)
            refreshFromCG(pid: appScan.app.pid, rows: cgByID, places: isNewest)
        }
        if let snapshot = scan.spaces { applySpaces(snapshot) }

        // Evidence only (07-06): a window leaves when the window server no longer has its ID (this scan's CG
        // answer is non-empty, so it succeeded), whatever app it belongs to. Windows AX listed in this scan prove
        // themselves. An app absent from a full scan loses its node only once it has no windows left: absence
        // from the running-apps list alone is not evidence that its windows are gone.
        // 07-12: the evidence is the raw ID set (an unparseable row is still alive), and absence only counts against
        // windows whose newest positive evidence is older than this sample (a window learned after the sample, of
        // any app, is not judged by it).
        let axListed = Set(scan.apps.flatMap { $0.axWindows ?? [] }.map { $0.id })
        for (id, node) in windows {
            if scan.cgIDs.contains(id) {
                windows[id]?.lastSeen = max(node.lastSeen, scan.cgStamp)
            } else if !axListed.contains(id) && node.lastSeen < scan.cgStamp {
                removeWindow(id: id)
            }
        }
        remember(sample: scan.cgIDs, at: scan.cgStamp)
        if scan.isFull {
            let running = Set(scan.apps.map { $0.app.pid })
            let withWindows = Set(windows.values.map { $0.pid })
            for pid in Array(apps.keys) where !running.contains(pid) && !withWindows.contains(pid) {
                apps.removeValue(forKey: pid)
            }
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
                                    cgWindows: [CGWindowFact], namesAvailable: Bool, stamp: UInt64) -> [CGWindowID] {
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

        for row in cgWindows where row.pid == pid && windows[row.id] == nil && !axIDs.contains(row.id) {
            guard Self.candidateRejection(row, axAnswered: axAnswered, namesAvailable: namesAvailable) == nil,
                  !isGone(row.id, since: stamp) else { continue }
            windows[row.id] = WindowNode(id: row.id, pid: pid, title: row.title, membership: .candidate,
                                         state: row.isOnScreen ? .onCurrentSpace : .elsewhere, bounds: row.bounds,
                                         lastSeen: stamp)
            recency.append(row.id)
            added.append(row.id)
        }
        return added
    }

    /// CG refreshes geometry and on-screen state of an app's surviving windows; AX titles win over CG names.
    private mutating func refreshFromCG(pid: pid_t, rows: [CGWindowID: CGWindowFact], places: Bool) {
        for id in children(of: pid) {
            guard let row = rows[id], var node = windows[id] else { continue }
            node.bounds = row.bounds
            // CG's on-screen bit can lag a Space transition: only a fallback when Space membership is unknown.
            if places, node.state != .minimized, spaces?.isVisible(id) == nil {
                node.state = row.isOnScreen ? .onCurrentSpace : .elsewhere
            }
            if node.title.isEmpty { node.title = row.title }
            windows[id] = node
        }
    }
}

extension WindowTree {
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

    /// Broken invariants (I1-I2 of 07-CONTEXT §10); empty when the tree is consistent.
    func violations() -> [String] {
        var found: [String] = []
        if recency.count != Set(recency).count { found.append("I1: duplicate id in recency") }
        if Set(recency) != Set(windows.keys) { found.append("I1: recency and windows differ") }
        for (id, node) in windows where apps[node.pid] == nil { found.append("I1: window \(id) has no app") }
        if apps[excludedPID] != nil { found.append("I2: excluded pid tracked") }
        return found
    }

    /// A tree restored from a trace checkpoint (08-01 replay). No event is replayed: the parts are taken as they are.
    init(excludedPID: pid_t, apps: [pid_t: AppNode], windows: [CGWindowID: WindowNode], recency: [CGWindowID],
         terminated: [pid_t: UInt64], destroyed: [CGWindowID: UInt64], spaces: SpaceSnapshot?) {
        self.excludedPID = excludedPID
        self.apps = apps
        self.windows = windows
        self.recency = recency
        self.terminated = terminated
        self.destroyed = destroyed
        self.spaces = spaces
    }
}
