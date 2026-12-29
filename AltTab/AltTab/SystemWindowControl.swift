import Cocoa
import ApplicationServices

// MARK: - System adapter

/// NSRunningApplication / NSWorkspace for app control, AX for windows, SkyLight for exact focus and Spaces.
final class SystemWindowControl: WindowControlling {

    private let accessibilityService: AccessibilityProviding
    private let skyLight: SkyLightWindowFocus?
    private let discovery: RemoteTokenWindowDiscovery?
    private let spaces: SpacesProbe?
    private let frontmostPID: () -> pid_t?
    private let onScreenRows: () -> [[String: Any]]

    /// - Parameters:
    ///   - skyLight: Exact-window focus (SPI); nil keeps the public path only.
    ///   - discovery: Remote-token reacquisition (SPI); nil skips that route.
    ///   - spaces: Space visibility (SPI); nil leaves Spaces unknown.
    ///   - frontmostPID, onScreenRows: What `observe` reads from NSWorkspace and the window server (tests).
    init(accessibilityService: AccessibilityProviding,
         skyLight: SkyLightWindowFocus? = SkyLightWindowFocus.makeIfAvailable(),
         discovery: RemoteTokenWindowDiscovery? = RemoteTokenWindowDiscovery.makeIfAvailable(),
         spaces: SpacesProbe? = SpacesProbe.makeIfAvailable(),
         frontmostPID: @escaping () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
         onScreenRows: @escaping () -> [[String: Any]] = SystemWindowControl.windowServerRows) {
        self.accessibilityService = accessibilityService
        self.skyLight = skyLight
        self.discovery = discovery
        self.spaces = spaces
        self.frontmostPID = frontmostPID
        self.onScreenRows = onScreenRows
    }

    /// On-screen windows, front to back.
    static func windowServerRows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
    }

    func isRunning(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
    }

    func isAppHidden(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
    }

    func unhide(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.unhide() ?? false
    }

    func activate(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.activate() ?? false
    }

    func reopen(_ pid: pid_t, stillWanted: @escaping () -> Bool) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        guard let bundleURL = app.bundleURL else { return app.activate(options: .activateAllWindows) }
        // `stillWanted` reads `SwitchRequests` under its lock: callable from the completion's queue (08-05).
        let wanted = QueueHandOff(work: stillWanted)
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: NSWorkspace.OpenConfiguration()) { opened, _ in
            // Deferred: only while this switch is still the newest request (07-12, Codex 4).
            if opened == nil, wanted.work() { app.activate(options: .activateAllWindows) }
        }
        return true
    }

    func acquireElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        let matches = { (element: AXUIElement) in self.accessibilityService.windowID(for: element) == windowID }
        if let listed = accessibilityService.axWindows(for: pid).first(where: matches) { return listed }
        let app = AXUIElementCreateApplication(pid)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            if let element = Self.element(app, attribute), matches(element) { return element }
        }
        return discovery?.windowElements(pid: pid).first(where: matches)
    }

    func windowID(of element: AXUIElement) -> CGWindowID? {
        accessibilityService.windowID(for: element)
    }

    func elementPID(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    func isMinimized(_ element: AXUIElement) -> Bool {
        accessibilityService.isMinimized(element)
    }

    func unminimize(_ element: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, false as CFTypeRef) == .success
    }

    func frontProcess(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        guard let detail = skyLight?.front(windowID: windowID, pid: pid) else { return .unavailable }
        return .ran(detail: detail)
    }

    func makeKey(_ windowID: CGWindowID, pid: pid_t) -> String {
        skyLight?.makeKey(windowID: windowID, pid: pid) ?? "makeKey=unavailable"
    }

    func raise(_ element: AXUIElement) -> Bool {
        // AXRaise only: upstream does not pre-write kAXMain (it does so only for sibling selection during a drag).
        AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation {
        let app = AXUIElementCreateApplication(pid)
        let focused = Self.element(app, kAXFocusedWindowAttribute).flatMap { accessibilityService.windowID(for: $0) }
        let main = Self.element(app, kAXMainWindowAttribute).flatMap { accessibilityService.windowID(for: $0) }
        let facts = onScreenRows().compactMap(SystemWindowFacts.parse)
        let visibleSpaces = spaces?.visibleSpaces() ?? [], windowSpaces = spaces?.spaces(of: windowID) ?? []
        // Last: every read above can block, and a background app still reports the window it last had focused. A raise
        // that follows acts on the front app as it is now (08-13).
        return SwitchObservation(frontPID: frontmostPID(), focusedWindow: focused, mainWindow: main,
                                 onScreen: facts.contains { $0.id == windowID },
                                 covered: Self.isCovered(windowID, frontToBack: facts),
                                 visibleSpaces: visibleSpaces, windowSpaces: windowSpaces)
    }

    func activeSpace() -> UInt64? {
        spaces?.activeSpace()
    }

    func restoreFront(_ pid: pid_t, ofSpace space: UInt64) -> Int32? {
        spaces?.setFrontProcess(pid, ofSpace: space)
    }

    func inputContext(windowID: CGWindowID) -> String {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.anyInputEvent)
        let mouse = NSEvent.mouseLocation
        let displays = spaces?.displays() ?? []
        let targetSpaces = spaces?.spaces(of: windowID) ?? []
        return Self.describeInput(idle: idle, mouse: mouse, active: spaces?.activeSpace(), displays: displays,
                                  targetSpaces: targetSpaces)
    }

    /// `kCGAnyInputEventType` (~0): any user input.
    private static let anyInputEvent = CGEventType(rawValue: UInt32.max) ?? .null

    /// The diagnostics line. Pure (tests).
    static func describeInput(idle: TimeInterval, mouse: CGPoint, active: UInt64?,
                              displays: [SpacesProbe.DisplaySpaces], targetSpaces: [UInt64]) -> String {
        let perDisplay = displays.enumerated().map { index, display in
            "display\(index) current=\(display.current) of \(display.spaces)"
        }
        let targetDisplay = displays.firstIndex { !Set($0.spaces).isDisjoint(with: targetSpaces) }
        return String(format: "idle=%.3fs mouse=(%.0f,%.0f) ", idle, mouse.x, mouse.y)
            + "active=\(active.map(String.init) ?? "?") \(perDisplay.joined(separator: " ")) "
            + "target spaces=\(targetSpaces) on display\(targetDisplay.map(String.init) ?? "?")"
    }

    /// Whether a normal window of another app, above the target in the on-screen list (front to back), covers
    /// more than half of it. Pure (tests).
    static func isCovered(_ windowID: CGWindowID, frontToBack: [CGWindowFact]) -> Bool {
        guard let index = frontToBack.firstIndex(where: { $0.id == windowID }) else { return false }
        let target = frontToBack[index]
        let area = target.bounds.width * target.bounds.height
        guard area > 0 else { return false }
        return frontToBack[..<index].contains { row in
            guard row.layer == 0, row.alpha > 0, row.pid != target.pid else { return false }
            let overlap = row.bounds.intersection(target.bounds)
            return !overlap.isNull && overlap.width * overlap.height > area / 2
        }
    }

    private static func element(_ app: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, attribute as CFString, &value) == .success,
              let value = value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement) // swiftlint:disable:this force_cast
    }
}
