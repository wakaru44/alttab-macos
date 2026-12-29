import Cocoa
import ApplicationServices

/// Turns system notifications into `WindowEvent`s for the store (07-CONTEXT §5). An adapter: the rules live in
/// the reducer (`WindowTree.apply`), the AX observer lifecycle lives in `AppObservers`.
///
/// Threading: every call that reaches another app (focused-window and window queries, scans) runs on `worker`,
/// so a hung app cannot stall the main run loop that also hosts the hotkey event tap. Results are sent to the
/// store on main, and only if tracking has not been stopped or restarted meanwhile (generation).
final class WindowTracker: WindowTrackingService {

    /// Serial queue for AX IPC of the tracker and its observers.
    /// Serial on purpose: one slow or hung app delays only tracker work, never the main run loop that also
    /// hosts the hotkey event tap. Serial also keeps register/unregister of one pid in order.
    static let axQueue = DispatchQueue(label: "com.alttab.window-tracker.ax", qos: .userInitiated)

    /// How long after a Space change or wake the follow-up scan runs (the transition has settled by then, 07-05).
    static let settleDelay: TimeInterval = 1

    private let store: WindowStoring
    private let facts: WindowFactsProviding
    private let observers: AppObservers
    private let runningAppPIDs: () -> [pid_t]
    private let notificationCenter: NotificationCenter
    private let appCenter: NotificationCenter
    private var appTokens: [NSObjectProtocol] = []
    private let worker: WorkExecutor
    private let liveness: WorkExecutor
    private let settle: WorkExecutor
    private let log: ((String) -> Void)?
    private let main: WorkExecutor

    private var workspaceTokens: [NSObjectProtocol] = []
    /// Sees every input before it is handled (the Debug trace recorder, 08-02). Main thread.
    var onInput: ((TrackerInput) -> Void)?
    /// Bumped on every start/stop; worker results from another generation are discarded.
    private var generation = 0
    private(set) var isTracking = false

    /// - Parameters:
    ///   - accessibilityService: AX reads (timeout applied before registrations and scans).
    ///   - store: Receives every event.
    ///   - registrar: Creates and attaches AX observers (system implementation by default).
    ///   - facts: Scans and per-element facts (system implementation by default).
    ///   - runningAppPIDs: Source of regular app PIDs (main thread).
    ///   - notificationCenter: Where workspace notifications are observed (injectable for tests).
    ///   - appCenter: Where app-level notifications (display topology) are observed.
    ///   - worker: Runs AX IPC off main (serial `axQueue` by default).
    ///   - liveness: Runs the CG liveness pass (a utility queue by default: never queued behind AX IPC).
    ///   - settle: Runs the follow-up scan after a Space change or wake, once the transition has settled
    ///     (main, 1 s later by default). One shot per event, not a timer.
    ///   - log: Event log (Debug: `~/Library/Logs/AltTab/events.log`); nil in Release: its lines are never built.
    ///   - main: Runs store sends on main.
    init(accessibilityService: AccessibilityProviding,
         store: WindowStoring,
         registrar: AXObserverRegistering = SystemAXObserverRegistrar(),
         facts: WindowFactsProviding? = nil,
         runningAppPIDs: @escaping () -> [pid_t] = WindowTracker.regularAppPIDs,
         notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         appCenter: NotificationCenter = .default,
         worker: @escaping WorkExecutor = DispatchScheduler.shared.executor(.tracker),
         liveness: @escaping WorkExecutor = DispatchScheduler.shared.executor(.liveness),
         settle: @escaping WorkExecutor = DispatchScheduler.shared.after(WindowTracker.settleDelay, on: .main),
         log: ((String) -> Void)? = EventLog.tracker,
         main: @escaping WorkExecutor = DispatchScheduler.shared.executor(.main)) {
        self.store = store
        self.facts = facts ?? SystemWindowFacts(accessibilityService: accessibilityService)
        self.observers = AppObservers(registrar: registrar,
                                      applyTimeout: { accessibilityService.applyMessagingTimeoutIfNeeded() },
                                      worker: worker, main: main)
        self.runningAppPIDs = runningAppPIDs
        self.notificationCenter = notificationCenter
        self.appCenter = appCenter
        self.worker = worker
        self.liveness = liveness
        self.settle = settle
        self.log = log
        self.main = main
        observers.onNotification = { [weak self] kind, element, pid in
            self?.receive(.axNotification(kind, element, pid))
        }
    }

