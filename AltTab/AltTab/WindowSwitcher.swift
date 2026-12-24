import Cocoa
import ApplicationServices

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
        /// Cross-Space target: if no Space move has started by then, the next round goes now, not after the
        /// full deadline (07-11: a round 1.5 s later never moved the Space; a fresh request ~0.5 s later did).
        var earlyRetry: TimeInterval = 0.3
        /// Ceiling on rounds per switch, re-presses included.
        var maxRounds = 4
    }

    private let control: WindowControlling
    private let log: (String) -> Void
    private let queue: WorkExecutor
    private let main: WorkExecutor
    private let timing: Timing
    private let sleep: (TimeInterval) -> Void
    private let now: () -> Date
    private let onAppFallback: (pid_t) -> Void

    private let requests = SwitchRequests()
    /// The current switch's `onFronted`, called once (switch queue only).
    private var frontedHook: (() -> Void)?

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

    /// A request for the window already in flight is a retry of it, not a new switch: it joins (its completion gets
    /// the same outcome) and asks for an immediate extra round. Any other request supersedes the one in flight.
    func switchTo(_ window: WindowInfo, onFronted: @escaping () -> Void,
                  completion: @escaping (SwitchOutcome) -> Void) {
        if let ticket = requests.join(window.windowID, completion: completion) {
            log("switch \(window.windowID) re-pressed while in flight: joins request \(ticket) as a retry")
            main(onFronted)
            return
        }
        let ticket = requests.begin(window.windowID, completion: completion)
        let main = self.main
        queue { [self] in
            let outcome = switchNow(window, generation: ticket) { main(onFronted) }
            let completions = requests.finish(ticket)
            main { completions.forEach { $0(outcome) } }
        }
    }

    /// The whole switch, synchronously (on the switch queue; tests call it directly). `onFronted` runs once, right
    /// after the first front request, or at the end when nothing was fronted.
    func switchNow(_ window: WindowInfo, generation ticket: Int? = nil, onFronted: @escaping () -> Void = {})
        -> SwitchOutcome {
        let ticket = ticket ?? requests.current
        var trace = Trace(start: now(), now: now)
        frontedHook = onFronted
        let outcome = perform(window, ticket: ticket, trace: &trace)
        fronted()
        // A miss: per-display Spaces after the attempt, to compare with the round lines (07-11).
        if outcome == .appOnly || outcome == .unverified {
            trace.add("after: \(control.inputContext(windowID: window.windowID))")
        }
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
        let before = control.observe(target, pid: pid)
        trace.add("before: \(before.summary)")

        // 3 + 4. Exact window, then verify.
        guard let element = element else {
            return elementless(target, pid: pid, ticket: ticket, trace: &trace)
        }
        return focusAndVerify((target, pid), element: element, before: before, ticket: ticket, trace: &trace)
    }

    /// SkyLight + raise, verified. A cross-Space target whose Space has not started to move after `earlyRetry` gets
    /// its next round at once; a re-press adds a round; rounds are capped by `maxRounds`.
    private func focusAndVerify(_ goal: Goal, element: AXUIElement, before: SwitchObservation, ticket: Int,
                                trace: inout Trace) -> SwitchOutcome {
        let (target, pid) = (goal.id, goal.pid)
        var current = element
        var allowed = 2
        var round = 0
        var last = before
        let origin = OriginSpace(space: control.activeSpace(), frontPID: before.frontPID, target: before)
        while round < allowed {
            round += 1
            guard isCurrent(ticket) else { return .superseded }
            let attempt = control.focusWindow(target, pid: pid)
            fronted()
            guard case .ran(let detail) = attempt else {
                trace.add("skylight unavailable")
                return publicPath(target, pid: pid, element: current, ticket: ticket, trace: &trace)
            }
            trace.add("round \(round) skylight \(detail); input: \(control.inputContext(windowID: target))")
            current = raiseHealingStale(current, target: target, pid: pid, trace: &trace)
            repairOrigin(origin, targetPID: pid, trace: &trace)
            let early = Wait.noSpaceMoveStarted(since: before, threshold: timing.earlyRetry)
            let wait = Wait(deadline: timing.verifyDeadline, giveUpEarly: round == allowed ? nil : early)
            switch verify(goal, element: current, wait: wait, ticket: ticket, trace: &trace) {
            case .landed: return .switched
            case .superseded: return .superseded
            case .nudged:
                allowed = min(allowed + 1, timing.maxRounds)
            case .missed(let observed):
                last = observed
                // On screen but not focused/front: retrying SkyLight would post a second synthetic click.
                if observed.onScreen { return observed.frontPID == pid ? .appOnly : .unverified }
            }
        }
        return last.frontPID == pid ? .appOnly : .unverified
    }

    /// Upstream step 4: the global front clobbered the origin Space's remembered front app; restore it, for a known
    /// cross-Space switch whose origin front app is another app.
    private func repairOrigin(_ origin: OriginSpace, targetPID: pid_t, trace: inout Trace) {
        guard origin.isCrossSpace, let space = origin.space, let front = origin.frontPID, front != targetPID else {
            return
        }
        let result = control.restoreFront(front, ofSpace: space)
        trace.add("origin Space \(space) front \(front) restored=\(result.map(String.init) ?? "unavailable")")
    }

    /// No AX element (Steam/CEF, or a candidate AX never listed): an exact SkyLight attempt, then reopen the app.
    private func elementless(_ target: CGWindowID, pid: pid_t, ticket: Int, trace: inout Trace) -> SwitchOutcome {
        let attempt = control.focusWindow(target, pid: pid)
        fronted()
        if case .ran(let detail) = attempt {
            trace.add("skylight \(detail)")
            switch verify((target, pid), element: nil, wait: Wait(deadline: timing.elementlessDeadline),
                          ticket: ticket, trace: &trace) {
            case .landed: return .switched
            case .superseded: return .superseded
            case .missed, .nudged: break
            }
        }
        let requested = control.reopen(pid)
        trace.add("app fallback reopen=\(requested)")
        let onAppFallback = self.onAppFallback
        main { onAppFallback(pid) }
        guard requested else { return .failed(.activationRefused) }
        return verify((target, pid), element: nil, wait: Wait(deadline: timing.verifyDeadline),
                                   ticket: ticket, trace: &trace).finalOutcome(pid: pid)
    }

    /// Without SkyLight: raise, activate the app (switches to the Space of its front window), raise again.
    private func publicPath(_ target: CGWindowID, pid: pid_t, element: AXUIElement, ticket: Int,
                            trace: inout Trace) -> SwitchOutcome {
        trace.add("raise=\(control.raise(element))")
        guard control.activate(pid) else { return .failed(.activationRefused) }
        trace.add("activate, raise=\(control.raise(element))")
        return verify((target, pid), element: element, wait: Wait(deadline: timing.verifyDeadline),
                                   ticket: ticket, trace: &trace).finalOutcome(pid: pid)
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

    /// Samples until the window landed or the deadline passed. If it landed but is covered, re-raises once
    /// (upstream verifyNotCovered / raiseIfStillFocused).
    private func verify(_ goal: Goal, element: AXUIElement?, wait: Wait, ticket: Int,
                        trace: inout Trace) -> Verification {
        let (target, pid) = (goal.id, goal.pid)
        let start = now()
        let deadline = wait.deadline
        let end = start.addingTimeInterval(deadline)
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
            if consumeNudge(ticket) {
                trace.add("re-pressed: extra round now: \(last.summary)")
                return .nudged
            }
            let elapsed = now().timeIntervalSince(start)
            if let giveUp = wait.giveUpEarly, giveUp(last, elapsed) {
                trace.add("no Space move by \(Int(elapsed * 1000))ms: \(last.summary)")
                return .missed(last)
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

    /// Runs the pending `onFronted` once.
    private func fronted() {
        let hook = frontedHook
        frontedHook = nil
        hook?()
    }

    private func isCurrent(_ ticket: Int) -> Bool { requests.isCurrent(ticket) }

    private func consumeNudge(_ ticket: Int) -> Bool { requests.consumeNudge(ticket) }
}
