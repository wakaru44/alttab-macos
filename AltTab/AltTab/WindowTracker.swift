import Cocoa
import ApplicationServices

/// Registers per-app AX observers for focused-window changes (system AX in the app, a stub in tests).
/// `register` and `unregister` talk to the target app (IPC, may wait for an AX timeout): call them on
/// a worker. `attach` and `detach` only touch the main run loop: call them on main.
protocol AXObserverRegistering: AnyObject {
    /// Creates an observer for `pid`'s focused-window changes, calling back with `context`.
    /// Returns nil when registration fails (e.g. Accessibility not granted yet, app not ready).
    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject?
    func attach(_ observer: AnyObject)
    func detach(_ observer: AnyObject)
    func unregister(_ observer: AnyObject, pid: pid_t)
}

/// Keeps MRU order current: app activation (NSWorkspace) and intra-app focus changes (AXObserver).
///
/// Threading: every AX call that reaches another app (observer registration, focused-window and
/// window-ID queries) runs on `worker`, so a hung app cannot stall the main run loop that also hosts
/// the hotkey event tap. The observer table, run-loop attachment and MRU mutations stay on main;
/// worker results are applied there only if tracking has not been stopped or restarted meanwhile.
final class WindowTracker: WindowTrackingService {

    /// Serial queue for AX IPC of the tracker.
    static let axQueue = DispatchQueue(label: "com.alttab.window-tracker.ax", qos: .userInitiated)

    private let accessibilityService: AccessibilityProviding
    private let mruTracker: MRUTracking
    private let registrar: AXObserverRegistering
    private let runningAppPIDs: () -> [pid_t]
    private let notificationCenter: NotificationCenter
    private let worker: WorkExecutor
    private let main: WorkExecutor
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    private var axObservers: [pid_t: AnyObject] = [:]
    private var pendingRegistrations = Set<pid_t>()
    private var workspaceTokens: [NSObjectProtocol] = []
    /// Bumped on every start/stop; worker results from another generation are discarded.
    private var generation = 0
    private(set) var isTracking = false

    init(accessibilityService: AccessibilityProviding,
         mruTracker: MRUTracking,
         registrar: AXObserverRegistering = SystemAXObserverRegistrar(),
         runningAppPIDs: @escaping () -> [pid_t] = WindowTracker.regularAppPIDs,
         notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
         worker: @escaping WorkExecutor = { WindowTracker.axQueue.async(execute: $0) },
         main: @escaping WorkExecutor = { DispatchQueue.main.async(execute: $0) }) {
        self.accessibilityService = accessibilityService
        self.mruTracker = mruTracker
        self.registrar = registrar
        self.runningAppPIDs = runningAppPIDs
        self.notificationCenter = notificationCenter
        self.worker = worker
        self.main = main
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

    var observedPIDs: Set<pid_t> { Set(axObservers.keys) }

    // MARK: - WindowTrackingService

    /// Idempotent: a second call while tracking does nothing.
    func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        generation += 1
        observeWorkspace()
        installAXObservers(for: runningAppPIDs())
    }

    /// Removes every workspace observer by its token and every AX observer.
    func stopTracking() {
        workspaceTokens.forEach { notificationCenter.removeObserver($0) }
        workspaceTokens.removeAll()
        for pid in Array(axObservers.keys) {
            removeAXObserver(for: pid)
        }
        pendingRegistrations.removeAll()
        generation += 1
        isTracking = false
    }

    /// AX observers cannot register before the Accessibility grant: re-arm them for all running apps.
    func accessibilityGranted() {
        guard isTracking else { return }
        installAXObservers(for: runningAppPIDs())
    }

    // MARK: - Workspace notifications (TRACK-02..05, TRACK-08)

