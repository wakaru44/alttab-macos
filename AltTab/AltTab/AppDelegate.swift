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

class AppDelegate: NSObject, NSApplicationDelegate {

    // MARK: - Services (created once, injected via constructors)

    private var accessibilityService: AccessibilityService!
    private var mruTracker: MRUTracker!
    private var windowEnumerator: WindowEnumerationService!
    private var thumbnailCache: ThumbnailRepository!
    private var windowCapture: WindowCapture!
    private var windowActivator: WindowActivator!
    private var windowTracker: WindowTracker!
    private var switcherViewModel: SwitcherViewModel!
    private var switcherController: SwitcherController!

    // MARK: - UI

    private var statusItem: NSStatusItem!
    private var preferencesMenu: PreferencesMenu!
    private var hotkeyManager: HotkeyManager!
    private var switcherPanel: SwitcherPanel!
    private var permissionManager: PermissionManager!

    // Force unwrap safe: All properties initialized in applicationDidFinishLaunching before any access

    // swiftlint:disable:next function_body_length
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
        windowTracker = WindowTracker(
            accessibilityService: accessibilityService,
            mruTracker: mruTracker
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

        if AXIsProcessTrusted() {
            hotkeyManager.start()
            NSLog("AltTab: Accessibility already granted, hotkey active")
        } else {
            NSLog("AltTab: Accessibility not yet trusted, will recheck before prompting")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self else { return }
                if AXIsProcessTrusted() {
                    NSLog("AltTab: Accessibility granted after brief wait, hotkey active")
                    self.accessibilityDidBecomeAvailable()
                } else {
                    NSLog("AltTab: Accessibility still not trusted, prompting user")
                    self.permissionManager.ensureAccessibility()
                    NotificationCenter.default.addObserver(
                        forName: .accessibilityGranted, object: nil, queue: .main
                    ) { [weak self] _ in
                        NSLog("AltTab: Accessibility granted, starting hotkey manager")
                        self?.accessibilityDidBecomeAvailable()
                    }
                }
            }
        }
    }

    /// Everything that needs Accessibility and could not start before the grant.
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
