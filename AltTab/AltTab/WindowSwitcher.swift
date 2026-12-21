import Cocoa
import ApplicationServices

// MARK: - Outcome

/// What a switch achieved, as observed afterwards (07-09: never assumed from a submitted request).
/// The store records focus only for `.switched`.
enum SwitchOutcome: Equatable {
    /// The exact window was seen focused by its app, front, on screen, with its Space visible.
    case switched
    /// The app came forward but the exact window was not observed in front (or only app-level actions ran).
    case appOnly
    /// The requests ran but neither the window nor its app was observed in front within the deadline.
    case unverified
    /// A newer switch started before this one finished; it stopped without touching recency.
    case superseded
    /// Nothing could be attempted.
    case failed(SwitchFailure)
}

enum SwitchFailure: Equatable {
    case appGone
    case unminimizeRefused
    case activationRefused
}

/// Result of the SkyLight step.
enum FocusAttempt: Equatable {
    /// Symbols missing or the process has no PSN: the public path runs instead.
    case unavailable
    /// The SkyLight sequence ran; `detail` holds its raw result codes (they do not gate the switch).
    case ran(detail: String)
}

/// One sample of where focus and presentation are after a switch request.
struct SwitchObservation: Equatable {
    var frontPID: pid_t?
    var focusedWindow: CGWindowID?
    var mainWindow: CGWindowID?
    /// The window server shows the window on screen.
    var onScreen: Bool
    /// Another app's normal window covers most of it.
    var covered: Bool
    var visibleSpaces: [UInt64] = []
    var windowSpaces: [UInt64] = []

    /// nil when the window's Spaces are unknown.
    var spaceVisible: Bool? {
        windowSpaces.isEmpty ? nil : !Set(windowSpaces).isDisjoint(with: visibleSpaces)
    }

    /// Exact window focused by the right app, on screen, its Space (when known) visible.
    func landed(_ windowID: CGWindowID, pid: pid_t) -> Bool {
        frontPID == pid && focusedWindow == windowID && onScreen && spaceVisible != false
    }

    var summary: String {
        "front=\(frontPID.map(String.init) ?? "nil") focused=\(focusedWindow.map(String.init) ?? "nil") "
            + "main=\(mainWindow.map(String.init) ?? "nil") onScreen=\(onScreen) covered=\(covered) "
            + "spaces=\(windowSpaces) visible=\(visibleSpaces)"
    }
}

// MARK: - Seams

/// The system side of a switch: app control, AX reads and writes, SkyLight, observation. Every call may block
/// (AX timeout, IPC): the switch calls it on its own serial queue, never on main.
protocol WindowControlling: AnyObject {
    func isRunning(_ pid: pid_t) -> Bool
    /// Live Cmd-H state (never the cached placement).
    func isAppHidden(_ pid: pid_t) -> Bool
    @discardableResult func unhide(_ pid: pid_t) -> Bool
    /// Public activation; used only when SkyLight is unavailable.
    func activate(_ pid: pid_t) -> Bool
    /// App-level fallback for windows without an AX element (e.g. Steam/CEF): reopen the app like a Dock click
    /// (restores a minimized window), else activate all its windows. Returns whether a request was made.
    func reopen(_ pid: pid_t) -> Bool
    /// Reacquires the window's AX element: AXWindows, then focused/main window, then remote-token discovery.
    func acquireElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement?
    /// The element's current CGWindowID; nil when the element is stale.
    func windowID(of element: AXUIElement) -> CGWindowID?
    /// The PID AX reports for the element (can differ from the CG owner, e.g. helper processes).
    func elementPID(_ element: AXUIElement) -> pid_t?
    /// Live `kAXMinimized`.
    func isMinimized(_ element: AXUIElement) -> Bool
    func unminimize(_ element: AXUIElement) -> Bool
    /// SkyLight: front exactly this window by ID and make it key (switches Space, fullscreen included).
    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt
    /// `kAXRaiseAction` only.
    @discardableResult func raise(_ element: AXUIElement) -> Bool
    /// Samples focus, presentation and Spaces for the window.
    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation
}

