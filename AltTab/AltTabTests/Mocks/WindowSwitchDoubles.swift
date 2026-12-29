import Cocoa
import ApplicationServices
@testable import AltTab

/// Recording adapter of the switch's system side: logs every write, answers reads from a script.
final class RecordingWindowControl: WindowControlling {
    /// Writes in call order, e.g. "unhide 10", "unminimize W3", "focus 3", "raise W3", "activate 10", "reopen 10".
    private(set) var log: [String] = []
    var running: Set<pid_t> = [10, 20]
    var refuseActivation = false
    var refuseRaise: [String] = []          // tags whose raise fails
    var refuseUnminimize = false
    /// false: unminimize is accepted but the window keeps reporting minimized (restore never observed).
    var unminimizeTakesEffect = true
    /// New CGWindowID the element resolves to once restored (a re-created window).
    var idAfterUnminimize: CGWindowID?
    /// SkyLight available (the sequence runs); false = symbols missing, public path.
    var skyLightFocuses = true
    var reopenWorks = true
    /// Live app hidden state; `unhide` clears it.
    var hidden = false
    /// Live minimized elements; `unminimize` restores them.
    var minimizedElements: [AXUIElement] = []
    /// Elements found when (re)acquiring by ID.
    var lookup: [CGWindowID: AXUIElement] = [:]
    /// Current CGWindowID per element; an element absent here is stale.
    var currentIDs: [(AXUIElement, CGWindowID)] = []
    /// What `observe` returns: sample number, writes so far, window ID, pid.
    var observation: (Int, [String], CGWindowID, pid_t) -> SwitchObservation = { _, log, wid, pid in
        let landed = log.contains { $0.hasPrefix("focus") || $0.hasPrefix("activate") || $0.hasPrefix("reopen") }
        return SwitchObservation(frontPID: landed ? pid : 99, focusedWindow: landed ? wid : nil, mainWindow: nil,
                                 onScreen: landed, covered: false)
    }
    private(set) var samples = 0
    private var tags: [(AXUIElement, String)] = []

    func tag(_ element: AXUIElement, _ name: String, id: CGWindowID) {
        tags.append((element, name))
        currentIDs.append((element, id))
    }
    private func name(_ element: AXUIElement) -> String { tags.first { CFEqual($0.0, element) }?.1 ?? "?" }

    func isRunning(_ pid: pid_t) -> Bool { running.contains(pid) }
    func isAppHidden(_ pid: pid_t) -> Bool { hidden }
    func unhide(_ pid: pid_t) -> Bool { log.append("unhide \(pid)"); hidden = false; return true }
    func activate(_ pid: pid_t) -> Bool { log.append("activate \(pid)"); return !refuseActivation }
    /// The last reopen's "still wanted" gate (tests check it after superseding).
    private(set) var reopenStillWanted: (() -> Bool)?
    func reopen(_ pid: pid_t, stillWanted: @escaping () -> Bool) -> Bool {
        log.append("reopen \(pid)")
        reopenStillWanted = stillWanted
        return reopenWorks
    }
    /// Every SkyLight/AX step in order, including make-key (not in `log`, to keep write expectations short).
    private(set) var sequence: [String] = []
    func makeKey(_ windowID: CGWindowID, pid: pid_t) -> String {
        sequence.append("key \(windowID)")
        return "makeKey=[0, 0]"
    }
    /// Runs inside every acquisition (it can block in the app: the world changes meanwhile).
    var onAcquire: (() -> Void)?
    func acquireElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        onAcquire?()
        return lookup[windowID]
    }
    func windowID(of element: AXUIElement) -> CGWindowID? { currentIDs.last { CFEqual($0.0, element) }?.1 }
    func elementPID(_ element: AXUIElement) -> pid_t? { diagnosticReads += 1; return 10 }
    func isMinimized(_ element: AXUIElement) -> Bool { minimizedElements.contains { CFEqual($0, element) } }
    func unminimize(_ element: AXUIElement) -> Bool {
        log.append("unminimize \(name(element))")
        guard !refuseUnminimize else { return false }
        if unminimizeTakesEffect { minimizedElements.removeAll { CFEqual($0, element) } }
        if let newID = idAfterUnminimize { currentIDs.append((element, newID)) }
        return true
    }
    func frontProcess(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        log.append("focus \(windowID)")
        sequence.append("front \(windowID)")
        return skyLightFocuses ? .ran(detail: "setFront=0") : .unavailable
    }
    func raise(_ element: AXUIElement) -> Bool {
        log.append("raise \(name(element))")
        sequence.append("raise \(name(element))")
        return !refuseRaise.contains(name(element))
    }
    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation {
        defer { samples += 1 }
        return observation(samples, log, windowID, pid)
    }
    var active: UInt64?
    func activeSpace() -> UInt64? { active }
    func restoreFront(_ pid: pid_t, ofSpace space: UInt64) -> Int32? {
        log.append("restoreFront \(pid) space \(space)")
        return 0
    }
    /// Reads that only feed the log.
    private(set) var diagnosticReads = 0
    func inputContext(windowID: CGWindowID) -> String { diagnosticReads += 1; return "ctx" }
}

/// Stub switch for switcher tests: records targets, returns a scripted outcome.
final class MockWindowSwitcher: WindowSwitching {
    var outcome: SwitchOutcome = .switched
    private(set) var switched: [CGWindowID] = []
    /// The landed ID to report (a re-created window); nil = the requested one.
    var landedID: CGWindowID?
    func switchTo(_ window: WindowInfo, onFronted: @escaping () -> Void,
                  completion: @escaping (SwitchReport) -> Void) {
        switched.append(window.windowID)
        onFronted()
        completion(SwitchReport(outcome: outcome, landedID: landedID ?? window.windowID, element: window.axElement))
    }
}

extension WindowStore {
    /// A store holding `count` windows of one app, recency 1, 2, ... (window 1 most recent).
    static func seeded(count: Int, pid: pid_t = 10, minimized: Set<CGWindowID> = []) -> WindowStore {
        let store = WindowStore(excludedPID: 1)
        store.send(.appLaunched(TreeFacts.app(pid)))
        for id in (1...max(count, 1)).map({ CGWindowID($0) }) where count > 0 {
            store.send(.windowCreated(TreeFacts.ax(id, pid: pid, minimized: minimized.contains(id))))
        }
        return store
    }

    var recencyIDs: [CGWindowID] { snapshot.recency }
}
