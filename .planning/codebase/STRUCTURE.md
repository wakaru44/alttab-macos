# Codebase Structure

**As-built date:** 2026-12-21 · **Branch:** `evolve` @ `6951391` · 23 Swift source files, one asset catalog, one XCTest target (200 tests).
Architecture diagrams: `.planning/architecture/workspace.dsl`.

## Directory Layout

```
app.alttab-macos/
├── AltTab/                          # Xcode project container
│   ├── AltTab/                      # App target sources (23 .swift files)
│   │   ├── main.swift               # Entry: NSApplication + AppDelegate (skipped under XCTest)
│   │   ├── AppEnvironment.swift     # isUnitTestHost()
│   │   ├── AccessibilityGate.swift  # Subscribe-first, fire-once Accessibility startup
│   │   ├── AppDelegate.swift        # Composition root, status item, wiring
│   │   ├── Protocols.swift          # AccessibilityProviding, WindowEnumerating, ThumbnailCaching, ThumbnailCapturing,
│   │   │                            #   WindowSnapshotting, MRUTracking, WindowTrackingService
│   │   ├── HotkeyManager.swift      # CGEvent tap -> HotkeyInput, applies actions; HotkeyDelegate
│   │   ├── HotkeyStateMachine.swift # Pure idle/active machine (HotkeyInput/Action/Output/Modifiers)
│   │   ├── SwitcherController.swift # HotkeyDelegate + View<->VM binding; SwitcherViewing protocol
│   │   ├── SwitcherViewModel.swift  # Switcher state, session token, off-main load
│   │   ├── SwitcherPanel.swift      # Non-activating NSPanel overlay (SwitcherViewing)
│   │   ├── ThumbnailView.swift      # One window cell
│   │   ├── WindowModel.swift        # WindowInfo struct + _AXUIElementGetWindow SPI declaration only
│   │   ├── AccessibilityService.swift      # AX C API wrapper, global AX timeout
│   │   ├── WindowEnumerationService.swift  # collectWindows (CGWindowList + AX), orderedByMRU
│   │   ├── MRUTracker.swift         # MRU order
│   │   ├── WindowTracker.swift      # NSWorkspace + AXObserverRegistering feeding the MRU (AX IPC on a worker)
│   │   ├── WindowActivator.swift    # Unminimize, activate, raise
│   │   ├── WindowCapture.swift      # Thumbnail pipeline: evict, cached, re-capture
│   │   ├── WindowSnapshotter.swift  # ScreenCaptureSnapshotter + AsyncLimiter (4 captures at a time)
│   │   ├── ThumbnailRepository.swift # NSCache of thumbnails, generations
│   │   ├── PermissionManager.swift  # AccessibilityRequesting: prompt + poll, .accessibilityGranted
│   │   ├── PreferencesMenu.swift    # Status bar menu
│   │   ├── SettingsWindow.swift     # SettingsWindowController
│   │   ├── Info.plist, AltTab.entitlements
│   │   └── Assets.xcassets/         # AppIcon.appiconset
│   ├── AltTabTests/                 # XCTest target (see TESTING.md)
│   │   └── Mocks/  Helpers/  Services/  ViewModels/  Views/  Integration/  SanityTests.swift   # 200 tests
│   ├── AltTab.xcodeproj/            # project.pbxproj, shared scheme
│   └── build/                       # generated, not committed
├── build.sh                         # build / install / run / uninstall
├── Makefile                         # build, test, coverage-check, lint, analyze, ci, run-debug, reset-perms ...
├── .swiftlint.yml                   # SwiftLint config (QA-01)
├── .github/workflows/ci.yml         # CI: lint, analyze, test + coverage gate, build
├── icon_base.svg                    # icon source; `make icon` renders the PNG set
├── README.md  CHANGELOG.md  LICENSE
├── docs/Lessons learnt.md           # TCC / ScreenCaptureKit lessons
├── Screenshots/
└── .planning/                       # GSD: PROJECT, ROADMAP, REQUIREMENTS, STATE, phases/, codebase/, architecture/
```

## Where things are

