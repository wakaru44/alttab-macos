import Foundation

/// Where work of the tracker and the switcher runs.
enum SchedulerLane {
    /// The main run loop (store sends, UI, the hotkey tap).
    case main
    /// The tracker's serial AX queue (`WindowTracker.axQueue`).
    case tracker
    /// The CG liveness pass (a utility queue: never queued behind AX IPC).
    case liveness
    /// The switch queue (`WindowSwitcher.queue`).
    case switcher
}

/// Time and execution places, as one seam (08-01). The app uses GCD and the wall clock (`DispatchScheduler`); replay
/// uses a virtual clock that drains one serial executor, so real tracker and switcher code runs deterministically.
protocol Scheduling: AnyObject {
    /// The current time.
    func now() -> Date
    /// Blocks the calling lane (switch polls); a virtual clock advances instead.
    func sleep(_ interval: TimeInterval)
    /// Runs work on a lane as soon as possible.
    func executor(_ lane: SchedulerLane) -> WorkExecutor
    /// Runs work on a lane once `delay` has passed.
    func after(_ delay: TimeInterval, on lane: SchedulerLane) -> WorkExecutor
}

/// The app's scheduler: the queues and clock the tracker and switcher always used. Stateless, so Sendable.
final class DispatchScheduler: Scheduling, Sendable {

    static let shared = DispatchScheduler()

    func now() -> Date { Date() }

    func sleep(_ interval: TimeInterval) {
        Thread.sleep(forTimeInterval: interval)
    }

    func executor(_ lane: SchedulerLane) -> WorkExecutor {
        let queue = Self.queue(lane)
        return { queue.asyncHandOff($0) }
    }

    func after(_ delay: TimeInterval, on lane: SchedulerLane) -> WorkExecutor {
        let queue = Self.queue(lane)
        return { queue.asyncAfterHandOff(deadline: .now() + delay, $0) }
    }

    private static func queue(_ lane: SchedulerLane) -> DispatchQueue {
        switch lane {
        case .main: return .main
        case .tracker: return WindowTracker.axQueue
        case .liveness: return .global(qos: .utility)
        case .switcher: return WindowSwitcher.queue
        }
    }
}

// MARK: - Built from a scheduler

extension WindowTracker {
    /// The same tracker with every executor taken from one scheduler (replay passes a virtual one, 08-01).
    convenience init(accessibilityService: AccessibilityProviding, store: WindowStoring,
                     registrar: AXObserverRegistering, facts: WindowFactsProviding,
                     runningAppPIDs: @escaping () -> [pid_t], notificationCenter: NotificationCenter,
                     appCenter: NotificationCenter, log: @escaping (String) -> Void, scheduler: Scheduling) {
        self.init(accessibilityService: accessibilityService, store: store, registrar: registrar, facts: facts,
                  runningAppPIDs: runningAppPIDs, notificationCenter: notificationCenter, appCenter: appCenter,
                  worker: scheduler.executor(.tracker), liveness: scheduler.executor(.liveness),
                  settle: scheduler.after(Self.settleDelay, on: .main), log: log, main: scheduler.executor(.main))
    }
}

extension WindowSwitcher {
    /// The same switcher with its queues and clock taken from one scheduler (replay passes a virtual one, 08-01).
    convenience init(control: WindowControlling, log: @escaping (String) -> Void, timing: Timing = Timing(),
                     scheduler: Scheduling, onAppFallback: @escaping (pid_t) -> Void = { _ in }) {
        self.init(control: control, log: log, queue: scheduler.executor(.switcher), main: scheduler.executor(.main),
                  timing: timing, sleep: scheduler.sleep, now: scheduler.now, onAppFallback: onAppFallback)
    }
}
