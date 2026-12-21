# Codebase Structure

**As-built date:** 2026-12-21 · **Branch:** `evolve` · 18 Swift source files, one asset catalog, one XCTest target.
Architecture diagrams: `.planning/architecture/workspace.dsl`.

## Directory Layout

```
app.alttab-macos/
├── AltTab/                          # Xcode project container
│   ├── AltTab/                      # App target sources (18 .swift files)
│   │   ├── main.swift               # Entry: NSApplication + AppDelegate
│   │   ├── AppDelegate.swift        # Composition root, HotkeyDelegate, View<->VM binding
│   │   ├── Protocols.swift          # AccessibilityProviding, WindowEnumerating, ThumbnailCaching,
│   │   │                            #   ThumbnailCapturing, MRUTracking, WindowTrackingService
│   │   ├── HotkeyManager.swift      # CGEvent tap + idle/active state machine, HotkeyDelegate
│   │   ├── SwitcherViewModel.swift  # Switcher state and use cases
│   │   ├── SwitcherPanel.swift      # Non-activating NSPanel overlay
│   │   ├── ThumbnailView.swift      # One window cell
│   │   ├── WindowModel.swift        # WindowInfo struct + _AXUIElementGetWindow SPI declaration only
│   │   ├── AccessibilityService.swift      # AX C API wrapper
│   │   ├── WindowEnumerationService.swift  # CGWindowList + AX window listing, MRU sort
│   │   ├── MRUTracker.swift         # MRU order
│   │   ├── WindowTracker.swift      # NSWorkspace + per-pid AXObserver feeding the MRU
│   │   ├── WindowActivator.swift    # Unminimize, activate, raise
│   │   ├── WindowCapture.swift      # ScreenCaptureKit thumbnails
│   │   ├── ThumbnailRepository.swift # NSCache of thumbnails
│   │   ├── PermissionManager.swift  # Accessibility prompt + poll, .accessibilityGranted
│   │   ├── PreferencesMenu.swift    # Status bar menu
│   │   ├── SettingsWindow.swift     # SettingsWindowController
│   │   ├── Info.plist, AltTab.entitlements
│   │   └── Assets.xcassets/         # AppIcon.appiconset
│   ├── AltTabTests/                 # XCTest target (see TESTING.md)
│   │   └── Mocks/  Helpers/  Services/  ViewModels/  Integration/  SanityTests.swift   # 60 tests
│   ├── AltTab.xcodeproj/            # project.pbxproj, shared scheme
│   └── build/                       # generated, not committed
├── build.sh                         # build / install / run / uninstall
├── Makefile                         # build, test, lint, analyze, ci, run-debug, reset-perms ...
├── .swiftlint.yml                   # SwiftLint config (QA-01)
├── .github/workflows/ci.yml         # CI (owned by the CI lane, Phase 5)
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
| Wiring, launch sequence, permission orchestration | `AppDelegate.swift` (`applicationDidFinishLaunching`, line 42) |
| Hotkey FSM | `HotkeyManager.swift` (`handleEvent`, line 161) |
| Switcher state | `SwitcherViewModel.swift` |
| Window list and filtering | `WindowEnumerationService.swift` |
| MRU | `MRUTracker.swift`, `WindowTracker.swift` |
| Raise a window | `WindowActivator.swift` |
| Thumbnails | `WindowCapture.swift`, `ThumbnailRepository.swift` |
| Overlay UI | `SwitcherPanel.swift`, `ThumbnailView.swift` |
| Protocol seams | `Protocols.swift` (`HotkeyDelegate` is in `HotkeyManager.swift`) |
| Permissions | `PermissionManager.swift`, `SettingsWindow.swift` |
| Bundle ID, signing, SWIFT_VERSION, deployment target | `AltTab.xcodeproj/project.pbxproj` (`com.alttab.app`, macOS 14.0, Swift 5.0) |

## Naming and conventions

- One primary type per file, file named after the type. Exceptions: `WindowModel.swift` (holds `WindowInfo`), `SettingsWindow.swift` (holds `SettingsWindowController`), `Protocols.swift`.
- Protocols name a capability (`WindowEnumerating`, `MRUTracking`); the concrete type names the job (`WindowEnumerationService`, `MRUTracker`). Mocks live in `AltTabTests/Mocks/` as `Mock<Protocol-ish name>.swift`.
- Custom notifications are `Notification.Name` extensions at the bottom of the declaring file (`.accessibilityGranted` in `PermissionManager.swift`, `.switcherClickedWindow` in `SwitcherPanel.swift`).
- See `CONVENTIONS.md` for style and SwiftLint rules.

## Adding code

- **New service:** define the protocol in `Protocols.swift`, implement in its own file, construct it in `AppDelegate.applicationDidFinishLaunching` and inject by constructor. Add a mock under `AltTabTests/Mocks/`. Add the file to **both** the Xcode target (project.pbxproj) and the C3 view in `.planning/architecture/workspace.dsl`.
- **New view or window:** AppKit subclass, state in a ViewModel, bound by a closure in `AppDelegate`.
- **New test:** place it under the matching `AltTabTests/` subfolder **and add it to the AltTabTests target**; a file that is only on disk is not compiled (an orphan test file went unnoticed that way until `fa58334` removed it).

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
