import Cocoa
import ApplicationServices
@testable import AltTab

/// Recording adapter of the switch's write side: logs every operation, answers from a script.
final class RecordingWindowControl: WindowControlling {
    /// Operations in call order, e.g. "unhide 10", "raise W3", "activate 10".
    private(set) var log: [String] = []
    var running: Set<pid_t> = [10, 20]
    var refuseActivation = false
    var refuseRaise = false
    var refuseUnminimize = false
    /// SkyLight available (the sequence runs); false = symbols missing, public path.
    var skyLightFocuses = false
    /// Current CGWindowID per tagged element (a re-created window); absent = unchanged.
    var currentIDs: [(AXUIElement, CGWindowID)] = []
    /// Elements found by ID lookup (candidates); tags name them in the log.
    var lookup: [CGWindowID: AXUIElement] = [:]
    var minimizedElements: [AXUIElement] = []
    private var tags: [(AXUIElement, String)] = []

    func tag(_ element: AXUIElement, _ name: String) { tags.append((element, name)) }
    private func name(_ element: AXUIElement) -> String { tags.first { CFEqual($0.0, element) }?.1 ?? "?" }

    func isRunning(_ pid: pid_t) -> Bool { running.contains(pid) }
    func unhide(_ pid: pid_t) -> Bool { log.append("unhide \(pid)"); return true }
    func activate(_ pid: pid_t) -> Bool { log.append("activate \(pid)"); return !refuseActivation }
    func element(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? { lookup[windowID] }
    func isMinimized(_ element: AXUIElement) -> Bool { minimizedElements.contains { CFEqual($0, element) } }
    func unminimize(_ element: AXUIElement) -> Bool { log.append("unminimize \(name(element))"); return !refuseUnminimize }
    func raise(_ element: AXUIElement) -> Bool { log.append("raise \(name(element))"); return !refuseRaise }
    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        log.append("focus \(windowID)")
        return skyLightFocuses ? .ran(detail: "setFront=1000 makeKey=[0, 0]") : .unavailable
    }
    func windowID(of element: AXUIElement) -> CGWindowID? { currentIDs.first { CFEqual($0.0, element) }?.1 }
    func frontmostDescription() -> String { "Front pid 10 window 3" }
}

/// Stub switch for switcher tests: records targets, returns a scripted outcome.
final class MockWindowSwitcher: WindowSwitching {
    var outcome: SwitchOutcome = .switched
    private(set) var switched: [CGWindowID] = []
    func switchTo(_ window: WindowInfo) -> SwitchOutcome {
        switched.append(window.windowID)
        return outcome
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
