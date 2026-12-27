import Cocoa
import ApplicationServices
@testable import AltTab

/// Plays one trace through the real `WindowStore` and `WindowTracker` (08-01): the store starts from the trace's
/// checkpoint, the facts seam answers from the recorded calls, notifications arrive at their recorded virtual times,
/// and every lane runs on one virtual scheduler.
final class ReplaySession {

    enum SetupError: Error, CustomStringConvertible {
        case noCheckpoint
        case unsupportedTrackerMode(String)

        var description: String {
            switch self {
            case .noCheckpoint: return "trace has no checkpoint line"
            case .unsupportedTrackerMode(let mode): return "checkpoint tracker mode '\(mode)' is not supported"
            }
        }
    }

    let header: TraceHeader?
    let scheduler: VirtualScheduler
    let elements = ReplayElements()
    let store: WindowStore
    let facts: ReplayWindowFacts
    private(set) var tracker: WindowTracker!
    /// Windows the store removed, in order (evidence for `never_removed`).
    private(set) var removed: [CGWindowID] = []
    /// The tracker's event log, as `/tmp/alttab-events.log` would have it.
    private(set) var log: [String] = []

    private let checkpoint: TraceCheckpoint
    private let notifications: [TraceNotification]
    private var nextNotification = 0
    private let workspaceCenter = NotificationCenter()
    private let appCenter = NotificationCenter()

    init(lines: [TraceLine]) throws {
        header = lines.lazy.compactMap { line -> TraceHeader? in
            if case .header(let header) = line { return header }
            return nil
        }.first
        guard let start = lines.firstIndex(where: { if case .checkpoint = $0 { return true } else { return false } }),
              case .checkpoint(let checkpoint) = lines[start] else { throw SetupError.noCheckpoint }
        guard checkpoint.tracker == "start" else { throw SetupError.unsupportedTrackerMode(checkpoint.tracker) }
        self.checkpoint = checkpoint
        let after = lines[(start + 1)...]
        let calls = after.compactMap { line -> TraceCall? in
            if case .call(let call) = line { return call }
            return nil
        }
        notifications = after.compactMap { line -> TraceNotification? in
            if case .notif(let notification) = line { return notification }
            return nil
        }.sorted { ($0.tNs, $0.seq) < ($1.tNs, $1.seq) }

        let scheduler = VirtualScheduler(startNs: checkpoint.tNs)
        self.scheduler = scheduler
        let clock = EvidenceClock(startingAt: checkpoint.clock)
        store = WindowStore(tree: checkpoint.tree.windowTree(element: elements.element), clock: clock)
        var boundary: () -> UInt64 = { .max }
        facts = ReplayWindowFacts(calls: calls, elements: elements, clock: clock,
                                  now: { scheduler.nowNs }, boundary: { boundary() })
        boundary = { [unowned self] in self.boundary() }
        store.onWindowsRemoved = { [unowned self] ids in self.removed += ids.sorted() }
        tracker = WindowTracker(accessibilityService: MockAccessibilityService(), store: store,
                                registrar: MockAXObserverRegistrar(), facts: facts,
                                runningAppPIDs: { [unowned self] in self.facts.runningAppPIDs() },
                                notificationCenter: workspaceCenter, appCenter: appCenter,
                                log: { [unowned self] line in self.log.append(line) }, scheduler: scheduler)
    }

    /// The next input or scheduled work strictly after virtual now: answers before it belong to the current work.
    private func boundary() -> UInt64 {
        let now = scheduler.nowNs
        let input = notifications[nextNotification...].first { $0.tNs > now }?.tNs
        return [input, scheduler.nextDue(after: now)].compactMap { $0 }.min() ?? .max
    }

    /// Plays the whole trace, then drains pending work (settle scans). Returns false on a runaway loop.
    @discardableResult
    func play() -> Bool {
        tracker.startTracking()
        while nextNotification < notifications.count {
            let notification = notifications[nextNotification]
            guard scheduler.run(until: notification.tNs) else { return false }
            nextNotification += 1
            inject(notification)
        }
        let drained = scheduler.drain()
        tracker.stopTracking()
        return drained
    }

    private func inject(_ notification: TraceNotification) {
        let pid = notification.pid ?? 0
        switch notification.name {
        case .activeSpaceDidChange:
            workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        case .didWake:
            workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        case .screenParameters:
            appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // App notifications carry an NSRunningApplication, which a recorded PID cannot be turned back into:
        // they enter at the tracker's handler for that notification.
        case .didActivateApplication: tracker.appActivated(pid: pid)
        case .didLaunchApplication: tracker.appLaunched(pid: pid, isRegular: notification.regular ?? true)
        case .didTerminateApplication: tracker.appTerminated(pid: pid)
        case .didHideApplication: tracker.appHidden(pid: pid, true)
        case .didUnhideApplication: tracker.appHidden(pid: pid, false)
        case .axNotification:
            guard let kind = AXWindowNotification.allCases.first(where: { "\($0)" == notification.axName }),
                  let token = notification.element else {
                log.append("replay: unknown AX notification \(notification.axName ?? "nil")")
                return
            }
            tracker.handle(kind, element: elements.element(token), pid: pid)
        }
    }
}
