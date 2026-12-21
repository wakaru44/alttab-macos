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

    private let store: WindowStoring
    private let facts: WindowFactsProviding
    private let observers: AppObservers
    private let runningAppPIDs: () -> [pid_t]
    private let notificationCenter: NotificationCenter
    private let worker: WorkExecutor
    private let liveness: WorkExecutor
    private let settle: WorkExecutor
    private let main: WorkExecutor

    private var workspaceTokens: [NSObjectProtocol] = []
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
    ///   - worker: Runs AX IPC off main (serial `axQueue` by default).
    ///   - liveness: Runs the CG liveness pass (a utility queue by default: never queued behind AX IPC).
    ///   - settle: Runs the follow-up scan after a Space change or wake, once the transition has settled
    ///     (main, 1 s later by default). One shot per event, not a timer.
    ///   - main: Runs store sends on main.
    init(accessibilityService: AccessibilityProviding,
         store: WindowStoring,
         registrar: AXObserverRegistering = SystemAXObserverRegistrar(),
         facts: WindowFactsProviding? = nil,
         runningAppPIDs: @escaping () -> [pid_t] = WindowTracker.regularAppPIDs,
         notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         worker: @escaping WorkExecutor = { WindowTracker.axQueue.async(execute: $0) },
         liveness: @escaping WorkExecutor = { DispatchQueue.global(qos: .utility).async(execute: $0) },
         settle: @escaping WorkExecutor = { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: $0) },
         main: @escaping WorkExecutor = { DispatchQueue.main.async(execute: $0) }) {
        self.store = store
        self.facts = facts ?? SystemWindowFacts(accessibilityService: accessibilityService)
        self.observers = AppObservers(registrar: registrar,
                                      applyTimeout: { accessibilityService.applyMessagingTimeoutIfNeeded() },
                                      worker: worker, main: main)
        self.runningAppPIDs = runningAppPIDs
        self.notificationCenter = notificationCenter
        self.worker = worker
        self.liveness = liveness
        self.settle = settle
        self.main = main
        observers.onNotification = { [weak self] kind, element, pid in
            self?.handle(kind, element: element, pid: pid)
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
        scan(pids: nil)
    }

    /// Removes every workspace observer by its token and every AX observer.
    func stopTracking() {
        workspaceTokens.forEach { notificationCenter.removeObserver($0) }
        workspaceTokens.removeAll()
        observers.stop()
        generation += 1
        isTracking = false
    }

    /// AX observers and AX scans fail before the grant: re-arm the observers and scan again.
    func accessibilityGranted() {
        guard isTracking else { return }
        observers.observe(pids: runningAppPIDs())
        scan(pids: nil)
    }

    /// Liveness pass (switcher opened): drops windows the window server no longer has. CG only, no AX,
    /// on the liveness executor. A failed CG call sends nothing.
    func refreshLiveness() {
        guard isTracking else { return }
        let expected = generation
        let facts = self.facts
        liveness { [main = self.main] in
            guard let ids = facts.liveWindowIDs() else { return }
            main { [weak self] in self?.send(.alive(ids), generation: expected) }
        }
    }

    // MARK: - Workspace notifications

    // Block-based observers must be removed by token (`removeObserver(self)` does not remove them),
    // so every token is stored. Forgetting this was bug Q5.
    private func observeWorkspace() {
        observe(NSWorkspace.didActivateApplicationNotification) { tracker, app in
            tracker.appActivated(pid: app.processIdentifier)
        }
        observe(NSWorkspace.didLaunchApplicationNotification) { tracker, app in
            tracker.appLaunched(pid: app.processIdentifier, isRegular: app.activationPolicy == .regular)
        }
        observe(NSWorkspace.didTerminateApplicationNotification) { tracker, app in
            tracker.appTerminated(pid: app.processIdentifier)
        }
        observe(NSWorkspace.didHideApplicationNotification) { tracker, app in
            tracker.appHidden(pid: app.processIdentifier, true)
        }
        observe(NSWorkspace.didUnhideApplicationNotification) { tracker, app in
            tracker.appHidden(pid: app.processIdentifier, false)
        }
        // Space changes and wake have no app: AX now sees a different set of windows, so groom everything, and
        // once more after the transition settles (CG can report the windows of the Space just left as on screen
        // for a moment, which keeps never-confirmed candidates out of the first scan).
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification] {
            let rescan: (Notification) -> Void = { [weak self] _ in self?.spaceOrWakeChanged() }
            workspaceTokens.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main,
                                                                  using: rescan))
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
        workspaceTokens.append(notificationCenter.addObserver(forName: name, object: nil, queue: .main,
                                                              using: block))
    }

    // MARK: - Events (internal for tests)

    /// Active Space changed or the system woke: scan now and again after the transition settles.
    func spaceOrWakeChanged() {
        scan(pids: nil)
        settle { [weak self] in self?.scan(pids: nil) }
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
        scan(pids: [pid])
    }

    /// An app quit: forget its observer and its windows.
    func appTerminated(pid: pid_t) {
        observers.forget(pid: pid)
        store.send(.appTerminated(pid))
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
            if let rescan = store.send(.elementDestroyed(element)) { scan(pids: [rescan]) }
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
    private func scan(pids: [pid_t]?) {
        let facts = self.facts
        onWorker({ facts.scan(pids: pids) }, then: { tracker, scan in
            tracker.store.send(.scanned(scan))
        })
    }

    /// Runs `work` on the worker and `apply` on main, unless tracking stopped or restarted in between.
    private func onWorker<T>(_ work: @escaping () -> T?, then apply: @escaping (WindowTracker, T) -> Void) {
        guard isTracking else { return }
        let expected = generation
        worker { [main = self.main] in
            guard let result = work() else { return }
            main { [weak self] in
                guard let self = self, self.isTracking, self.generation == expected else { return }
                apply(self, result)
            }
        }
    }

    private func send(_ event: WindowEvent, generation expected: Int) {
        guard isTracking, generation == expected else { return }
        store.send(event)
    }
}