/// Switches to one window. Asynchronous: the outcome is delivered on main once observed.
protocol WindowSwitching: AnyObject {
    func switchTo(_ window: WindowInfo, completion: @escaping (SwitchOutcome) -> Void)
}

// MARK: - Switch

/// One switch for every placement, in alt-tab-macos order (`Window.focus` / `applyFocus`, local upstream copy in
/// `.planning/foreman/work/codex-switch/upstream/Window.swift`), corrected per 07-CODEX-SWITCH-REVIEW:
/// 1. preflight: live PID; validate or reacquire the AX element; read live hidden and minimized state; current ID;
/// 2. restore first: unhide, then unminimize, each awaited (bounded); refresh the ID;
/// 3. SkyLight front by exact ID + make-key, then AXRaise (stale element: reacquire and raise again);
/// 4. verify: exact window focused by its app, on screen, Space visible; re-raise once if covered; one more
///    SkyLight round if it never showed; windows without an element fall back to reopening the app.
/// Only an observed landing is `.switched`. A newer switch supersedes a pending one (generation).
final class WindowSwitcher: WindowSwitching {

    /// Serial queue for switches: AX writes and polls never block main (the hotkey tap runs there).
    /// alt-tab-macos runs `applyFocus` on its accessibility-commands queue too.
    static let queue = DispatchQueue(label: "com.alttab.window-switch", qos: .userInteractive)

    struct Timing {
        /// Sample period while verifying.
        var poll: TimeInterval = 0.1
        /// How long one round may take to land (Space animation included).
        var verifyDeadline: TimeInterval = 1.5
        /// How long unhide or unminimize may take to be observed.
        var restoreDeadline: TimeInterval = 1.0
        /// Shorter verification for a window without an AX element before the app-level fallback.
        var elementlessDeadline: TimeInterval = 0.6
    }

    private let control: WindowControlling
    private let log: (String) -> Void
    private let queue: WorkExecutor
    private let main: WorkExecutor
    private let timing: Timing
    private let sleep: (TimeInterval) -> Void
    private let now: () -> Date
    private let onAppFallback: (pid_t) -> Void

    private var generation = 0
    private let generationLock = NSLock()

    /// - Parameters:
    ///   - control: System side (SkyLight, AX, app control, observation).
    ///   - log: Switch log (Debug builds append to `/tmp/alttab-events.log`).
    ///   - queue: Where switches run (serial `WindowSwitcher.queue`).
    ///   - main: Where outcomes and the app-fallback hook are delivered.
    ///   - timing: Poll and deadlines.
    ///   - sleep, now: Clock (injectable for tests).
    ///   - onAppFallback: Called on main after an app-level fallback so the tracker rescans that app.
    init(control: WindowControlling, log: @escaping (String) -> Void = DebugEventLog.append,
         queue: @escaping WorkExecutor = { WindowSwitcher.queue.async(execute: $0) },
         main: @escaping WorkExecutor = { DispatchQueue.main.async(execute: $0) },
         timing: Timing = Timing(),
         sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
         now: @escaping () -> Date = Date.init,
         onAppFallback: @escaping (pid_t) -> Void = { _ in }) {
        self.control = control
        self.log = log
        self.queue = queue
        self.main = main
        self.timing = timing
        self.sleep = sleep
        self.now = now
        self.onAppFallback = onAppFallback
    }

    func switchTo(_ window: WindowInfo, completion: @escaping (SwitchOutcome) -> Void) {
        let ticket = nextGeneration()
        let main = self.main
        queue { [self] in
            let outcome = switchNow(window, generation: ticket)
            main { completion(outcome) }
        }
    }

    /// The whole switch, synchronously (on the switch queue; tests call it directly).
    func switchNow(_ window: WindowInfo, generation ticket: Int? = nil) -> SwitchOutcome {
        let ticket = ticket ?? currentGeneration()
        var trace = Trace(start: now(), now: now)
        let outcome = perform(window, ticket: ticket, trace: &trace)
        let membership = window.axElement == nil ? "candidate" : "confirmed"
        log("switch \(window.windowID) \(window.ownerName) pid \(window.ownerPID) placement=\(window.placement) "
            + "\(membership): \(trace.text) -> \(outcome)")
        return outcome
    }

    // MARK: Sequence