| Need | File |
|------|------|
| Process entry | `main.swift` |
| Wiring, launch sequence | `AppDelegate.swift` (`applicationDidFinishLaunching`, `accessibilityDidBecomeAvailable`) |
| Accessibility startup, test-host detection | `AccessibilityGate.swift`, `AppEnvironment.swift` |
| Hotkey FSM | `HotkeyStateMachine.swift` (pure); event tap in `HotkeyManager.swift` |
| Hotkey events to ViewModel, click handling | `SwitcherController.swift` |
| Switcher state, session token | `SwitcherViewModel.swift` |
| Window list and filtering | `WindowEnumerationService.swift` |
| MRU | `MRUTracker.swift`, `WindowTracker.swift` |
| Raise a window | `WindowActivator.swift` |
| Thumbnails | `WindowCapture.swift`, `WindowSnapshotter.swift` (also `AsyncLimiter`), `ThumbnailRepository.swift` |
| Overlay UI | `SwitcherPanel.swift`, `ThumbnailView.swift` |
| Protocol seams | `Protocols.swift` (incl. the `WorkExecutor` typealias); `HotkeyDelegate` in `HotkeyManager.swift`, `SwitcherViewing` in `SwitcherController.swift`, `AXObserverRegistering` in `WindowTracker.swift`, `AccessibilityRequesting` in `PermissionManager.swift` |
| Permissions | `PermissionManager.swift`, `SettingsWindow.swift` |
| Bundle ID, signing, SWIFT_VERSION, deployment target | `AltTab.xcodeproj/project.pbxproj` (`com.alttab.app`, macOS 14.0, Swift 5.0) |

## Naming and conventions

- One primary type per file, file named after the type. Exceptions: `WindowModel.swift` (holds `WindowInfo`), `SettingsWindow.swift` (holds `SettingsWindowController`), `WindowSnapshotter.swift` (holds `ScreenCaptureSnapshotter` and `AsyncLimiter`), `Protocols.swift`.
- Protocols name a capability (`WindowEnumerating`, `MRUTracking`); the concrete type names the job (`WindowEnumerationService`, `MRUTracker`). Mocks live in `AltTabTests/Mocks/` as `Mock<Protocol-ish name>.swift`.
- Custom notifications are `Notification.Name` extensions at the bottom of the declaring file (`.accessibilityGranted` in `PermissionManager.swift`). The old `.switcherClickedWindow` is gone; the panel reports clicks through `onSelect`.
- See `CONVENTIONS.md` for style and SwiftLint rules.

## Adding code

- **New service:** define the protocol in `Protocols.swift`, implement in its own file, construct it in `AppDelegate.applicationDidFinishLaunching` and inject by constructor. Add a mock under `AltTabTests/Mocks/`. Add the file to **both** the Xcode target (project.pbxproj) and the C3 view in `.planning/architecture/workspace.dsl`.
- **New view or window:** AppKit subclass, state in a ViewModel, bound by a controller (see `SwitcherController` and the `SwitcherViewing` protocol).
- **New test:** place it under the matching `AltTabTests/` subfolder **and add it to the AltTabTests target**; a file that is only on disk is not compiled (an orphan test file went unnoticed that way until `fa58334` removed it); `.planning/foreman/work/core-fix/pbx_add.py` adds files to the pbxproj with deterministic IDs.

## Special directories

- `AltTab/build/`: generated by `xcodebuild`, not committed; `./build.sh clean` or `make clean` removes it.
- `AltTab/AltTab/Assets.xcassets/AppIcon.appiconset/`: icon PNGs generated from `icon_base.svg` by `make icon`.
- `.planning/foreman/`: lane scratch for the foreman workflow; not product documentation.

## Build configuration

- Target `AltTab`, bundle ID `com.alttab.app`, `LSUIElement` true, minimum macOS 14.0.
- Sandbox off; screen-capture entitlement on; signing is `Automatic` with no team, so ad hoc (grants break on rebuild).
- Commands: `make build`, `make test`, `make lint`, `make ci`, `./build.sh install`. Details in `README.md`.

---

*Structure analysis: 2026-12-21 (as built)*