    deinit {
        stopTracking()
    }

    /// PIDs of running regular (Dock) apps.
    static func regularAppPIDs() -> [pid_t] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { $0.processIdentifier }
    }

    /// PIDs that currently have an attached AX observer (for tests and diagnostics).
    var observedPIDs: Set<pid_t> { observers.observedPIDs }

    // MARK: - WindowTrackingService

    /// Observes workspace notifications and every running app, then grooms the store with a full scan.
    /// Idempotent.
    func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        generation += 1
        observeWorkspace()
        observers.start()
        observers.observe(pids: runningAppPIDs())
        scan(pids: nil, reason: "start")
    }

    /// Removes every workspace observer by its token and every AX observer.
    func stopTracking() {
        workspaceTokens.forEach { notificationCenter.removeObserver($0) }
        workspaceTokens.removeAll()
        appTokens.forEach { appCenter.removeObserver($0) }
        appTokens.removeAll()
        observers.stop()
        generation += 1
        isTracking = false
    }

    /// AX observers and AX scans fail before the grant: re-arm the observers and scan again.
    func accessibilityGranted() {
        guard isTracking else { return }
        observers.observe(pids: runningAppPIDs())
        scan(pids: nil, reason: "grant")
    }

    /// Liveness pass (switcher opened): drops windows the window server no longer has. CG only, no AX,
    /// on the liveness executor. A failed CG call sends nothing.
    func refreshLiveness() {
        guard isTracking else { return }
        let expected = generation
        let facts = self.facts
        inFlight += 1
        liveness { [main = self.main] in
            let live = facts.liveWindowIDs()
            let spaces = facts.spaceSnapshot()
            main { [weak self] in
                self?.inFlight -= 1
                if let live = live { self?.send(.alive(live.ids, sampledAt: live.stamp), generation: expected) }
                // Placement for every known window on every open (07-12): Space moves and topology changes too.
                if let spaces = spaces { self?.send(.spaces(spaces), generation: expected) }
            }
        }
    }

    // MARK: - Workspace notifications

    // Block-based observers must be removed by token (`removeObserver(self)` does not remove them),
    // so every token is stored. Forgetting this was bug Q5.
    private func observeWorkspace() {
        observe(NSWorkspace.didActivateApplicationNotification) { tracker, app in
            tracker.receive(.activated(app.processIdentifier))
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { tracker, app in
            tracker.receive(.launched(app.processIdentifier, regular: app.activationPolicy == .regular))
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { tracker, app in
            tracker.receive(.terminated(app.processIdentifier))
        }
        observe(NSWorkspace.didHideApplicationNotification) { tracker, app in
            tracker.receive(.hidden(app.processIdentifier, true))
        }
        observe(NSWorkspace.didUnhideApplicationNotification) { tracker, app in
            tracker.receive(.hidden(app.processIdentifier, false))
        }
        // Space changes and wake have no app: AX now sees a different set of windows, so groom everything, and
        // once more after the transition settles (CG can report the windows of the Space just left as on screen
        // for a moment, which keeps never-confirmed candidates out of the first scan).
        // Display topology changed (a display added, removed or rearranged): Spaces and placement change (07-12).
        let topology: (Notification) -> Void = { [weak self] _ in self?.receive(.screenParameters) }
        appTokens.append(appCenter.addMainObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   using: topology))
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            let input: TrackerInput = name == NSWorkspace.didWakeNotification ? .wake : .spaceChanged
            let rescan: (Notification) -> Void = { [weak self] _ in self?.receive(input) }
            workspaceTokens.append(notificationCenter.addMainObserver(forName: name, using: rescan))
        }
    }

    private func observe(_ name: Notification.Name,
                         _ handler: @escaping (WindowTracker, NSRunningApplication) -> Void) {
        let block: (Notification) -> Void = { [weak self] notification in
            guard let self = self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            handler(self, app)
        }
        workspaceTokens.append(notificationCenter.addMainObserver(forName: name, using: block))
    }

    // MARK: - Events (internal for tests)

    /// Active Space changed or the system woke: scan now and again after the transition settles.
    func spaceOrWakeChanged() {
        scan(pids: nil, reason: "space/wake")
        inFlight += 1
        settle { [weak self] in
            self?.inFlight -= 1
            self?.scan(pids: nil, reason: "space/wake settle")
        }
    }

    /// Fronts the app's focused window; also arms its AX observer if an earlier attempt failed
    /// (apps that just launched often reject AX registration until they finish launching).
    func appActivated(pid: pid_t) {
        observers.observe(pids: [pid])
        let facts = self.facts
        onWorker({ () -> (AppFact, AXWindowFact?)? in
            guard let app = facts.app(pid: pid) else { return nil }
            return (app, facts.focusedWindow(of: pid))
        }, then: { tracker, result in
            tracker.store.send(.appLaunched(result.0))
            if let window = result.1 { tracker.store.send(.focused(window)) }
        })
    }

    /// A new regular app launched: observe it and scan it. Background and agent apps are ignored.
    func appLaunched(pid: pid_t, isRegular: Bool) {
        guard isRegular else { return }
        observers.observe(pids: [pid])
        scan(pids: [pid], reason: "launch \(pid)")
    }

    /// An app quit: forget its observer and its windows.
    func appTerminated(pid: pid_t) {
        observers.forget(pid: pid)
        store.send(.appTerminated(pid))
    }

    /// Deep rescan of one app (after the switch fell back to reopening it, 07-09).
    func rescan(pid: pid_t) {
        scan(pids: [pid], reason: "switch fallback \(pid)")
    }

    /// Cmd-H or unhide.
    func appHidden(pid: pid_t, _ hidden: Bool) {
        store.send(.appHidden(pid, hidden))
    }

    /// An AX notification of an observed app (main run loop).
    func handle(_ kind: AXWindowNotification, element: AXUIElement, pid: pid_t) {
        switch kind {
        case .elementDestroyed:
            // No IPC: the dead element is matched locally; the app is rescanned to catch anything else.
            if let rescan = store.send(.elementDestroyed(element)) {
                log?("window element destroyed (pid \(rescan))")
                scan(pids: [rescan], deep: false, reason: "destroyed \(rescan)")
            }
        case .focusedWindowChanged:
            sendFact(for: element, pid: pid) { .focused($0) }
        case .windowCreated:
            sendFact(for: element, pid: pid) { .windowCreated($0) }
        case .windowMiniaturized, .windowDeminiaturized, .titleChanged:
            sendFact(for: element, pid: pid) { .windowChanged($0) }
        }
    }

    // MARK: - Private

    /// Resolves the element on the worker (IPC), then sends the event on main. Elements without a window ID
    /// (a title change of a button, say) are dropped.
    private func sendFact(for element: AXUIElement, pid: pid_t, _ event: @escaping (AXWindowFact) -> WindowEvent) {
        let facts = self.facts
        onWorker({ facts.fact(for: element, pid: pid) }, then: { tracker, fact in
            tracker.store.send(event(fact))
        })
    }

    /// Scans on the worker, sends `.scanned` on main. A scan whose CG call failed sends nothing.
    /// `deep` adds SPI discovery for apps with unconfirmed window-like CG rows (start, grant, launch, Space change,
    /// wake); rescans after a destroyed element stay shallow.
    private func scan(pids: [pid_t]?, deep: Bool = true, reason: String) {
        let facts = self.facts
        let confirmed = Set(store.orderedWindows().filter { $0.axElement != nil }.map { $0.windowID })
        let log = self.log
        onWorker({ () -> SystemScan? in
            let scan = Signposts.scan(reason) { facts.scan(pids: pids, deep: deep, confirmed: confirmed) }
            log?(Self.describe(scan, reason: reason, deep: deep))
            return scan
        }, then: { tracker, scan in
            guard let log = log else {
                tracker.store.send(.scanned(scan))
                return
            }
            let before = Set(tracker.store.orderedWindows().map { $0.windowID })
            tracker.store.send(.scanned(scan))
            let after = Set(tracker.store.orderedWindows().map { $0.windowID })
            let added = after.subtracting(before).sorted(), removed = before.subtracting(after).sorted()
            log("applied \(reason): store \(before.count) -> \(after.count), added \(added), removed \(removed)")
            log(Self.rejections(in: scan, storeIDs: after))
        })
    }

    /// CG rows of scanned apps that look like windows by size but are not in the store, with the admission reason.
    static func rejections(in scan: SystemScan, storeIDs: Set<CGWindowID>) -> String {
        let names = WindowTree.namesAvailable(in: scan.cgWindows)
        let answered = Dictionary(scan.apps.map { ($0.app.pid, ($0.app.name, $0.axWindows != nil)) },
                                  uniquingKeysWith: { first, _ in first })
        let lines = scan.cgWindows.compactMap { row -> String? in
            guard let (name, axAnswered) = answered[row.pid], !storeIDs.contains(row.id), row.layer == 0 else {
                return nil
            }
            let reason = WindowTree.candidateRejection(row, axAnswered: axAnswered, namesAvailable: names) ?? "?"
            return "\(row.id) \(name) '\(row.title)' \(Int(row.bounds.width))x\(Int(row.bounds.height)): \(reason)"
        }
        return "rejected: " + (lines.isEmpty ? "none" : lines.joined(separator: "; "))
    }

    /// One line per scan for the event log: per-app AX window counts (nil = AX failed) and CG rows.
    static func describe(_ scan: SystemScan?, reason: String, deep: Bool) -> String {
        guard let scan = scan else { return "scan \(reason): CG failed, nothing sent" }
        let apps = scan.apps.map { "\($0.app.name)=\($0.axWindows.map { String($0.count) } ?? "nil")" }
        let axCounts = apps.joined(separator: " ")
        return "scan \(reason)\(deep ? " deep" : ""): \(scan.cgWindows.count) CG rows; AX \(axCounts)"
    }

    /// Scans, lookups, liveness passes and settle rescans that have started but not reached the store (main only). A
    /// trace checkpoint taken while this is not 0 misses their inputs (08-12).
    private(set) var inFlight = 0

    /// Runs `work` on the worker and `apply` on main, unless tracking stopped or restarted in between.
    private func onWorker<T>(_ work: @escaping () -> T?, then apply: @escaping (WindowTracker, T) -> Void) {
        guard isTracking else { return }
        let expected = generation
        inFlight += 1
        worker { [main = self.main] in
            let result = work()
            main { [weak self] in
                self?.inFlight -= 1
                guard let self = self, let result = result, self.isTracking, self.generation == expected else { return }
                apply(self, result)
            }
        }
    }

    private func send(_ event: WindowEvent, generation expected: Int) {
        guard isTracking, generation == expected else { return }
        store.send(event)
    }
}