    private func perform(_ window: WindowInfo, ticket: Int, trace: inout Trace) -> SwitchOutcome {
        let pid = window.ownerPID
        guard control.isRunning(pid) else { return .failed(.appGone) }

        // 1. Preflight: a stale cached element is reacquired; hidden and minimized are read live.
        var element = window.axElement
        if let cached = element, control.windowID(of: cached) == nil {
            trace.add("cached element stale")
            element = nil
        }
        if element == nil {
            element = control.acquireElement(for: window.windowID, pid: pid)
            trace.add("acquire=\(element != nil)")
        }
        var target = currentID(of: element, fallback: window.windowID, trace: &trace)
        let hidden = control.isAppHidden(pid)
        let minimized = element.map { control.isMinimized($0) }
        trace.add("axPid=\(element.flatMap { control.elementPID($0) }.map(String.init) ?? "nil") hidden=\(hidden) "
                  + "minimized=\(minimized.map(String.init) ?? "unknown")")

        // 2. Restore first, and wait until macOS shows it restored.
        if hidden {
            trace.add("unhide=\(control.unhide(pid))")
            guard let restored = waitUntil(timing.restoreDeadline, ticket, { !self.control.isAppHidden(pid) }) else {
                return .superseded
            }
            trace.add("unhidden=\(restored)")
        }
        if let element = element, minimized == true {
            guard control.unminimize(element) else { return .failed(.unminimizeRefused) }
            let restoredCheck = { !self.control.isMinimized(element) }
            guard let restored = waitUntil(timing.restoreDeadline, ticket, restoredCheck) else {
                return .superseded
            }
            trace.add("unminimized=\(restored)")
            target = currentID(of: element, fallback: target, trace: &trace)
        }
        trace.add("before: \(control.observe(target, pid: pid).summary)")

        // 3 + 4. Exact window, then verify.
        guard let element = element else {
            return elementless(target, pid: pid, ticket: ticket, trace: &trace)
        }
        return focusAndVerify(target, pid: pid, element: element, ticket: ticket, trace: &trace)
    }

    /// SkyLight + raise, verified; one more SkyLight round when the window never showed.
    private func focusAndVerify(_ target: CGWindowID, pid: pid_t, element: AXUIElement, ticket: Int,
                                trace: inout Trace) -> SwitchOutcome {
        var current = element
        for round in 1...2 {
            guard isCurrent(ticket) else { return .superseded }
            guard case .ran(let detail) = control.focusWindow(target, pid: pid) else {
                trace.add("skylight unavailable")
                return publicPath(target, pid: pid, element: current, ticket: ticket, trace: &trace)
            }
            trace.add("round \(round) skylight \(detail)")
            current = raiseHealingStale(current, target: target, pid: pid, trace: &trace)
            switch verify((target, pid), element: current, deadline: timing.verifyDeadline,
                          ticket: ticket, trace: &trace) {
            case .landed: return .switched
            case .superseded: return .superseded
            case .missed(let last):
                // On screen but not focused/front: retrying SkyLight would post a second synthetic click.
                if last.onScreen || round == 2 { return last.frontPID == pid ? .appOnly : .unverified }
            }
        }
        return .unverified
    }

    /// No AX element (Steam/CEF, or a candidate AX never listed): an exact SkyLight attempt, then reopen the app.
    private func elementless(_ target: CGWindowID, pid: pid_t, ticket: Int, trace: inout Trace) -> SwitchOutcome {
        if case .ran(let detail) = control.focusWindow(target, pid: pid) {
            trace.add("skylight \(detail)")
            switch verify((target, pid), element: nil, deadline: timing.elementlessDeadline,
                          ticket: ticket, trace: &trace) {
            case .landed: return .switched
            case .superseded: return .superseded
            case .missed: break
            }
        }
        let requested = control.reopen(pid)
        trace.add("app fallback reopen=\(requested)")
        let onAppFallback = self.onAppFallback
        main { onAppFallback(pid) }
        guard requested else { return .failed(.activationRefused) }
        switch verify((target, pid), element: nil, deadline: timing.verifyDeadline,
                          ticket: ticket, trace: &trace) {
        case .landed: return .switched
        case .superseded: return .superseded
        case .missed(let last): return last.frontPID == pid ? .appOnly : .unverified
        }
    }

