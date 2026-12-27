import Cocoa
import ApplicationServices

/// The AX window notifications AltTab listens to, per app (registered on the application element).
enum AXWindowNotification: CaseIterable {
    case focusedWindowChanged
    case windowCreated
    case windowMiniaturized
    case windowDeminiaturized
    case titleChanged
    case elementDestroyed

    /// The AX notification name.
    var name: String {
        switch self {
        case .focusedWindowChanged: return kAXFocusedWindowChangedNotification
        case .windowCreated: return kAXWindowCreatedNotification
        case .windowMiniaturized: return kAXWindowMiniaturizedNotification
        case .windowDeminiaturized: return kAXWindowDeminiaturizedNotification
        case .titleChanged: return kAXTitleChangedNotification
        case .elementDestroyed: return kAXUIElementDestroyedNotification
        }
    }

    init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = match
    }
}

/// Registers per-app AX observers (system AX in the app, a stub in tests).
/// `register` and `unregister` talk to the target app (IPC, may wait for an AX timeout): call them on
/// a worker. `attach` and `detach` only touch the main run loop: call them on main.
protocol AXObserverRegistering: AnyObject {
    /// Creates an observer for `pid` with every `AXWindowNotification`, calling back with `context`.
    /// Returns nil when registration fails (e.g. Accessibility not granted yet, app not ready).
    /// `context` is an unretained pointer to the `AppObservers`, handed back to the C callback.
    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject?
    /// Adds the observer's run-loop source to the main run loop (main thread).
    func attach(_ observer: AnyObject)
    /// Removes the observer's run-loop source from the main run loop (main thread).
    func detach(_ observer: AnyObject)
    /// Removes the notifications from the app (worker; IPC).
    func unregister(_ observer: AnyObject, pid: pid_t)
}

/// Keeps one AX observer alive per observed app: apps go in, notifications come out (ARCH-DEEPEN C4).
///
/// Owns the observer table, the in-flight registrations and the generation that discards late worker
/// results. Registration IPC runs on `worker` (06-05 F5: a hung app never stalls the main run loop that hosts
/// the hotkey tap); the table and run-loop attachment stay on main. Notifications are delivered on main.
final class AppObservers {

    /// Called on main for every notification of an observed app: kind, element, owning pid.
    var onNotification: ((AXWindowNotification, AXUIElement, pid_t) -> Void)?

    private let registrar: AXObserverRegistering
    private let applyTimeout: () -> Void
    private let worker: WorkExecutor
    private let main: WorkExecutor
    // AltTab never observes itself: its own panel and settings windows must not reach the store.
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    // Main-thread only. An entry exists only after a registration succeeded and was attached.
    private var observers: [pid_t: AnyObject] = [:]
    // Pids whose registration is in flight on the worker; prevents duplicate registrations.
    /// Registrations in flight, each with its own token (07-12): `forget` cancels one, and a stale completion
    /// (cancelled, or superseded by a newer registration of the same pid) neither attaches nor clears the marker.
    private var pending: [pid_t: Int] = [:]
    private var nextToken = 0
    /// Bumped on every start/stop; worker results from another generation are discarded.
    private var generation = 0
    private(set) var isActive = false

    /// - Parameters:
    ///   - registrar: Creates and attaches AX observers.
    ///   - applyTimeout: Applies the AX messaging timeout; run on the worker before each registration batch.
    ///   - worker: Runs registration IPC off main.
    ///   - main: Runs table changes on main.
    init(registrar: AXObserverRegistering, applyTimeout: @escaping () -> Void,
         worker: @escaping WorkExecutor, main: @escaping WorkExecutor) {
        self.registrar = registrar
        self.applyTimeout = applyTimeout
        self.worker = worker
        self.main = main
    }

    deinit {
        stop()
    }

    /// PIDs that currently have an attached observer.
    var observedPIDs: Set<pid_t> { Set(observers.keys) }

    /// Starts a generation. Idempotent.
    func start() {
        guard !isActive else { return }
        isActive = true
        generation += 1
    }

    /// Removes every observer and discards registrations in flight.
    func stop() {
        for pid in Array(observers.keys) { forget(pid: pid) }
        pending.removeAll()
        generation += 1
        isActive = false
    }

