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

    private let control: WindowControlling
    private let log: ((String) -> Void)?
    private let queue: WorkExecutor
    private let main: WorkExecutor
    private let timing: Timing
    private let sleep: (TimeInterval) -> Void
    private let now: () -> Date
    private let onAppFallback: (pid_t) -> Void

    private let requests = SwitchRequests()
    /// Sees every request (caller's thread) and every report (main) (the Debug trace recorder, 08-02).
    var onSwitch: ((SwitchEvent) -> Void)?
    /// The current switch's `onFronted`, called once (switch queue only).
    private var frontedHook: (() -> Void)?

    /// - Parameters:
    ///   - control: System side (SkyLight, AX, app control, observation).
    ///   - log: Switch log (Debug: `~/Library/Logs/AltTab/events.log`); nil in Release: diagnostics are never read.
    ///   - queue: Where switches run (serial `WindowSwitcher.queue`).
    ///   - main: Where outcomes and the app-fallback hook are delivered.
    ///   - timing: Poll and deadlines.
    ///   - sleep, now: Clock (injectable for tests).
    ///   - onAppFallback: Called on main after an app-level fallback so the tracker rescans that app.
    init(control: WindowControlling, log: ((String) -> Void)? = EventLog.switcher,
         queue: @escaping WorkExecutor = DispatchScheduler.shared.executor(.switcher),
         main: @escaping WorkExecutor = DispatchScheduler.shared.executor(.main),
         timing: Timing = Timing(),
         sleep: @escaping (TimeInterval) -> Void = DispatchScheduler.shared.sleep,
         now: @escaping () -> Date = DispatchScheduler.shared.now,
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
                  completion: @escaping (SwitchReport) -> Void) {
        onSwitch?(.requested(window))
        if let ticket = requests.join(window.windowID, completion: completion) {
            log?("switch \(window.windowID) re-pressed while in flight: joins request \(ticket) as a retry")
            main(onFronted)
            return
        }
        let ticket = requests.begin(window.windowID, completion: completion)
        let main = self.main
        queue { [self] in
            let report = switchReport(window, generation: ticket) { main(onFronted) }
            _ = requests.closeUnlessRePressed(ticket, canRetry: false)
            let completions = requests.finish(ticket)
            main { [onSwitch] in
                onSwitch?(.reported(window, report))
                completions.forEach { $0(report) }
            }
        }
    }

    /// The whole switch, synchronously (on the switch queue; tests call it directly). `onFronted` runs once, right
    /// after the first front request, or at the end when nothing was fronted.
    func switchNow(_ window: WindowInfo, generation ticket: Int? = nil, onFronted: @escaping () -> Void = {})
        -> SwitchOutcome {
        switchReport(window, generation: ticket, onFronted: onFronted).outcome
    }

    /// The switch with its report (the landed window in store terms).
    func switchReport(_ window: WindowInfo, generation ticket: Int? = nil, onFronted: @escaping () -> Void = {})
        -> SwitchReport {
        let ticket = ticket ?? requests.current
        var trace = Trace(start: now(), now: now, isOn: log != nil)
        frontedHook = onFronted
        landed = nil
        let signpost = Signposts.beginSwitch(window.windowID)
        let outcome = perform(window, ticket: ticket, trace: &trace)
        Signposts.endSwitch(signpost, outcome: "\(outcome)")
        fronted()
        // A miss: per-display Spaces after the attempt, to compare with the round lines (07-11).
        if outcome == .appOnly || outcome == .unverified {
            trace.add("after: \(control.inputContext(windowID: window.windowID))")
        }
        let membership = window.axElement == nil ? "candidate" : "confirmed"
        log?("switch \(window.windowID) \(window.ownerName) pid \(window.ownerPID) placement=\(window.placement) "
            + "\(membership): \(trace.text) -> \(outcome)")
        guard outcome == .switched, let landed = landed else { return SwitchReport(outcome: outcome) }
        return SwitchReport(outcome: outcome, landedID: landed.id, element: landed.element)
    }

    // MARK: Sequence

    private func perform(_ window: WindowInfo, ticket: Int, trace: inout Trace) -> SwitchOutcome {
        let pid = window.ownerPID
        // 07-12 (Codex 4): the ticket is checked at entry, after blocking reads and before every write.
        guard isCurrent(ticket) else { return .superseded }
        guard control.isRunning(pid) else { return .failed(.appGone) }

        // 1. Preflight: a stale cached element is reacquired; hidden and minimized are read live.
        let element = liveElement(of: window, trace: &trace)
        var target = currentID(of: element, fallback: window.windowID, trace: &trace)
        let hidden = control.isAppHidden(pid)
        let minimized = element.map { control.isMinimized($0) }
        trace.add("axPid=\(element.flatMap { control.elementPID($0) }.map(String.init) ?? "nil") hidden=\(hidden) "
                  + "minimized=\(minimized.map(String.init) ?? "unknown")")
        guard isCurrent(ticket) else { return .superseded }

        // 2. Restore first, and wait until macOS shows it restored.
        if let stop = restore(pid: pid, element: element, needs: (hidden, minimized == true), ticket: ticket,
                              trace: &trace) {
            return stop
        }
        if minimized == true { target = currentID(of: element, fallback: target, trace: &trace) }
        let before = control.observe(target, pid: pid)
        trace.add("before: \(before.summary)")
        guard isCurrent(ticket) else { return .superseded }

        // 3 + 4. Exact window, then verify.
        guard let element = element else {
            return elementless(target, pid: pid, ticket: ticket, trace: &trace)
        }
        return focusAndVerify((target, pid), element: element, before: before, ticket: ticket, trace: &trace)
    }

    /// SkyLight + raise, verified. A cross-Space target whose Space has not started to move after `earlyRetry` gets
    /// its next round at once; a re-press adds a round while one can be scheduled; rounds are capped by `maxRounds`.
    ///
    /// Each round follows upstream `applyFocus` with nothing in between (07-12, Codex 2): front, panel dismissal,
    /// make-key, raise, origin repair. Diagnostics are read after the round. A retry re-observes and captures a
    /// fresh origin, so an old repair snapshot is never replayed.
    private func focusAndVerify(_ goal: Goal, element: AXUIElement, before: SwitchObservation, ticket: Int,
                                trace: inout Trace) -> SwitchOutcome {
        let pid = goal.pid
        var current = element
        var allowed = min(2, timing.maxRounds)
        var round = 0
        var last = before
        while round < allowed {
            round += 1
            let start = round == 1 ? before : control.observe(goal.id, pid: pid)
            if round > 1 { trace.add("round \(round) re-observed: \(start.summary)") }
            let context = RoundContext(round: round, isLast: round >= allowed, goal: goal, start: start)
            switch runRound(context, element: &current, ticket: ticket, trace: &trace) {
            case .stop(let outcome):
                return outcome
            case .next(let verification):
                let canRetry = round < timing.maxRounds
                switch verification {
                case .landed:
                    landed = (goal.id, current)
                    _ = requests.closeUnlessRePressed(ticket, canRetry: false)
                    return .switched
                case .superseded: return .superseded
                case .nudged: allowed = min(allowed + 1, timing.maxRounds)
                case .missed(let observed):
                    last = observed
                    // On screen but not focused/front: retrying SkyLight would post a second synthetic click.
                    let terminal = observed.onScreen || round >= allowed
                    if terminal, !requests.closeUnlessRePressed(ticket, canRetry: canRetry) {
                        trace.add("re-pressed at the terminal decision: one more round")
                        allowed = min(max(allowed, round + 1), timing.maxRounds)
                        continue
                    }
                    if observed.onScreen { return observed.frontPID == pid ? .appOnly : .unverified }
                }
            }
        }
        return last.frontPID == pid ? .appOnly : .unverified
    }

    /// One round in upstream `applyFocus` order with nothing in between (07-12, Codex 2): front, panel dismissal,
    /// make-key, raise, origin repair; diagnostics after; then the verification. The origin is captured fresh.
    private func runRound(_ context: RoundContext, element current: inout AXUIElement, ticket: Int,
                          trace: inout Trace) -> RoundResult {
        let (round, goal, start) = (context.round, context.goal, context.start)
        let signpost = Signposts.beginRound(round)
        defer { Signposts.endRound(signpost) }
        let (target, pid) = (goal.id, goal.pid)
        let origin = OriginSpace(space: control.activeSpace(), frontPID: start.frontPID, target: start)
        guard isCurrent(ticket) else { return .stop(.superseded) }
        let attempt = control.frontProcess(target, pid: pid)
        fronted()
        guard case .ran(let front) = attempt else {
            trace.add("skylight unavailable")
            return .stop(publicPath(target, pid: pid, element: current, ticket: ticket, trace: &trace))
        }
        guard isCurrent(ticket) else { return .stop(.superseded) }
        let keys = control.makeKey(target, pid: pid)
        guard isCurrent(ticket) else { return .stop(.superseded) }
        var steps: [String] = []
        current = control.raiseHealingStale(current, target: target, pid: pid, steps: &steps)
        if isCurrent(ticket) { repairOrigin(origin, targetPID: pid, steps: &steps) }
        trace.add("round \(round) skylight \(front) \(keys); \(steps.joined(separator: "; ")); "
                  + "input: \(control.inputContext(windowID: target))")
        let early = Wait.noSpaceMoveStarted(since: start, threshold: timing.earlyRetry)
        let wait = Wait(deadline: timing.verifyDeadline, giveUpEarly: context.isLast ? nil : early,
                        acceptsRePress: round < timing.maxRounds)
        return .next(verify(goal, element: current, wait: wait, ticket: ticket, trace: &trace))
    }

    /// The window that landed in the current switch (switch queue only).
    private var landed: (id: CGWindowID, element: AXUIElement?)?

    /// Runs the pending `onFronted` once.
    private func fronted() { let hook = frontedHook; frontedHook = nil; hook?() }

    private func isCurrent(_ ticket: Int) -> Bool { requests.isCurrent(ticket) }

    private func consumeNudge(_ ticket: Int) -> Bool { requests.consumeNudge(ticket) }
}

