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

    /// Exact window focused by the front app, on screen or not. An app in the background also reports the window it
    /// last had focused, so its answer alone proves nothing (08-12).
    func hasFocus(_ windowID: CGWindowID, pid: pid_t) -> Bool {
        frontPID == pid && focusedWindow == windowID
    }

    /// Exact window focused by the right app, on screen, its Space (when known) visible.
    func landed(_ windowID: CGWindowID, pid: pid_t) -> Bool {
        hasFocus(windowID, pid: pid) && onScreen && spaceVisible != false
    }

    var summary: String {
        "front=\(frontPID.map(String.init) ?? "nil") focused=\(focusedWindow.map(String.init) ?? "nil") "
            + "main=\(mainWindow.map(String.init) ?? "nil") onScreen=\(onScreen) covered=\(covered) "
            + "spaces=\(windowSpaces) visible=\(visibleSpaces)"
    }
}

// MARK: - Verification

/// Result of sampling after a round.
enum Verification {
    case landed
    case missed(SwitchObservation)
    case superseded
    /// A re-press of the same window arrived: do another round now.
    case nudged
}

/// How long to sample, and when to give up early (observation, seconds elapsed).
struct Wait {
    let deadline: TimeInterval
    var giveUpEarly: ((SwitchObservation, TimeInterval) -> Bool)?
    /// A re-press may end this wait only when another round can still be scheduled (07-12, Codex 5).
    var acceptsRePress = false
}

/// Where the switch started, for upstream's origin-Space repair (`Window.swift` 393-404, 460, 592-597).
struct OriginSpace {
    let space: UInt64?
    let frontPID: pid_t?
    let isCrossSpace: Bool

    init(space: UInt64?, frontPID: pid_t?, target: SwitchObservation) {
        self.space = space
        self.frontPID = frontPID
        // Only a KNOWN cross-Space target: unknown Spaces must not repair the current Space (upstream #5586).
        isCrossSpace = space.map { !target.windowSpaces.isEmpty && !target.windowSpaces.contains($0) } ?? false
    }
}

extension Wait {
    /// For a target that was not on screen: after `threshold`, give up the round when the window is still not on
    /// screen and the visible Spaces have not changed (no Space move started). nil for on-screen targets.
    static func noSpaceMoveStarted(since before: SwitchObservation, threshold: TimeInterval)
        -> ((SwitchObservation, TimeInterval) -> Bool)? {
        guard !before.onScreen else { return nil }
        return { observed, elapsed in
            elapsed >= threshold && !observed.onScreen && observed.visibleSpaces == before.visibleSpaces
        }
    }

    /// Stop as soon as the window has the focus, landed or not (08-08).
    static func focused(_ goal: WindowSwitcher.Goal) -> (SwitchObservation, TimeInterval) -> Bool {
        { observed, _ in observed.hasFocus(goal.id, pid: goal.pid) }
    }
}

