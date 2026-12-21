import Cocoa
import ApplicationServices

/// Registers per-app AX observers for focused-window changes (system AX in the app, a stub in tests).
protocol AXObserverRegistering: AnyObject {
    /// Observes `pid`'s focused-window changes, calling back with `context`.
    /// Returns nil when registration fails (e.g. Accessibility not granted yet, app not ready).
    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject?
    func unregister(_ observer: AnyObject, pid: pid_t)
}

/// Keeps MRU order current: app activation (NSWorkspace) and intra-app focus changes (AXObserver).
final class WindowTracker: WindowTrackingService {

    private let accessibilityService: AccessibilityProviding
    private let mruTracker: MRUTracking
    private let registrar: AXObserverRegistering
    private let runningAppPIDs: () -> [pid_t]
    private let notificationCenter: NotificationCenter
    private let selfPID = ProcessInfo.processInfo.processIdentifier

    private var axObservers: [pid_t: AnyObject] = [:]
    private var workspaceTokens: [NSObjectProtocol] = []
    private(set) var isTracking = false

    init(accessibilityService: AccessibilityProviding,
         mruTracker: MRUTracking,
         registrar: AXObserverRegistering = SystemAXObserverRegistrar(),
         runningAppPIDs: @escaping () -> [pid_t] = WindowTracker.regularAppPIDs,
         notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.accessibilityService = accessibilityService
        self.mruTracker = mruTracker
        self.registrar = registrar
        self.runningAppPIDs = runningAppPIDs
        self.notificationCenter = notificationCenter
    }

    deinit {
        stopTracking()
    }

    /// PIDs of running regular (Dock) apps.
    static func regularAppPIDs() -> [pid_t] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map { $0.processIdentifier }
    }

    var observedPIDs: Set<pid_t> { Set(axObservers.keys) }

    // MARK: - WindowTrackingService

    /// Idempotent: a second call while tracking does nothing.
    func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        observeWorkspace()
        installAXObserversForRunningApps()
    }

    /// Removes every workspace observer by its token and every AX observer.
    func stopTracking() {
        workspaceTokens.forEach { notificationCenter.removeObserver($0) }
        workspaceTokens.removeAll()
        for pid in Array(axObservers.keys) {
            removeAXObserver(for: pid)
        }
        isTracking = false
    }

    /// AX observers cannot register before the Accessibility grant: re-arm them for all running apps.
    func accessibilityGranted() {
        guard isTracking else { return }
        installAXObserversForRunningApps()
    }

    // MARK: - Workspace notifications (TRACK-02..05, TRACK-08)

    private func observeWorkspace() {
        workspaceTokens.append(notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = Self.app(in: notification) else { return }
            self?.appActivated(pid: app.processIdentifier)
        })
        workspaceTokens.append(notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = Self.app(in: notification) else { return }
            self?.appLaunched(pid: app.processIdentifier, isRegular: app.activationPolicy == .regular)
        })
        workspaceTokens.append(notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = Self.app(in: notification) else { return }
            self?.removeAXObserver(for: app.processIdentifier)
        })
    }

    private static func app(in notification: Notification) -> NSRunningApplication? {
        notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }

    /// Promotes the app's focused window; also arms its AX observer if an earlier attempt failed
    /// (apps that just launched often reject AX registration until they finish launching).
    func appActivated(pid: pid_t) {
        if pid != selfPID {
            installAXObserver(for: pid)
        }
        guard let focusedWindow = accessibilityService.focusedWindow(for: pid),
              let windowID = accessibilityService.windowID(for: focusedWindow) else { return }
        mruTracker.promoteToFront(windowID: windowID)
    }

    func appLaunched(pid: pid_t, isRegular: Bool) {
        guard isRegular else { return }
        installAXObserver(for: pid)
    }

    // MARK: - AXObserver (TRACK-01, TRACK-06)

    private func installAXObserversForRunningApps() {
        for pid in runningAppPIDs() where pid != selfPID {
            installAXObserver(for: pid)
        }
    }

    /// Keeps an observer only when registration succeeded, so a failed attempt is retried later.
    private func installAXObserver(for pid: pid_t) {
        guard axObservers[pid] == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let observer = registrar.register(pid: pid, context: context) {
            axObservers[pid] = observer
        }
    }

    private func removeAXObserver(for pid: pid_t) {
        guard let observer = axObservers.removeValue(forKey: pid) else { return }
        registrar.unregister(observer, pid: pid)
    }

    // MARK: - AXObserver Callback Handler

    func handleFocusedWindowChanged(_ element: AXUIElement) {
        guard let windowID = accessibilityService.windowID(for: element) else { return }
        mruTracker.promoteToFront(windowID: windowID)
    }
}

// MARK: - System registrar

/// Real AX registration: create an observer, add the focused-window notification, attach to the main run loop.
final class SystemAXObserverRegistrar: AXObserverRegistering {

    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject? {
        var observer: AXObserver?
        guard AXObserverCreate(pid, windowTrackerAXCallback, &observer) == .success,
              let observer = observer else { return nil }

        let axApp = AXUIElementCreateApplication(pid)
        let result = AXObserverAddNotification(observer, axApp,
                                               kAXFocusedWindowChangedNotification as CFString, context)
        guard result == .success || result == .notificationAlreadyRegistered else { return nil }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return observer
    }

    func unregister(_ observer: AnyObject, pid: pid_t) {
        // Force cast safe: only AXObservers created in register(pid:context:) reach this method
        let axObserver = observer as! AXObserver // swiftlint:disable:this force_cast
        let axApp = AXUIElementCreateApplication(pid)
        AXObserverRemoveNotification(axObserver, axApp, kAXFocusedWindowChangedNotification as CFString)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(axObserver), .commonModes)
    }
}

// MARK: - C Callback

private func windowTrackerAXCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo = userInfo else { return }
    let tracker = Unmanaged<WindowTracker>.fromOpaque(userInfo).takeUnretainedValue()
    tracker.handleFocusedWindowChanged(element)
}