    private func observeWorkspace() {
        workspaceTokens.append(notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = Self.app(in: notification) else { return }
            self?.appActivated(pid: app.processIdentifier)
        })
        workspaceTokens.append(notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = Self.app(in: notification) else { return }
            self?.appLaunched(pid: app.processIdentifier, isRegular: app.activationPolicy == .regular)
        })
        workspaceTokens.append(notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = Self.app(in: notification) else { return }
            self?.appTerminated(pid: app.processIdentifier)
        })
    }

    private static func app(in notification: Notification) -> NSRunningApplication? {
        notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    /// Promotes the app's focused window; also arms its AX observer if an earlier attempt failed
    /// (apps that just launched often reject AX registration until they finish launching).
    func appActivated(pid: pid_t) {
        installAXObservers(for: [pid])
        let service = accessibilityService
        promoteOnMain {
            guard let focused = service.focusedWindow(for: pid) else { return nil }
            return service.windowID(for: focused)
        }
    }

    func appLaunched(pid: pid_t, isRegular: Bool) {
        guard isRegular else { return }
        installAXObservers(for: [pid])
    }

    func appTerminated(pid: pid_t) {
        removeAXObserver(for: pid)
    }

    // MARK: - AXObserver (TRACK-01, TRACK-06)

    /// Registers on the worker (timeout applied first), attaches on main. Only a successful
    /// registration is kept, so a failed attempt is retried on the next grant/activation.
    private func installAXObservers(for pids: [pid_t]) {
        let targets = pids.filter {
            $0 != selfPID && axObservers[$0] == nil && !pendingRegistrations.contains($0)
        }
        guard !targets.isEmpty else { return }
        pendingRegistrations.formUnion(targets)

        let expected = generation
        let context = Unmanaged.passUnretained(self).toOpaque()
        let service = accessibilityService
        let registrar = self.registrar
        let worker = self.worker
        worker { [main = self.main] in
            service.applyMessagingTimeoutIfNeeded()
            let results = targets.map { ($0, registrar.register(pid: $0, context: context)) }
            main { [weak self] in
                guard let self = self else {
                    Self.discard(results, registrar: registrar, worker: worker)
                    return
                }
                self.finishRegistration(results, generation: expected)
            }
        }
    }

    private func finishRegistration(_ results: [(pid_t, AnyObject?)], generation expected: Int) {
        var stale: [(pid_t, AnyObject?)] = []
        for (pid, observer) in results {
            pendingRegistrations.remove(pid)
            guard let observer = observer else { continue }
            if expected == generation && isTracking && axObservers[pid] == nil {
                registrar.attach(observer)
                axObservers[pid] = observer
            } else {
                stale.append((pid, observer))
            }
        }
        Self.discard(stale, registrar: registrar, worker: worker)
    }

    private static func discard(_ results: [(pid_t, AnyObject?)], registrar: AXObserverRegistering,
                                worker: WorkExecutor) {
        let observers = results.compactMap { pid, observer in observer.map { (pid, $0) } }
        guard !observers.isEmpty else { return }
        worker {
            observers.forEach { registrar.unregister($0.1, pid: $0.0) }
        }
    }

    private func removeAXObserver(for pid: pid_t) {
        guard let observer = axObservers.removeValue(forKey: pid) else { return }
        registrar.detach(observer)
        let registrar = self.registrar
        worker { registrar.unregister(observer, pid: pid) }
    }

    // MARK: - AXObserver Callback Handler

    func handleFocusedWindowChanged(_ element: AXUIElement) {
        let service = accessibilityService
        promoteOnMain { service.windowID(for: element) }
    }

    /// Resolves a window ID on the worker, then promotes it in MRU on main (same tracking generation).
    private func promoteOnMain(_ resolve: @escaping () -> CGWindowID?) {
        let expected = generation
        worker { [main = self.main] in
            guard let windowID = resolve() else { return }
            main { [weak self] in
                guard let self = self, self.generation == expected else { return }
                self.mruTracker.promoteToFront(windowID: windowID)
            }
        }
    }
}

// MARK: - System registrar

/// Real AX registration. register/unregister perform IPC with the target app; attach/detach
/// add or remove the observer's source on the main run loop.
final class SystemAXObserverRegistrar: AXObserverRegistering {

    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject? {
        var observer: AXObserver?
        guard AXObserverCreate(pid, windowTrackerAXCallback, &observer) == .success,
              let observer = observer else { return nil }

        let axApp = AXUIElementCreateApplication(pid)
        let result = AXObserverAddNotification(observer, axApp,
                                               kAXFocusedWindowChangedNotification as CFString, context)
        guard result == .success || result == .notificationAlreadyRegistered else { return nil }
        return observer
    }

    func attach(_ observer: AnyObject) {
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(Self.axObserver(observer)), .commonModes)
    }

    func detach(_ observer: AnyObject) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(Self.axObserver(observer)),
                              .commonModes)
    }

    func unregister(_ observer: AnyObject, pid: pid_t) {
        let axApp = AXUIElementCreateApplication(pid)
        AXObserverRemoveNotification(Self.axObserver(observer), axApp, kAXFocusedWindowChangedNotification as CFString)
    }

    private static func axObserver(_ object: AnyObject) -> AXObserver {
        // Force cast safe: only AXObservers created in register(pid:context:) reach this registrar
        object as! AXObserver // swiftlint:disable:this force_cast
    }
}

// MARK: - C Callback

private func windowTrackerAXCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo = userInfo else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(userInfo).takeUnretainedValue()
    tracker.handleFocusedWindowChanged(element)
}
