/*
 * AltTab architecture workspace (Structurizr DSL), as built on branch `evolve`.
 *
 * Source of truth: .planning/codebase/ARCH-REVIEW.md sections 2-3, re-checked
 * against AltTab/AltTab/*.swift. Every component name below is a Swift type in
 * that folder. See README.md in this directory for how to render and validate.
 *
 * "Containers" here are logical layers inside ONE process (a single macOS
 * agent app), not separate deployables. They map to the Views -> ViewModels ->
 * Services -> Repositories layering required by DOCS-03.
 *
 * Known gaps are written into relationship descriptions instead of hidden:
 *   - SwitcherPanel click handling is not wired (see README.md, "Known gaps").
 */
workspace "AltTab" "Windows-style window switcher for macOS (Option+Tab cycles windows, not apps)." {

    !identifiers hierarchical

    model {
        user = person "macOS User" "Holds Option and taps Tab to pick a window; releases Option to switch."

        alttab = softwareSystem "AltTab" "Menu bar agent (LSUIElement, accessory policy). Intercepts Option+Tab, lists windows in MRU order, activates the chosen one." {

            app = container "Composition Root" "Process entry and dependency wiring. Builds the object graph by constructor injection and binds ViewModel to View." "Swift, AppKit" {
                main = component "main.swift" "Creates NSApplication, installs AppDelegate, runs the event loop." "Swift script entry"
                appDelegate = component "AppDelegate" "Composition root and HotkeyDelegate. Creates every service, binds SwitcherViewModel.onUpdate to SwitcherPanel, starts the hotkey once Accessibility is trusted, owns the status item." "NSApplicationDelegate, HotkeyDelegate"
            }

            input = container "Input" "Global keyboard interception and the hotkey state machine." "Swift, CoreGraphics" {
                hotkeyManager = component "HotkeyManager" "Session-level CGEvent tap on the main run loop. Idle/active state machine: Option+Tab opens, Tab/Shift-Tab/arrows cycle, Esc cancels, Return or Option release confirms. Retries tap creation with backoff." "CGEvent tap, HotkeyDelegate"
            }

            views = container "Views" "AppKit UI: switcher overlay, status bar menu, settings window." "Swift, AppKit" {
                switcherPanel = component "SwitcherPanel" "Non-activating floating NSPanel with a horizontal strip of cells. show() rebuilds every cell on each change." "NSPanel"
                thumbnailView = component "ThumbnailView" "One window cell: thumbnail or app icon, title, app name, selection and hover state." "NSView"
                preferencesMenu = component "PreferencesMenu" "Status bar dropdown: Settings, Launch at Login toggle, Quit." "NSMenu"
                settingsWindow = component "SettingsWindowController" "Permissions status (Accessibility, Screen Recording), refresh button, launch-at-login checkbox." "NSWindowController"
            }

            viewmodel = container "ViewModel" "Switcher state and use cases, free of AppKit view code." "Swift" {
                switcherViewModel = component "SwitcherViewModel" "Holds windows, selectedIndex and isActive. activate / cycleNext / cyclePrevious / confirm / cancel. Notifies the view through onUpdate." "Swift class"
            }

            services = container "Services" "System-API wrappers and window logic, each behind a protocol seam except WindowActivator." "Swift" {
                accessibilityService = component "AccessibilityService" "AX C API wrapper (AccessibilityProviding). Uses private SPI _AXUIElementGetWindow to map AX elements to CGWindowIDs." "AccessibilityProviding"
                windowEnumerationService = component "WindowEnumerationService" "Lists windows (WindowEnumerating): on-screen CGWindowList entries filtered by layer, bounds and own PID, plus minimized windows via AX; sorted by MRU, visible before minimized." "WindowEnumerating"
                mruTracker = component "MRUTracker" "Most-recently-used window order (MRUTracking). Seeded from CGWindowList stacking order, promoted on focus changes and on confirm, pruned each enumeration." "MRUTracking"
                windowTracker = component "WindowTracker" "Feeds the MRU: NSWorkspace app activation and launch/terminate notifications plus one AXObserver per running app for focused-window changes (WindowTrackingService)." "WindowTrackingService"
                windowActivator = component "WindowActivator" "Brings a window forward: unminimize, activate the app, raise and set main. Matches by window ID, then title, then first window. Concrete class, no protocol." "Swift class"
                windowCapture = component "WindowCapture" "Thumbnail capture (ThumbnailCapturing). Returns cached images at once, then captures cache misses with ScreenCaptureKit in the background." "ThumbnailCapturing"
                permissionManager = component "PermissionManager" "Prompts for Accessibility and polls every 2 s until granted, then posts .accessibilityGranted." "Swift class"
                windowInfo = component "WindowInfo" "Value type for one window (ID, owner PID and name, title, bounds, isMinimized, optional thumbnail) plus the _AXUIElementGetWindow declaration." "struct"
            }

            repository = container "Repository" "Thumbnail cache." "Swift, NSCache" {
                thumbnailRepository = component "ThumbnailRepository" "NSCache of NSImage keyed by CGWindowID (ThumbnailCaching). No invalidation: first capture is kept until memory pressure." "ThumbnailCaching"
            }
        }

        axApi = softwareSystem "macOS Accessibility (AX API, TCC)" "AXUIElement and AXObserver for windows, focus and raise; Accessibility permission via AXIsProcessTrusted." "External"
        windowServer = softwareSystem "macOS WindowServer" "CGWindowListCopyWindowInfo for the window list; CGEvent tap for global keyboard events." "External"
        screenCaptureKit = softwareSystem "ScreenCaptureKit" "SCShareableContent and SCScreenshotManager for per-window screenshots; needs Screen Recording permission." "External"
        appKitRuntime = softwareSystem "AppKit / NSWorkspace" "Application activation and launch notifications, NSRunningApplication activation, opening System Settings URLs." "External"
        serviceManagement = softwareSystem "ServiceManagement" "SMAppService.mainApp for Launch at Login." "External"

        // C1: system context
        user -> alttab "Option+Tab, Tab, arrows, Esc, Return; reads the switcher overlay"
        alttab -> axApi "Reads windows, titles, focus; raises and unminimizes windows"
        alttab -> windowServer "Lists on-screen windows; taps keyboard events"
        alttab -> screenCaptureKit "Captures window thumbnails"
        alttab -> appKitRuntime "Observes app activation; activates apps; opens System Settings"
        alttab -> serviceManagement "Registers or unregisters the login item"

        // C2 and C3: composition (AppDelegate constructs everything, constructor injection)
        alttab.app.main -> alttab.app.appDelegate "Instantiates and runs"
        alttab.app.appDelegate -> alttab.services.accessibilityService "Creates"
        alttab.app.appDelegate -> alttab.services.mruTracker "Creates"
        alttab.app.appDelegate -> alttab.services.windowEnumerationService "Creates, injects AX and MRU"
        alttab.app.appDelegate -> alttab.repository.thumbnailRepository "Creates"
        alttab.app.appDelegate -> alttab.services.windowCapture "Creates, injects cache"
        alttab.app.appDelegate -> alttab.services.windowActivator "Creates, injects AX"
        alttab.app.appDelegate -> alttab.services.windowTracker "Creates, injects AX and MRU, calls startTracking()"
        alttab.app.appDelegate -> alttab.services.permissionManager "Creates, calls ensureAccessibility()"
        alttab.app.appDelegate -> alttab.viewmodel.switcherViewModel "Creates, injects enumerator, capture, activator, MRU"
        alttab.app.appDelegate -> alttab.views.switcherPanel "Creates; show(windows:selectedIndex:) and dismiss() from onUpdate"
        alttab.app.appDelegate -> alttab.views.preferencesMenu "Creates, attaches to the status item"
        alttab.app.appDelegate -> alttab.input.hotkeyManager "Creates, sets delegate, calls start()"

        // Input to ViewModel
        alttab.input.hotkeyManager -> alttab.app.appDelegate "HotkeyDelegate: activate, cycleNext, cyclePrevious, confirm, cancel"
        alttab.app.appDelegate -> alttab.viewmodel.switcherViewModel "Forwards hotkey events"
        alttab.viewmodel.switcherViewModel -> alttab.app.appDelegate "onUpdate closure after every state change"
        alttab.services.permissionManager -> alttab.app.appDelegate "Posts .accessibilityGranted; AppDelegate then starts the hotkey"

        // ViewModel to services (protocol-typed except the activator)
        alttab.viewmodel.switcherViewModel -> alttab.services.windowEnumerationService "enumerateWindows() via WindowEnumerating"
        alttab.viewmodel.switcherViewModel -> alttab.services.windowCapture "captureThumbnails(for:completion:) via ThumbnailCapturing"
        alttab.viewmodel.switcherViewModel -> alttab.services.windowActivator "activate(window:) on confirm (concrete type)"
        alttab.viewmodel.switcherViewModel -> alttab.services.mruTracker "promoteToFront(windowID:) on confirm via MRUTracking"
        alttab.viewmodel.switcherViewModel -> alttab.services.windowInfo "Holds [WindowInfo]"

        // Services to services
        alttab.services.windowEnumerationService -> alttab.services.accessibilityService "Minimized windows, titles, window IDs via AccessibilityProviding"
        alttab.services.windowEnumerationService -> alttab.services.mruTracker "Sorts by orderedIDs(), prunes to valid IDs"
        alttab.services.windowEnumerationService -> alttab.services.windowInfo "Builds"
        alttab.services.windowTracker -> alttab.services.accessibilityService "Focused window and window ID via AccessibilityProviding"
        alttab.services.windowTracker -> alttab.services.mruTracker "promoteToFront(windowID:) on focus change"
        alttab.services.windowActivator -> alttab.services.accessibilityService "Unminimize, raise, set main via AccessibilityProviding"
        alttab.services.windowCapture -> alttab.repository.thumbnailRepository "Reads and stores thumbnails via ThumbnailCaching"
        alttab.services.windowCapture -> alttab.services.windowInfo "Returns copies with thumbnails"

        // Views to views
        alttab.views.switcherPanel -> alttab.views.thumbnailView "Creates one cell per window"
        alttab.views.preferencesMenu -> alttab.views.settingsWindow "Opens"

        // Components to external systems
        alttab.input.hotkeyManager -> windowServer "CGEvent.tapCreate at session level; re-enables a disabled tap"
        alttab.services.accessibilityService -> axApi "AXUIElementCopyAttributeValue, AXUIElementPerformAction, _AXUIElementGetWindow (private SPI)"
        alttab.services.windowEnumerationService -> windowServer "CGWindowListCopyWindowInfo (on-screen windows only)"
        alttab.services.mruTracker -> windowServer "CGWindowListCopyWindowInfo to seed the order"
        alttab.services.windowTracker -> appKitRuntime "NSWorkspace didActivate, didLaunch, didTerminate notifications"
        alttab.services.windowTracker -> axApi "AXObserver for focused-window changes"
        alttab.services.windowActivator -> appKitRuntime "NSRunningApplication.activate()"
        alttab.services.windowCapture -> screenCaptureKit "SCShareableContent.current, SCScreenshotManager.captureImage"
        alttab.services.permissionManager -> axApi "AXIsProcessTrustedWithOptions, 2 s poll until granted"
        alttab.app.appDelegate -> axApi "AXIsProcessTrusted() at launch"
        alttab.views.settingsWindow -> windowServer "CGWindowListCopyWindowInfo probe for the Screen Recording status"
        alttab.views.settingsWindow -> appKitRuntime "Opens System Settings privacy panes"
        alttab.views.settingsWindow -> serviceManagement "SMAppService.mainApp status, register, unregister"
        alttab.views.preferencesMenu -> serviceManagement "SMAppService.mainApp register, unregister"
    }

    views {
        systemContext alttab "C1-SystemContext" "C1: AltTab, its user and the macOS services it depends on." {
            include *
            autolayout lr
        }

        container alttab "C2-Containers" "C2: logical layers inside the single AltTab process, plus external macOS services." {
            include *
            autolayout lr
        }

        component alttab.app "C3-CompositionRoot" "C3: what AppDelegate constructs and how it binds the layers." {
            include *
            autolayout lr
        }

        component alttab.input "C3-Input" "C3: HotkeyManager and its collaborators." {
            include *
            autolayout lr
        }

        component alttab.views "C3-Views" "C3: AppKit views and the system services they touch." {
            include *
            autolayout lr
        }

        component alttab.viewmodel "C3-ViewModel" "C3: SwitcherViewModel and the services it drives." {
            include *
            autolayout lr
        }

        component alttab.services "C3-Services" "C3: service components, their protocol seams and macOS APIs." {
            include *
            autolayout lr
        }

        styles {
            element "Person" {
                shape Person
                background #1f3a5f
                color #ffffff
            }
            element "Software System" {
                background #2d5d8f
                color #ffffff
            }
            element "External" {
                background #8a8a8a
                color #ffffff
            }
            element "Container" {
                background #3d7ab5
                color #ffffff
            }
            element "Component" {
                background #7fb2e0
                color #0b2239
            }
        }
    }
}
