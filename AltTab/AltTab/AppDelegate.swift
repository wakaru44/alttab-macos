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
/// runs as an XCTest host (see `main.swift`).
class AppDelegate: NSObject, NSApplicationDelegate {

    // MARK: - Services (created once, injected via constructors)

    private var accessibilityService: AccessibilityService!
    private var mruTracker: MRUTracker!
    private var windowEnumerator: WindowEnumerationService!
    private var thumbnailCache: ThumbnailRepository!
    private var windowCapture: WindowCapture!
    private var windowActivator: WindowActivator!
    private var windowStore: WindowStore!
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
        mruTracker = MRUTracker()
        windowEnumerator = WindowEnumerationService(
            accessibilityService: accessibilityService,
            mruTracker: mruTracker
        )
        thumbnailCache = ThumbnailRepository()
        windowCapture = WindowCapture(thumbnailCache: thumbnailCache)
        windowActivator = WindowActivator(accessibilityService: accessibilityService)
        windowStore = WindowStore()
        windowTracker = WindowTracker(
            accessibilityService: accessibilityService,
            store: windowStore
        )
        windowTracker.startTracking()

        switcherPanel = SwitcherPanel()
        switcherViewModel = SwitcherViewModel(
            windowEnumerator: windowEnumerator,
            thumbnailCapture: windowCapture,
            windowActivator: windowActivator,
            mruTracker: mruTracker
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

    /// Everything that needs Accessibility and could not start before the grant.
    /// Idempotent for the tracker, so it is harmless that it also runs when the app was already trusted.
    private func accessibilityDidBecomeAvailable() {
        hotkeyManager.start()
        windowTracker.accessibilityGranted()
    }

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
