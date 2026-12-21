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
 * Status: reflects Phase 6 (commit 1467df8): click-to-switch wired through
 * SwitcherController, pure HotkeyStateMachine, session-tokened ViewModel,
 * ScreenCaptureSnapshotter behind WindowSnapshotting. Open gaps are listed in
 * README.md ("Known gaps").
 */
workspace "AltTab" "Windows-style window switcher for macOS (Option+Tab cycles windows, not apps)." {

    !identifiers hierarchical

    model {
        user = person "macOS User" "Holds Option and taps Tab to pick a window; releases Option to switch."

        alttab = softwareSystem "AltTab" "Menu bar agent (LSUIElement, accessory policy). Intercepts Option+Tab, lists windows in MRU order, activates the chosen one." {

            app = container "Composition Root" "Process entry and dependency wiring. Builds the object graph by constructor injection and hands the view and ViewModel to SwitcherController." "Swift, AppKit" {
                main = component "main.swift" "Creates NSApplication, installs AppDelegate, runs the event loop." "Swift script entry"
                appDelegate = component "AppDelegate" "Composition root. Creates every service, the SwitcherController and the hotkey manager; once Accessibility is trusted starts the hotkey and re-arms the tracker (accessibilityDidBecomeAvailable); owns the status item." "NSApplicationDelegate"
            }

            input = container "Input" "Global keyboard interception and the hotkey state machine." "Swift, CoreGraphics" {
                hotkeyManager = component "HotkeyManager" "Session-level CGEvent tap on the main run loop. Maps CGEvents to HotkeyInput, applies the machine's action and swallow decision, calls HotkeyDelegate. Retries tap creation with backoff, re-enables a disabled tap, endSession() resets the machine after a click." "CGEvent tap"
                hotkeyStateMachine = component "HotkeyStateMachine" "Pure idle/active state machine (HotkeyInput in, HotkeyOutput out; no CGEvent, queue or delegate). Option+Tab opens, Option+Shift+Tab opens reversed, Tab/Shift-Tab/arrows cycle, Esc cancels, Return or Option release confirms; Cmd/Ctrl+Option+Tab are not intercepted." "Swift struct"
            }

            views = container "Views" "AppKit UI: switcher overlay, status bar menu, settings window." "Swift, AppKit" {
                switcherPanel = component "SwitcherPanel" "Non-activating floating NSPanel with a horizontal strip of cells. show() rebuilds every cell on each change." "NSPanel"
                thumbnailView = component "ThumbnailView" "One window cell: thumbnail or app icon, title, app name, selection and hover state." "NSView"
                preferencesMenu = component "PreferencesMenu" "Status bar dropdown: Settings, Launch at Login toggle, Quit." "NSMenu"
                settingsWindow = component "SettingsWindowController" "Permissions status (Accessibility, Screen Recording), refresh button, launch-at-login checkbox." "NSWindowController"
            }

            viewmodel = container "ViewModel" "Switcher state, use cases and the view/hotkey binding." "Swift" {
                switcherViewModel = component "SwitcherViewModel" "Holds windows, selectedIndex, isActive. activate(reverse:) starts a session (sessionID): windows are collected off main, ordered by MRU on main, late results of older sessions are dropped, input during loading is replayed. confirm / confirmSelection(at:) / cancel. Notifies through onUpdate." "Swift class"
                switcherController = component "SwitcherController" "Binds SwitcherViewing (SwitcherPanel) and SwitcherViewModel both ways and is the HotkeyDelegate: hotkey events become ViewModel actions, a thumbnail click confirms that window and ends the hotkey session." "HotkeyDelegate"
            }

            services = container "Services" "System-API wrappers and window logic, each behind a protocol seam except WindowActivator." "Swift" {
                accessibilityService = component "AccessibilityService" "AX C API wrapper (AccessibilityProviding). Sets a global AX messaging timeout (0.5 s, retried until Accessibility is trusted). Uses private SPI _AXUIElementGetWindow to map AX elements to CGWindowIDs." "AccessibilityProviding"
                windowEnumerationService = component "WindowEnumerationService" "Lists windows (WindowEnumerating): collectWindows() gathers on-screen CGWindowList entries filtered by layer, bounds and own PID plus minimized windows via AX (safe off main); orderedByMRU() prunes and sorts on main, visible before minimized." "WindowEnumerating"
                mruTracker = component "MRUTracker" "Most-recently-used window order (MRUTracking). Seeded from CGWindowList stacking order, promoted on focus changes and on confirm, pruned each enumeration." "MRUTracking"
                windowTracker = component "WindowTracker" "Feeds the MRU: NSWorkspace app activation and launch/terminate notifications (removed by token) plus one AXObserver per running app via AXObserverRegistering; accessibilityGranted() re-arms observers that failed before the grant (WindowTrackingService)." "WindowTrackingService"
                windowActivator = component "WindowActivator" "Brings a window forward: unminimize, activate the app, raise and set main. Matches by window ID, then title, then first window. Concrete class, no protocol." "Swift class"
                windowCapture = component "WindowCapture" "Thumbnail pipeline (ThumbnailCapturing). Evicts cache entries of closed windows, delivers cached images at once, then re-captures every visible window in the background through WindowSnapshotting and delivers fresh images on main." "ThumbnailCapturing"
                screenCaptureSnapshotter = component "ScreenCaptureSnapshotter" "ScreenCaptureKit implementation of WindowSnapshotting (file WindowSnapshotter.swift): one SCShareableContent fetch, up to 4 concurrent captures, tolerant of duplicate window IDs." "WindowSnapshotting"
                permissionManager = component "PermissionManager" "Prompts for Accessibility and polls every 2 s until granted, then posts .accessibilityGranted." "Swift class"
                windowInfo = component "WindowInfo" "Value type for one window (ID, owner PID and name, title, bounds, isMinimized, optional thumbnail) plus the _AXUIElementGetWindow declaration." "struct"
            }

            repository = container "Repository" "Thumbnail cache." "Swift, NSCache" {
                thumbnailRepository = component "ThumbnailRepository" "NSCache of NSImage keyed by CGWindowID (ThumbnailCaching). removeAll(except:) evicts closed windows on each open." "ThumbnailCaching"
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
        alttab.app.appDelegate -> alttab.views.switcherPanel "Creates"
        alttab.app.appDelegate -> alttab.viewmodel.switcherController "Creates with the ViewModel, the panel (SwitcherViewing) and an endSession closure"
        alttab.app.appDelegate -> alttab.views.preferencesMenu "Creates, attaches to the status item"
        alttab.app.appDelegate -> alttab.input.hotkeyManager "Creates, sets the controller as delegate, calls start()"

        // Input to ViewModel (through SwitcherController)
        alttab.input.hotkeyManager -> alttab.input.hotkeyStateMachine "Feeds HotkeyInput, applies HotkeyOutput (action, swallow)"
        alttab.input.hotkeyManager -> alttab.viewmodel.switcherController "HotkeyDelegate: activate, activateReverse, cycleNext, cyclePrevious, confirm, cancel"
        alttab.viewmodel.switcherController -> alttab.viewmodel.switcherViewModel "Calls activate, cycle, confirm, confirmSelection(at:), cancel"
        alttab.viewmodel.switcherViewModel -> alttab.viewmodel.switcherController "onUpdate closure after every state change"
        alttab.viewmodel.switcherController -> alttab.views.switcherPanel "show(windows:selectedIndex:) and dismiss()"
        alttab.views.switcherPanel -> alttab.viewmodel.switcherController "onSelect(index) when a thumbnail is clicked"
        alttab.viewmodel.switcherController -> alttab.input.hotkeyManager "endSession() after a click confirmed"
        alttab.services.permissionManager -> alttab.app.appDelegate "Posts .accessibilityGranted; AppDelegate then starts the hotkey and re-arms the tracker"
        alttab.app.appDelegate -> alttab.services.windowTracker "accessibilityGranted() after the grant"

        // ViewModel to services (protocol-typed except the activator)
        alttab.viewmodel.switcherViewModel -> alttab.services.windowEnumerationService "collectWindows() off main, orderedByMRU() on main via WindowEnumerating"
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
        alttab.services.windowCapture -> alttab.repository.thumbnailRepository "Reads, stores and evicts (removeAll(except:)) thumbnails via ThumbnailCaching"
        alttab.services.windowCapture -> alttab.services.screenCaptureSnapshotter "snapshots(of:) via WindowSnapshotting"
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
        alttab.services.screenCaptureSnapshotter -> screenCaptureKit "SCShareableContent.current, SCScreenshotManager.captureImage"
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

        component alttab.app "C3-CompositionRoot" "C3: what AppDelegate constructs and wires, including SwitcherController." {
            include *
            autolayout lr
        }

        component alttab.input "C3-Input" "C3: HotkeyManager, the pure HotkeyStateMachine and the controller it calls." {
            include *
            autolayout lr
        }

        component alttab.views "C3-Views" "C3: AppKit views and the system services they touch." {
            include *
            autolayout lr
        }

        component alttab.viewmodel "C3-ViewModel" "C3: SwitcherViewModel, SwitcherController and the services and views around them." {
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