extension Verification {
    /// The outcome of a last verification.
    func finalOutcome(pid: pid_t) -> SwitchOutcome {
        switch self {
        case .landed: return .switched
        case .superseded: return .superseded
        case .missed(let last): return last.frontPID == pid ? .appOnly : .unverified
        case .nudged: return .unverified
        }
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
    /// (restores a minimized window), else activate all its windows. The deferred activation runs only while
    /// `stillWanted()` (07-12: never after a newer switch). Returns whether a request was made.
    func reopen(_ pid: pid_t, stillWanted: @escaping () -> Bool) -> Bool
    /// Reacquires the window's AX element: AXWindows, then focused/main window, then remote-token discovery.
    func acquireElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement?
    /// The element's current CGWindowID; nil when the element is stale.
    func windowID(of element: AXUIElement) -> CGWindowID?
    /// The PID AX reports for the element (can differ from the CG owner, e.g. helper processes).
    func elementPID(_ element: AXUIElement) -> pid_t?
    /// Live `kAXMinimized`.
    func isMinimized(_ element: AXUIElement) -> Bool
    func unminimize(_ element: AXUIElement) -> Bool
    /// SkyLight step 1: front the process with exactly this window (switches Space, fullscreen included).
    func frontProcess(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt
    /// SkyLight step 2: the make-key down/up records; returns their raw result codes for the log.
    func makeKey(_ windowID: CGWindowID, pid: pid_t) -> String
    /// `kAXRaiseAction` only.
    @discardableResult func raise(_ element: AXUIElement) -> Bool
    /// Samples focus, presentation and Spaces for the window.
    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation
    /// Diagnostics for the log: active Space, each display's current Space, the display holding the target's Space,
    /// the mouse location and the seconds since the last user input (07-11).
    func inputContext(windowID: CGWindowID) -> String
    /// The active Space (keyboard focus); nil when unknown.
    func activeSpace() -> UInt64?
    /// Upstream origin-Space repair: make `pid` the front process remembered by `space` only. Raw CGError or nil.
    func restoreFront(_ pid: pid_t, ofSpace space: UInt64) -> Int32?
}

extension WindowControlling {
    /// AXRaise; when it fails (stale element), reacquire by ID and raise again (upstream raiseHealingStaleElement).
    func raiseHealingStale(_ element: AXUIElement, target: CGWindowID, pid: pid_t,
                           steps: inout [String]) -> AXUIElement {
        if raise(element) {
            steps.append("raise=true")
            return element
        }
        guard let fresh = acquireElement(for: target, pid: pid) else {
            steps.append("raise=false, reacquire=false")
            return element
        }
        steps.append("raise=false, reacquired raise=\(raise(fresh))")
        return fresh
    }

    /// For a window SkyLight focused without an element (08-08): focus alone does not move to its Space, AXRaise
    /// does. AX only, no second synthetic click. nil when there is still no element, or when, while acquiring (it can
    /// block), the switch was superseded or the window lost the focus: the user went elsewhere (08-12).
    func acquireAndRaise(_ goal: WindowSwitcher.Goal, stillWanted: () -> Bool, trace: inout Trace) -> AXUIElement? {
        guard stillWanted() else { return nil }
        let element = acquireElement(for: goal.id, pid: goal.pid)
        trace.add("acquire=\(element != nil)")
        guard let element = element, observe(goal.id, pid: goal.pid).hasFocus(goal.id, pid: goal.pid), stillWanted()
        else { return nil }
        let raised = raise(element)
        trace.add("raise=\(raised)")
        return element
    }
}

/// A switch request or its report, as the trace recorder sees it (08-02).
enum SwitchEvent {
    case requested(WindowInfo)
    case reported(WindowInfo, SwitchReport)
}

extension WindowStoring {
    /// Records a switch in the store: only a verified landing moves recency; the landed window comes back in store
    /// terms, so a re-created window is rekeyed, not twinned (07-09, 07-12 item 9). Used by the switcher UI and
    /// by replay.
    func recordSwitch(_ report: SwitchReport, for window: WindowInfo) {
        guard report.outcome == .switched else { return }
        send(.switchLanded(requested: window.windowID, landed: report.landedID ?? window.windowID,
                           startedFrom: window.axElement, element: report.element))
    }
}

/// Switches to one window. Asynchronous: the outcome is delivered on main once observed.
protocol WindowSwitching: AnyObject {
    /// `onFronted` runs on main once the target has been fronted (or the switch ended without fronting): the
    /// switcher panel is ordered out then, as upstream does (`TilesPanel.orderOutOnceFronted`).
    func switchTo(_ window: WindowInfo, onFronted: @escaping () -> Void, completion: @escaping (SwitchReport) -> Void)
}

/// What a switch reports to its caller: the outcome and, when it landed, the landed window in store terms (its
/// current CGWindowID and AX element), so the store can rekey a re-created window (07-12 item 9).
struct SwitchReport {
    let outcome: SwitchOutcome
    var landedID: CGWindowID?
    var element: AXUIElement?
}

/// Timestamped steps of one switch, for the log.
struct Trace {
    let start: Date
    let now: () -> Date
    /// Whether anybody reads the steps (Debug). Off: no step is evaluated.
    let isOn: Bool
    private(set) var steps: [String] = []

    init(start: Date, now: @escaping () -> Date, isOn: Bool = true) {
        self.start = start
        self.now = now
        self.isOn = isOn
    }

    /// `step` is evaluated only when the trace is on (08-10). Never put an action in it: Release would skip it.
    mutating func add(_ step: @autoclosure () -> String) {
        guard isOn else { return }
        steps.append("+\(Int(now().timeIntervalSince(start) * 1000))ms \(step())")
    }

    var text: String { steps.joined(separator: "; ") }
}

// MARK: - Switch internals

extension WindowSwitcher {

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

    enum RoundResult {
        case stop(SwitchOutcome)
        case next(Verification)
    }

    /// One round's inputs: its number, whether it is the last allowed one (it then waits the full deadline: the
    /// retry gets time to land), the window, and the fresh observation it starts from.
    struct RoundContext {
        let round: Int
        let isLast: Bool
        let goal: Goal
        let start: SwitchObservation
    }

    /// The window to land: its current ID and owning PID.
    typealias Goal = (id: CGWindowID, pid: pid_t)
}