    /// Observes the apps that are not observed yet. A failed registration is not kept, so a later call
    /// (grant, activation) retries it.
    func observe(pids: [pid_t]) {
        guard isActive else { return }
        let pids = pids.filter { $0 != selfPID && observers[$0] == nil && pending[$0] == nil }
        guard !pids.isEmpty else { return }
        let targets = pids.map { pid -> (pid_t, Int) in
            nextToken += 1
            pending[pid] = nextToken
            return (pid, nextToken)
        }

        let expected = generation
        let context = Unmanaged.passUnretained(self).toOpaque()
        let registrar = self.registrar
        let worker = self.worker
        worker { [main = self.main, applyTimeout = self.applyTimeout] in
            applyTimeout()
            let results = targets.map { pid, token in
                Registration(pid: pid, token: token, observer: registrar.register(pid: pid, context: context))
            }
            main { [weak self] in
                guard let self = self else {
                    Self.discard(results.map { ($0.pid, $0.observer) }, registrar: registrar, worker: worker)
                    return
                }
                self.finish(results, generation: expected)
            }
        }
    }

    /// Stops observing one app: detach on main first (no more callbacks), unregister on the worker (IPC).
    func forget(pid: pid_t) {
        pending.removeValue(forKey: pid)   // a registration still in flight is cancelled: it will not attach
        guard let observer = observers.removeValue(forKey: pid) else { return }
        registrar.detach(observer)
        let registrar = self.registrar
        worker { registrar.unregister(observer, pid: pid) }
    }

    /// Entry point of the C callback (main run loop). Unknown notification names are ignored.
    func handle(name: String, element: AXUIElement) {
        guard let kind = AXWindowNotification(name: name) else { return }
        var pid: pid_t = 0
        _ = AXUIElementGetPid(element, &pid)   // local, no IPC
        deliver(kind, element: element, pid: pid)
    }

    /// Delivers a notification (tests call this directly with a known pid).
    func deliver(_ kind: AXWindowNotification, element: AXUIElement, pid: pid_t) {
        guard isActive else { return }
        onNotification?(kind, element, pid)
    }

    // MARK: - Private

    /// One registration result: the app, its token, the observer (nil when registration failed).
    private struct Registration {
        let pid: pid_t
        let token: Int
        let observer: AnyObject?
    }

    private func finish(_ results: [Registration], generation expected: Int) {
        var stale: [(pid_t, AnyObject?)] = []
        for result in results {
            let (pid, observer) = (result.pid, result.observer)
            let current = pending[pid] == result.token
            if current { pending.removeValue(forKey: pid) }
            guard let observer = observer else { continue }
            if current && expected == generation && isActive && observers[pid] == nil {
                registrar.attach(observer)
                observers[pid] = observer
            } else {
                stale.append((pid, observer))
            }
        }
        Self.discard(stale, registrar: registrar, worker: worker)
    }

    // Observers that lost the race (stopped, restarted, or gone) are unregistered on the worker.
    private static func discard(_ results: [(pid_t, AnyObject?)], registrar: AXObserverRegistering,
                                worker: WorkExecutor) {
        let live = results.compactMap { pid, observer in observer.map { (pid, $0) } }
        guard !live.isEmpty else { return }
        worker { live.forEach { registrar.unregister($0.1, pid: $0.0) } }
    }
}

// MARK: - System registrar

/// Real AX registration of every `AXWindowNotification` on the application element. register/unregister
/// perform IPC with the target app; attach/detach add or remove the source on the main run loop.
final class SystemAXObserverRegistrar: AXObserverRegistering {

    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject? {
        var observer: AXObserver?
        guard AXObserverCreate(pid, appObserversAXCallback, &observer) == .success,
              let observer = observer else { return nil }

        let axApp = AXUIElementCreateApplication(pid)
        var anyAdded = false
        // Best effort per notification: some apps do not support every one; reconciliation covers the gaps.
        for kind in AXWindowNotification.allCases {
            let result = AXObserverAddNotification(observer, axApp, kind.name as CFString, context)
            anyAdded = anyAdded || result == .success || result == .notificationAlreadyRegistered
        }
        return anyAdded ? observer : nil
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
        for kind in AXWindowNotification.allCases {
            AXObserverRemoveNotification(Self.axObserver(observer), axApp, kind.name as CFString)
        }
    }

    private static func axObserver(_ object: AnyObject) -> AXObserver {
        // Force cast safe: only AXObservers created in register(pid:context:) reach this registrar
        object as! AXObserver // swiftlint:disable:this force_cast
    }
}

// MARK: - C Callback

// `userInfo` is the unretained AppObservers passed at registration; safe because it detaches and unregisters
// every observer before it is released (`deinit` calls `stop`).
private func appObserversAXCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo = userInfo else { return }
    let observers = Unmanaged<AppObservers>.fromOpaque(userInfo).takeUnretainedValue()
    observers.handle(name: notification as String, element: element)
}