// MARK: - Steps

extension WindowSwitcher {

    /// The cached element if it still resolves, else one reacquired by ID (nil when none).
    private func liveElement(of window: WindowInfo, trace: inout Trace) -> AXUIElement? {
        if let cached = window.axElement {
            if control.windowID(of: cached) != nil { return cached }
            trace.add("cached element stale")
        }
        let element = control.acquireElement(for: window.windowID, pid: window.ownerPID)
        trace.add("acquire=\(element != nil)")
        return element
    }

    /// Unhide, then unminimize, each awaited (bounded). Returns an outcome only when the switch must stop.
    private func restore(pid: pid_t, element: AXUIElement?, needs: (hidden: Bool, minimized: Bool), ticket: Int,
                         trace: inout Trace) -> SwitchOutcome? {
        let (hidden, minimized) = needs
        if hidden {
            let unhid = control.unhide(pid)
            trace.add("unhide=\(unhid)")
            guard let restored = waitUntil(timing.restoreDeadline, ticket, { !self.control.isAppHidden(pid) }) else {
                return .superseded
            }
            trace.add("unhidden=\(restored)")
        }
        guard let element = element, minimized else { return nil }
        guard isCurrent(ticket) else { return .superseded }
        guard control.unminimize(element) else { return .failed(.unminimizeRefused) }
        guard let restored = waitUntil(timing.restoreDeadline, ticket, { !self.control.isMinimized(element) }) else {
            return .superseded
        }
        trace.add("unminimized=\(restored)")
        return nil
    }

