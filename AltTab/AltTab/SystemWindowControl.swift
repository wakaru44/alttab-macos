import Cocoa
import ApplicationServices

// MARK: - System adapter

/// NSRunningApplication / NSWorkspace for app control, AX for windows, SkyLight for exact focus and Spaces.
final class SystemWindowControl: WindowControlling {

    private let accessibilityService: AccessibilityProviding
    private let skyLight: SkyLightWindowFocus?
    private let discovery: RemoteTokenWindowDiscovery?
    private let spaces: SpacesProbe?

    /// - Parameters:
    ///   - skyLight: Exact-window focus (SPI); nil keeps the public path only.
    ///   - discovery: Remote-token reacquisition (SPI); nil skips that route.
    ///   - spaces: Space visibility (SPI); nil leaves Spaces unknown.
    init(accessibilityService: AccessibilityProviding,
         skyLight: SkyLightWindowFocus? = SkyLightWindowFocus.makeIfAvailable(),
         discovery: RemoteTokenWindowDiscovery? = RemoteTokenWindowDiscovery.makeIfAvailable(),
         spaces: SpacesProbe? = SpacesProbe.makeIfAvailable()) {
        self.accessibilityService = accessibilityService
        self.skyLight = skyLight
        self.discovery = discovery
        self.spaces = spaces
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

    func reopen(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        guard let bundleURL = app.bundleURL else { return app.activate(options: .activateAllWindows) }
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: NSWorkspace.OpenConfiguration()) { opened, _ in
            if opened == nil { app.activate(options: .activateAllWindows) }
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

    func focusWindow(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        guard let detail = skyLight?.focus(windowID: windowID, pid: pid) else { return .unavailable }
        return .ran(detail: detail)
    }

    func raise(_ element: AXUIElement) -> Bool {
        // AXRaise only: upstream does not pre-write kAXMain (it does so only for sibling selection during a drag).
        AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let app = AXUIElementCreateApplication(pid)
        let focused = Self.element(app, kAXFocusedWindowAttribute).flatMap { accessibilityService.windowID(for: $0) }
        let main = Self.element(app, kAXMainWindowAttribute).flatMap { accessibilityService.windowID(for: $0) }
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let facts = rows.compactMap(SystemWindowFacts.parse)
        return SwitchObservation(frontPID: front, focusedWindow: focused, mainWindow: main,
                                 onScreen: facts.contains { $0.id == windowID },
                                 covered: Self.isCovered(windowID, frontToBack: facts),
                                 visibleSpaces: spaces?.visibleSpaces() ?? [],
                                 windowSpaces: spaces?.spaces(of: windowID) ?? [])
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