    /// Without SkyLight: raise, activate the app (switches to the Space of its front window), raise again.
    private func publicPath(_ target: CGWindowID, pid: pid_t, element: AXUIElement, ticket: Int,
                            trace: inout Trace) -> SwitchOutcome {
        trace.add("raise=\(control.raise(element))")
        guard control.activate(pid) else { return .failed(.activationRefused) }
        trace.add("activate, raise=\(control.raise(element))")
        switch verify((target, pid), element: element, deadline: timing.verifyDeadline,
                          ticket: ticket, trace: &trace) {
        case .landed: return .switched
        case .superseded: return .superseded
        case .missed(let last): return last.frontPID == pid ? .appOnly : .unverified
        }
    }

    // MARK: Steps

    /// AXRaise; when it fails (stale element), reacquire by ID and raise again (upstream raiseHealingStaleElement).
    private func raiseHealingStale(_ element: AXUIElement, target: CGWindowID, pid: pid_t,
                                   trace: inout Trace) -> AXUIElement {
        if control.raise(element) {
            trace.add("raise=true")
            return element
        }
        guard let fresh = control.acquireElement(for: target, pid: pid) else {
            trace.add("raise=false, reacquire=false")
            return element
        }
        trace.add("raise=false, reacquired raise=\(control.raise(fresh))")
        return fresh
    }

    private func currentID(of element: AXUIElement?, fallback: CGWindowID, trace: inout Trace) -> CGWindowID {
        guard let element = element, let current = control.windowID(of: element), current != fallback else {
            return fallback
        }
        trace.add("id \(fallback)->\(current)")
        return current
    }

    /// The window to land: its current ID and owning PID.
    private typealias Goal = (id: CGWindowID, pid: pid_t)

    private enum Verification {
        case landed
        case missed(SwitchObservation)
        case superseded
    }

    /// Samples until the window landed or the deadline passed. If it landed but is covered, re-raises once
    /// (upstream verifyNotCovered / raiseIfStillFocused).
    private func verify(_ goal: Goal, element: AXUIElement?, deadline: TimeInterval, ticket: Int,
                        trace: inout Trace) -> Verification {
        let (target, pid) = (goal.id, goal.pid)
        let end = now().addingTimeInterval(deadline)
        var reRaised = false
        var last = SwitchObservation(frontPID: nil, focusedWindow: nil, mainWindow: nil, onScreen: false,
                                     covered: false)
        while true {
            guard isCurrent(ticket) else { return .superseded }
            last = control.observe(target, pid: pid)
            if last.landed(target, pid: pid) {
                guard last.covered, !reRaised, let element = element else {
                    trace.add("landed: \(last.summary)")
                    return .landed
                }
                reRaised = true
                trace.add("covered: re-raise=\(control.raise(element))")
            }
            if now() >= end { break }
            sleep(timing.poll)
        }
        trace.add("missed after \(Int(deadline * 1000))ms: \(last.summary)")
        return .missed(last)
    }

    /// Polls `condition` until true or the deadline; nil when superseded.
    private func waitUntil(_ deadline: TimeInterval, _ ticket: Int, _ condition: () -> Bool) -> Bool? {
        let end = now().addingTimeInterval(deadline)
        while true {
            guard isCurrent(ticket) else { return nil }
            if condition() { return true }
            if now() >= end { return false }
            sleep(timing.poll)
        }
    }

    // MARK: Generation

    private func nextGeneration() -> Int {
        generationLock.withLock {
            generation += 1
            return generation
        }
    }

    private func currentGeneration() -> Int {
        generationLock.withLock { generation }
    }

    private func isCurrent(_ ticket: Int) -> Bool {
        currentGeneration() == ticket
    }
}

/// Timestamped steps of one switch, for the log.
private struct Trace {
    let start: Date
    let now: () -> Date
    private(set) var steps: [String] = []

    init(start: Date, now: @escaping () -> Date) {
        self.start = start
        self.now = now
    }

    mutating func add(_ step: String) {
        steps.append("+\(Int(now().timeIntervalSince(start) * 1000))ms \(step)")
    }

    var text: String { steps.joined(separator: "; ") }
}