    /// Upstream step 4: the global front clobbered the origin Space's remembered front app; restore it, for a known
    /// cross-Space switch whose origin front app is another app.
    private func repairOrigin(_ origin: OriginSpace, targetPID: pid_t, steps: inout [String]) {
        guard origin.isCrossSpace, let space = origin.space, let front = origin.frontPID, front != targetPID else {
            return
        }
        let result = control.restoreFront(front, ofSpace: space)
        steps.append("origin Space \(space) front \(front) restored=\(result.map(String.init) ?? "unavailable")")
    }

    /// No AX element (Steam/CEF, or a candidate AX never listed): an exact SkyLight attempt, a raise as soon as the
    /// app reports the window focused (its element can be acquired from then on, 08-08), then reopen the app.
    private func elementless(_ target: CGWindowID, pid: pid_t, ticket: Int, trace: inout Trace) -> SwitchOutcome {
        guard isCurrent(ticket) else { return .superseded }
        let attempt = control.frontProcess(target, pid: pid)
        fronted()
        if case .ran(let front) = attempt {
            guard isCurrent(ticket) else { return .superseded }
            let keys = control.makeKey(target, pid: pid)
            trace.add("skylight \(front) \(keys)")
            let untilFocused = Wait(deadline: timing.elementlessDeadline, giveUpEarly: Wait.focused((target, pid)))
            var element: AXUIElement?
            var result = verify((target, pid), element: nil, wait: untilFocused, ticket: ticket, trace: &trace)
            if case .missed(let seen) = result, seen.hasFocus(target, pid: pid) {
                element = control.acquireAndRaise((target, pid), stillWanted: { isCurrent(ticket) }, trace: &trace)
                let deadline = element == nil ? timing.elementlessDeadline : timing.verifyDeadline
                result = verify((target, pid), element: element, wait: Wait(deadline: deadline), ticket: ticket,
                                trace: &trace)
            }
            switch result {
            case .landed:
                landed = (target, element)
                return .switched
            case .superseded: return .superseded
            case .missed, .nudged: break
            }
        }
        guard isCurrent(ticket) else { return .superseded }
        let requests = self.requests
        let requested = control.reopen(pid, stillWanted: { requests.isCurrent(ticket) })
        trace.add("app fallback reopen=\(requested)")
        let onAppFallback = self.onAppFallback
        main { onAppFallback(pid) }
        guard requested else { return .failed(.activationRefused) }
        let verification = verify((target, pid), element: nil, wait: Wait(deadline: timing.verifyDeadline),
                                  ticket: ticket, trace: &trace)
        if case .landed = verification { landed = (target, nil) }
        return verification.finalOutcome(pid: pid)
    }

