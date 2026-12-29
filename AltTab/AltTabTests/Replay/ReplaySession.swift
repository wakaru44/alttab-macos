import Cocoa
import ApplicationServices
@testable import AltTab

private final class NoThumbnails: ThumbnailCapturing {
    func captureThumbnails(for windows: [WindowInfo], completion: @escaping ([WindowInfo]) -> Void) {}
    func cancelCapture() {}
    func forget(windowIDs: Set<CGWindowID>) {}
}

/// Plays one trace through the real `WindowStore`, `WindowTracker` and `WindowSwitcher` (08-01, 08-02): the store
/// starts from the trace's first checkpoint, the facts and control seams answer from the recorded calls, inputs
/// (notifications, switch requests) arrive at their recorded virtual times, and every lane runs on one virtual
/// scheduler.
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

    /// A switch report as replay saw it, with the control writes that switch made.
    struct Report {
        let window: CGWindowID
        let outcome: String
        let writes: [String]
        /// Session requests: the element token and placement the switcher received. Recorded requests: what the store
        /// held when the request arrived. nil: no element.
        var offered: String?
        var placement: String?
    }

    /// How a recorded switch request reaches the switcher (08-11).
    enum Requests: String, Decodable {
        /// Through the production session: `SwitcherViewModel` opens when the recorded switcher opened and confirms the
        /// window at the request, from the list it read then, so the switcher gets what our code hands over. A request
        /// without a recorded open (reconstructed and cut traces) opens at the request.
        case session
        /// The recorded element and placement, straight to the switcher: isolates what macOS did with them.
        case recorded
    }

    private enum Input {
        case notification(TraceNotification)
        case switchRequest(TraceSwitch)

        var tNs: UInt64 {
            switch self {
            case .notification(let line): return line.tNs
            case .switchRequest(let line): return line.tNs
            }
        }

        var seq: Int {
            switch self {
            case .notification(let line): return line.seq
            case .switchRequest(let line): return line.seq
            }
        }
    }

    let header: TraceHeader?
    let scheduler: VirtualScheduler
    let elements = ReplayElements()
    let store: WindowStore
    let answers: ReplayAnswers
    let facts: ReplayWindowFacts
    let control: ReplayWindowControl
    private(set) var tracker: WindowTracker!
    private(set) var switcher: WindowSwitcher!
    /// Windows the store removed, in order (evidence for `never_removed`).
    private(set) var removed: [CGWindowID] = []
    /// Windows a session request asked for that the switcher did not list.
    private(set) var notListed: [CGWindowID] = []
    /// Switch reports, in order.
    private(set) var reports: [Report] = []
    /// The tracker's and switcher's event log, as the event log would have it.
    private(set) var log: [String] = []

    private let checkpoint: TraceCheckpoint
    private let inputs: [Input]
    private let requests: Requests
    /// The session opened by the last `switcherOpened`, until its request.
    private var open: SwitcherViewModel?
    /// What each request offered, oldest first per window, claimed by its report.
    private var offered: [CGWindowID: [(element: String?, placement: String?)]] = [:]
    private var nextInput = 0
    private let workspaceCenter = NotificationCenter()
    private let appCenter = NotificationCenter()

    init(lines: [TraceLine], requests: Requests = .recorded) throws {
        self.requests = requests
        header = lines.lazy.compactMap { line -> TraceHeader? in
            if case .header(let header) = line { return header }
            return nil
        }.first
        guard let start = lines.firstIndex(where: { if case .checkpoint = $0 { return true } else { return false } }),
              case .checkpoint(let checkpoint) = lines[start] else { throw SetupError.noCheckpoint }
        guard ["start", "resume"].contains(checkpoint.tracker) else {
            throw SetupError.unsupportedTrackerMode(checkpoint.tracker)
        }
        self.checkpoint = checkpoint
        let after = lines[(start + 1)...]
        let calls = after.compactMap { line -> TraceCall? in
            if case .call(let call) = line { return call }
            return nil
        }
        inputs = after.compactMap { line -> Input? in
            switch line {
            case .notif(let notification): return .notification(notification)
            case .switchStep(let step) where step.phase == "request": return .switchRequest(step)
            default: return nil
            }
        }.sorted { ($0.tNs, $0.seq) < ($1.tNs, $1.seq) }

        let scheduler = VirtualScheduler(startNs: checkpoint.tNs)
        self.scheduler = scheduler
        let clock = EvidenceClock(startingAt: checkpoint.clock)
        store = WindowStore(tree: checkpoint.tree.windowTree(element: elements.element), clock: clock)
        var boundary: () -> UInt64 = { .max }
        answers = ReplayAnswers(calls: calls, now: { scheduler.nowNs }, boundary: { boundary() },
                                advance: { scheduler.advance(to: $0) })
        facts = ReplayWindowFacts(answers: answers, elements: elements, clock: clock)
        control = ReplayWindowControl(answers: answers, elements: elements)
        boundary = { [unowned self] in self.boundary() }
        store.onWindowsRemoved = { [unowned self] ids in self.removed += ids.sorted() }
        let log: (String) -> Void = { [unowned self] line in self.log.append(line) }
        tracker = WindowTracker(accessibilityService: MockAccessibilityService(), store: store,
                                registrar: MockAXObserverRegistrar(), facts: facts,
                                runningAppPIDs: { [unowned self] in self.facts.runningAppPIDs() },
                                notificationCenter: workspaceCenter, appCenter: appCenter, log: log,
                                scheduler: scheduler)
        switcher = WindowSwitcher(control: control, log: log, scheduler: scheduler,
                                  onAppFallback: { [unowned self] pid in self.tracker.rescan(pid: pid) })
        scheduler.onSleep = { [unowned self] now in self.injectInputs(upTo: now) }
        switcher.onSwitch = { [unowned self] event in
            switch event {
            case .requested(let window):
                self.offered[window.windowID, default: []].append(self.offer(window))
            case .reported(let window, let report):
                let offer = self.claimOffered(window.windowID)
                self.reports.append(Report(window: window.windowID, outcome: TraceEncoder.name(report.outcome),
                                           writes: self.control.claimWrites(pid: window.ownerPID),
                                           offered: offer?.element, placement: offer?.placement))
            }
        }
    }

    private func offer(_ window: WindowInfo) -> (element: String?, placement: String?) {
        guard requests == .recorded else {
            return (window.axElement.flatMap(elements.token), TraceEncoder.name(window.placement))
        }
        let tree = store.snapshot
        return (tree.windows[window.windowID]?.membership.element.flatMap(elements.token),
                tree.placement(of: window.windowID).map(TraceEncoder.name))
    }

    /// The offer of the oldest unreported request for this window.
    private func claimOffered(_ window: CGWindowID) -> (element: String?, placement: String?)? {
        guard var queue = offered[window], !queue.isEmpty else { return nil }
        let offer = queue.removeFirst()
        offered[window] = queue
        return offer
    }

    /// Opens a session as the app does: it reads the store, then runs `onOpen`.
    private func openSession(onOpen: @escaping () -> Void = {}) -> SwitcherViewModel {
        let session = SwitcherViewModel(store: store, thumbnailCapture: NoThumbnails(), switcher: switcher,
                                        onOpen: onOpen, main: scheduler.executor(.main))
        session.activate()
        return session
    }

    private func requestThroughSession(_ id: CGWindowID) {
        let session = open ?? openSession()
        open = nil
        guard let index = session.windows.firstIndex(where: { $0.windowID == id }) else {
            notListed.append(id)
            return
        }
        session.confirmSelection(at: index)
    }

    /// The next input or scheduled work strictly after virtual now: answers before it belong to the current work.
    private func boundary() -> UInt64 {
        let now = scheduler.nowNs
        let input = inputs.dropFirst(nextInput).first { $0.tNs > now }?.tNs
        return [input, scheduler.nextDue(after: now)].compactMap { $0 }.min() ?? .max
    }

    /// Plays the whole trace, then drains pending work (settle scans). Returns false on a runaway loop.
    @discardableResult
    func play() -> Bool {
        if checkpoint.tracker == "resume" { tracker.resumeTracking() } else { tracker.startTracking() }
        while nextInput < inputs.count {
            let time = inputs[nextInput].tNs
            guard scheduler.run(until: time) else { return false }
            // Work run until then may have slept past this input and delivered it already (`onSleep`).
            injectInputs(upTo: time)
        }
        let drained = scheduler.drain()
        tracker.stopTracking()
        return drained
    }

    /// Inputs due by `now`, delivered while a lane sleeps (main runs concurrently in the app).
    private func injectInputs(upTo now: UInt64) {
        while nextInput < inputs.count, inputs[nextInput].tNs <= now {
            let input = inputs[nextInput]
            nextInput += 1
            inject(input)
        }
    }

    private func inject(_ input: Input) {
        switch input {
        case .switchRequest(let step) where requests == .session:
            requestThroughSession(step.window)
        case .switchRequest(let step):
            var window = WindowInfo(windowID: step.window, ownerPID: step.pid, ownerName: "", windowTitle: "",
                                    bounds: .zero, placement: TraceEncoder.placement(step.placement))
            window.axElement = step.element.map(elements.element)
            let store = self.store
            switcher.switchTo(window, onFronted: {}) { report in store.recordSwitch(report, for: window) }
        case .notification(let notification):
            inject(notification)
        }
    }

    private func inject(_ notification: TraceNotification) {
        let pid = notification.pid ?? 0
        switch notification.name {
        // Space, wake and display changes go through the tracker's real notification wiring.
        case .activeSpaceDidChange:
            workspaceCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        case .didWake:
            workspaceCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        case .screenParameters:
            appCenter.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // App notifications carry an NSRunningApplication, which a recorded PID cannot be turned back into:
        // they enter where the handlers send them, `receive`.
        case .didActivateApplication: tracker.receive(.activated(pid))
        case .didLaunchApplication: tracker.receive(.launched(pid, regular: notification.regular ?? true))
        case .didTerminateApplication: tracker.receive(.terminated(pid))
        case .didHideApplication: tracker.receive(.hidden(pid, true))
        case .didUnhideApplication: tracker.receive(.hidden(pid, false))
        case .switcherOpened where requests == .session:
            open = openSession { [unowned self] in self.tracker.receive(.switcherOpened) }
        case .switcherOpened: tracker.receive(.switcherOpened)
        case .axNotification:
            guard let kind = AXWindowNotification.allCases.first(where: { "\($0)" == notification.axName }),
                  let token = notification.element else {
                log.append("replay: unknown AX notification \(notification.axName ?? "nil")")
                return
            }
            tracker.receive(.axNotification(kind, elements.element(token), pid))
        }
    }
}
