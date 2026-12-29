//
//  AppDelegate.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Application lifecycle and DI composition root. Creates all services via
//  constructor injection and wires them together. SwitcherController binds the
//  panel to SwitcherViewModel and receives hotkey events. No business logic here.
//
//  Author:  Sergio Farfan <sergio.farfan@gmail.com>
//  Version: 2.0.0
//  Date:    2026-04-06
//  License: MIT
//

import Cocoa
import ServiceManagement

/// Composition root: builds the object graph once at launch (constructor injection, no singletons)
/// and holds it for the life of the process. Contains no switching logic. Not instantiated when the app
/// runs as an XCTest host (see `main.swift`). Main actor: it builds and holds UI (08-05).
@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {

    // MARK: - Services (created once, injected via constructors)

    private var accessibilityService: AccessibilityService!
    private var windowCapture: WindowCapture!
    private var windowSwitcher: WindowSwitcher!
    private var windowStore: WindowStore!
    private var windowFacts: WindowFactsProviding!
    private var windowTracker: WindowTracker!
    private var switcherViewModel: SwitcherViewModel!
    private var switcherController: SwitcherController!

    // MARK: - UI

    private var statusItem: NSStatusItem!
    private var preferencesMenu: PreferencesMenu!
    private var hotkeyManager: HotkeyManager!
    private var switcherPanel: SwitcherPanel!
    private var permissionManager: PermissionManager!
    // Properties are implicitly unwrapped because they are assigned in `applicationDidFinishLaunching`
    // (the system creates the delegate before launch finishes) and are never read earlier.
    private var accessibilityGate: AccessibilityGate!
    #if DEBUG
    /// The trace recorder (08-02): Debug builds only, always on.
    private var traceSession: TraceSession?
    #endif
    /// MetricKit diagnostics written next to the traces (08-06, all builds).
    private let metricKit = MetricKitSink()

    /// Subscribes to MetricKit as early as possible (the delegate exists only outside the XCTest host, `main.swift`).
    override init() {
        super.init()
        metricKit.start()
    }

    // Force unwrap safe: All properties initialized in applicationDidFinishLaunching before any access

    /// Order matters: services first, then the ViewModel, then the controller that binds view, ViewModel and
    /// hotkeys. The tracker starts before Accessibility is granted; observers it cannot register yet are
    /// retried by `accessibilityGranted()`.
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSLog("AltTab: applicationDidFinishLaunching")
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()
        permissionManager = PermissionManager()

        // Compose dependency graph
        accessibilityService = AccessibilityService()
        windowCapture = WindowCapture()
        let (control, runningAppPIDs) = makeSeams()
        windowSwitcher = WindowSwitcher(
            control: control,
            onAppFallback: { [weak self] pid in self?.windowTracker.rescan(pid: pid) })
        windowStore = WindowStore()
        // The store, not each switcher open, tells the thumbnail module which windows died.
        windowStore.onWindowsRemoved = { [weak self] ids in self?.windowCapture.forget(windowIDs: ids) }
        windowTracker = WindowTracker(
            accessibilityService: accessibilityService,
            store: windowStore,
            facts: windowFacts,
            runningAppPIDs: runningAppPIDs
        )
        #if DEBUG
        if let traceSession = traceSession {
            traceSession.attach(tracker: windowTracker, store: windowStore, switcher: windowSwitcher)
            traceSession.start(store: windowStore)
            preferencesMenu.addDebugItem(title: "Save Trace…", target: traceSession,
                                         action: #selector(TraceSession.saveInteractively))
        }
        #endif
        windowTracker.startTracking()

        switcherPanel = SwitcherPanel()
        switcherViewModel = SwitcherViewModel(
            store: windowStore,
            thumbnailCapture: windowCapture,
            switcher: windowSwitcher,
            onOpen: { [weak self] in self?.switcherOpened() }
        )

        hotkeyManager = HotkeyManager()

        // Bind ViewModel <-> View and route hotkey events (HotkeyManager holds its delegate weakly)
        switcherController = SwitcherController(
            viewModel: switcherViewModel,
            view: switcherPanel,
            endHotkeySession: { [weak self] in self?.hotkeyManager.endSession() }
        )
        hotkeyManager.delegate = switcherController

        accessibilityGate = AccessibilityGate(
            isTrusted: { AXIsProcessTrusted() },
            requester: permissionManager,
            onAvailable: { [weak self] in
                NSLog("AltTab: Accessibility available, starting hotkey and AX observers")
                self?.accessibilityDidBecomeAvailable()
            }
        )
        // Startup that needs Accessibility (event tap, AX observers) runs once, when access becomes available.
        accessibilityGate.start()
    }

    /// The system seams (sets `windowFacts`). Debug: the same seams behind recording decorators (08-02).
    private func makeSeams() -> (control: WindowControlling, runningAppPIDs: () -> [pid_t]) {
        if !accessibilityService.canIdentifyWindows { preferencesMenu.addCompatibilityWarning() }
        let control = SystemWindowControl(accessibilityService: accessibilityService)
        let facts = SystemWindowFacts(accessibilityService: accessibilityService)
        #if DEBUG
        let session = TraceSession.makeForApp(spi: Self.spiAvailability())
        traceSession = session
        windowFacts = TracingWindowFacts(wrapping: facts, recorder: session.recorder)
        return (TracingWindowControl(wrapping: control, recorder: session.recorder),
                TracingWindowFacts.runningAppPIDs(WindowTracker.regularAppPIDs, recorder: session.recorder))
        #else
        windowFacts = facts
        return (control, WindowTracker.regularAppPIDs)
        #endif
    }

    /// Everything that needs Accessibility and could not start before the grant.
    /// Idempotent for the tracker, so it is harmless that it also runs when the app was already trusted.
    private func accessibilityDidBecomeAvailable() {
        hotkeyManager.start()
        windowTracker.accessibilityGranted()
    }

    /// Every switcher open: liveness pass; in Debug builds also the store dump (`WindowDiagnostics`).
    private func switcherOpened() {
        windowTracker.receive(.switcherOpened)
        #if DEBUG
        WindowDiagnostics.dump(store: windowStore, facts: windowFacts)
        #endif
    }

    #if DEBUG
    /// Which SPI symbols resolved on this machine, for the trace header.
    private static func spiAvailability() -> [String: Bool] {
        ["windowID": WindowIDLookup.system != nil,
         "remoteTokenDiscovery": RemoteTokenWindowDiscovery.makeIfAvailable() != nil,
         "spaces": SpacesProbe.makeIfAvailable() != nil,
         "skyLightFocus": SkyLightWindowFocus.makeIfAvailable() != nil]
    }
    #endif

    // MARK: - Status Bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "rectangle.on.rectangle",
                                  accessibilityDescription: "AltTab") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "⌥⇥"
            }
        }
        preferencesMenu = PreferencesMenu()
        statusItem.menu = preferencesMenu.menu
        NSLog("AltTab: Status item installed")
    }
}