// MARK: - Inputs (08-02)

extension WindowTracker {
    /// Tracking that continues from a restored store (replay from a mid-session checkpoint, 08-02): observes the
    /// workspace, but neither registers AX observers (replayed AX notifications arrive through `receive`) nor scans.
    func resumeTracking() {
        guard !isTracking else { return }
        isTracking = true
        generation += 1
        observeWorkspace()
        observers.start()
    }

    /// Every system input enters here (notification handlers, AX observers, replay): `onInput` sees it first.
    func receive(_ input: TrackerInput) {
        onInput?(input)
        switch input {
        case .spaceChanged:
            log?(NSWorkspace.activeSpaceDidChangeNotification.rawValue)
            spaceOrWakeChanged()
        case .wake:
            log?(NSWorkspace.didWakeNotification.rawValue)
            spaceOrWakeChanged()
        case .screenParameters:
            log?("screen parameters changed")
            spaceOrWakeChanged()
        case .activated(let pid): appActivated(pid: pid)
        case .launched(let pid, let regular): appLaunched(pid: pid, isRegular: regular)
        case .terminated(let pid): appTerminated(pid: pid)
        case .hidden(let pid, let hidden): appHidden(pid: pid, hidden)
        case .axNotification(let kind, let element, let pid): handle(kind, element: element, pid: pid)
        case .switcherOpened: refreshLiveness()
        }
    }
}

/// A system input of the tracker, as data (08-02): what the recorder writes and replay injects.
enum TrackerInput {
    case spaceChanged
    case wake
    case screenParameters
    case activated(pid_t)
    case launched(pid_t, regular: Bool)
    case terminated(pid_t)
    case hidden(pid_t, Bool)
    case axNotification(AXWindowNotification, AXUIElement, pid_t)
    /// The switcher opened: the liveness pass (CG IDs + Space placement), which can remove windows (08-03).
    case switcherOpened
}