    /// Without SkyLight: raise, activate the app (switches to the Space of its front window), raise again.
    private func publicPath(_ target: CGWindowID, pid: pid_t, element: AXUIElement, ticket: Int,
                            trace: inout Trace) -> SwitchOutcome {
        guard isCurrent(ticket) else { return .superseded }
        let raised = control.raise(element)
        trace.add("raise=\(raised)")
        guard isCurrent(ticket) else { return .superseded }
        guard control.activate(pid) else { return .failed(.activationRefused) }
        let raisedAgain = control.raise(element)
        trace.add("activate, raise=\(raisedAgain)")
        let verification = verify((target, pid), element: element, wait: Wait(deadline: timing.verifyDeadline),
                                  ticket: ticket, trace: &trace)
        if case .landed = verification { landed = (target, element) }
        return verification.finalOutcome(pid: pid)
    }

    // MARK: Steps

    private func currentID(of element: AXUIElement?, fallback: CGWindowID, trace: inout Trace) -> CGWindowID {
        guard let element = element, let current = control.windowID(of: element), current != fallback else {
            return fallback
        }
        trace.add("id \(fallback)->\(current)")
        return current
    }

    /// Samples until the window landed (uncovered) or the deadline passed. If it landed but is covered, re-raises
    /// once (upstream verifyNotCovered / raiseIfStillFocused) and then still needs an uncovered sample (07-12,
    /// Codex 7). Success is published only if the request is still current after the sample (Codex 4).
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
            guard isCurrent(ticket) else { return .superseded }
            if last.landed(target, pid: pid) {
                if !last.covered {
                    trace.add("landed: \(last.summary)")
                    return .landed
                }
                if !reRaised, let element = element {
                    reRaised = true
                    let raised = control.raise(element)
                    trace.add("covered: re-raise=\(raised)")
                }
            }
            if wait.acceptsRePress, consumeNudge(ticket) {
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
}
