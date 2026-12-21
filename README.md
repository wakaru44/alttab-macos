<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_14%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+">
  <a href="https://github.com/wakaru44/alttab-macos/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/wakaru44/alttab-macos/ci.yml?branch=evolve&style=flat-square&label=CI" alt="CI"></a>
  <img src="https://img.shields.io/badge/coverage-68%25-brightgreen?style=flat-square" alt="Coverage 68%">
  <img src="https://img.shields.io/github/license/sergio-farfan/alttab-macos?style=flat-square" alt="MIT License">
  <img src="https://img.shields.io/github/v/release/sergio-farfan/alttab-macos?style=flat-square&label=version" alt="Version">
  <img src="https://img.shields.io/github/stars/sergio-farfan/alttab-macos?style=flat-square" alt="Stars">
</p>

# AltTab

**Windows-style window switcher for macOS.**

<p align="center">
  <img src="Screenshots/AltTab1.jpg" alt="AltTab menu bar menu" width="320">
</p>

macOS Cmd-Tab switches between *applications*. AltTab switches between *windows* — just like Alt-Tab on Windows. Hold Option, tap Tab to see the open windows of the current Space, cycle through them, and release to switch.

## Features

- **Option-Tab** opens the switcher, **Tab** cycles forward, releasing Option switches to the highlighted window
- **Option-Shift-Tab** opens it with the last window selected
- **Click a thumbnail** to switch to that window straight away
- **Shift-Tab** and the **←** / **→** arrow keys move the highlight backward / forward
- **Return** confirms, **Escape** cancels without switching
- Window titles through the Accessibility API, so they work without Screen Recording
- Window thumbnails through ScreenCaptureKit when Screen Recording is granted (refreshed on every open); app icons otherwise
- Includes minimized windows (listed after visible ones, restored on switch)
- MRU (most recently used) ordering, including switches between windows of the same app
- Menu bar utility, no Dock icon
- Launch at Login (`SMAppService`)
- Zero dependencies: pure Swift + AppKit, 23 source files, 200 unit and integration tests

## Limitations

AltTab is a work in progress. What does not work today, so you are not surprised:

- **Only windows on the current Space are listed.** Windows on other Spaces, in other fullscreen apps, and in hidden (Cmd-H) apps do not appear.
- **No preferences.** The hotkey (Option-Tab), appearance and app exclusions are fixed. There is no setting to turn thumbnails on or off: capture is attempted on every open and falls back to icons when Screen Recording is missing.
- **Hover does not select**, and there are no in-switcher actions (quit, close, minimize, hide).
- The switcher uses `NSScreen.main`, which with multiple displays is usually the menu-bar screen rather than the one you are working on (not yet verified at runtime), and it shows a single scrolling row.
- **Ad hoc signing.** Every rebuild looks like a new app to macOS, so permission grants can stop working (see [Permissions](#permissions)).
- Click-to-switch, reverse open, fresh thumbnails and the hung-app timeout are covered by unit tests but still need a check in a real session (`.planning/phases/06-core-switcher-correctness/06-HUMAN-UAT.md`).

The full list with code references is in `.planning/codebase/ARCH-REVIEW.md` (see "Status after Phase 6") and `.planning/codebase/CONCERNS.md`.

## Quick Start

```bash
git clone https://github.com/sergio-farfan/alttab-macos.git
cd alttab-macos
./build.sh install
open ~/Applications/AltTab.app
```

Then grant **Accessibility** permission when prompted (System Settings → Privacy & Security → Accessibility).

## Prerequisites

| Requirement | Details |
|-------------|---------|
| **macOS** | 14.0+ (Sonoma, Sequoia) |
| **Xcode** | Full install from App Store (not just Command Line Tools) |
| **SwiftLint** | Only for `make lint` / `make ci` |

<details>
<summary>First time with Xcode?</summary>

If you just installed Xcode, you may need to run:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
sudo xcodebuild -runFirstLaunch
```
</details>

## Install

### User install (recommended)

Installs to `~/Applications` — no sudo required.

```bash
./build.sh install
```

### System-wide install

Installs to `/Applications` — requires sudo.

```bash
sudo ./build.sh install --system
```

## Permissions

| Permission | Required | Why |
|-----------|----------|-----|
| **Accessibility** | Yes | CGEvent tap for the global hotkey; AXUIElement for window titles, focus tracking, unminimize and raise |
| **Screen Recording** | Optional | ScreenCaptureKit window thumbnails. Without it AltTab shows app icons |

Grant in **System Settings → Privacy & Security → Accessibility** (and optionally **Screen Recording**). On first launch AltTab prompts for Accessibility and starts the hotkey once it is granted. **Settings…** in the menu bar shows the status; use **Refresh Status** after changing a grant.

> **Note:** Screen Recording is optional and there is no menu switch for it. If it is not granted, thumbnail capture fails quietly and the icon is shown. The Settings "Screen Recording" indicator is not reliable yet and can say "Granted" when it is not.

### Permissions stop working after a rebuild (TCC reset)

Local builds are ad hoc signed, so macOS treats each rebuild as a different app and may keep a stale grant or denial. To start clean:

```bash
make reset-perms        # kills AltTab, runs tccutil reset for Accessibility and ScreenCapture (com.alttab.app), removes AltTab/build
```

Then rebuild, relaunch and grant again. If that is not enough, `make reset-perms-deep` also clears the TCC ad hoc signature cache and restarts `tccd` (it asks for sudo). Background: `docs/Lessons learnt.md`. A stable fix needs Developer ID signing, which is not set up yet.

## Usage

| Shortcut | Action |
|----------|--------|
| <kbd>Option</kbd> + <kbd>Tab</kbd> | Open switcher, highlight the next window |
| <kbd>Tab</kbd> | Highlight next (while holding Option) |
| <kbd>Shift</kbd> + <kbd>Tab</kbd> | Highlight previous |
| <kbd>Option</kbd> + <kbd>Shift</kbd> + <kbd>Tab</kbd> | Open switcher with the last window selected |
| Click a thumbnail | Switch to that window |
| <kbd>←</kbd> <kbd>→</kbd> | Highlight previous / next |
| Release <kbd>Option</kbd> | Switch to the highlighted window |
| <kbd>Return</kbd> | Confirm |
| <kbd>Escape</kbd> | Cancel, dismiss switcher |

## How It Works

AltTab installs a **CGEvent tap** at the session level to intercept keyboard events globally. A pure two-state machine (idle, active) tracks the Option hold and Tab presses; the tap callback only runs that machine. Tap creation retries with backoff, and a disabled tap is re-enabled. Cmd+Option+Tab and Ctrl+Option+Tab are not intercepted.

When the switcher opens, windows are collected on a background queue by combining `CGWindowListCopyWindowInfo` (windows on the current Space) with `AXUIElement` queries (minimized windows; AX calls have a 0.5 s timeout so a hung app cannot freeze the switcher), then ordered by MRU on the main thread. Titles come from `kAXTitleAttribute`, which needs only Accessibility. MRU order is kept by `NSWorkspace` activation notifications and per-app `AXObserver` callbacks, so intra-app switches (for example Cmd-\`) are tracked.

The switcher is a **non-activating NSPanel** that floats above other windows without taking focus. It first shows cached thumbnails or app icons, then ScreenCaptureKit thumbnails replace them as they are captured in the background (up to four at a time across overlapping opens; superseded captures are cancelled and cannot overwrite newer thumbnails). A session token drops results that arrive after the switcher was reopened, but a switch you already confirmed is never dropped: two quick Option+Tab taps switch twice. Switching uses `AXUIElement` to unminimize and raise the specific window.

## Architecture

Lightweight MVVM with constructor-injected services behind protocols. `AppDelegate` is the composition root; `SwitcherViewModel` owns the switcher state; `SwitcherController` binds the panel, the ViewModel and the hotkeys.

```
AltTab/AltTab/
├── main.swift                     # Entry point (no AppDelegate under XCTest)
├── AppEnvironment.swift           # Test-host detection
├── AccessibilityGate.swift        # Subscribe-first, fire-once Accessibility startup
├── AppDelegate.swift              # Composition root, status item
├── Protocols.swift                # Seams: AccessibilityProviding, WindowEnumerating, ThumbnailCaching,
│                                  #   ThumbnailCapturing, WindowSnapshotting, MRUTracking, WindowTrackingService
├── HotkeyManager.swift            # CGEvent tap glue
├── HotkeyStateMachine.swift       # Pure idle/active hotkey logic
├── SwitcherController.swift       # Hotkey delegate + view <-> ViewModel binding (clicks included)
├── SwitcherViewModel.swift        # Switcher state, session token, off-main window load
├── SwitcherPanel.swift            # NSPanel overlay
├── ThumbnailView.swift            # One window cell
├── WindowModel.swift              # WindowInfo value type
├── AccessibilityService.swift     # AX API wrapper
├── WindowEnumerationService.swift # CGWindowList + AX window listing, MRU ordering
├── MRUTracker.swift               # MRU order
├── WindowTracker.swift            # NSWorkspace + AXObserver feeding the MRU
├── WindowActivator.swift          # Unminimize / activate / raise
├── WindowCapture.swift            # Thumbnail pipeline (evict, cached, re-capture)
├── WindowSnapshotter.swift        # ScreenCaptureKit snapshots + shared capture limiter
├── ThumbnailRepository.swift      # NSCache of thumbnails
├── PermissionManager.swift        # Accessibility prompt + poll (injectable)
├── PreferencesMenu.swift          # Status bar menu
└── SettingsWindow.swift           # Permissions + login item window
```

C4 diagrams (system context, containers, components) are in Structurizr DSL at [`.planning/architecture/workspace.dsl`](.planning/architecture/workspace.dsl); see [`.planning/architecture/README.md`](.planning/architecture/README.md) for the views and how to validate or browse them. Prose: [`.planning/codebase/ARCHITECTURE.md`](.planning/codebase/ARCHITECTURE.md).

## Development

Xcode runs natively on the host; there is no Docker build for a macOS AppKit app.

| Command | Description |
|---------|-------------|
| `make build` | Release build. Fails if the build fails |
| `make build-debug` | Debug build |
| `make run-debug` | Debug build, relaunch, logs to `/tmp/alttab-debug.log` (`make logs` to tail) |
| `make test` | Unit tests. Fails if a test fails |
| `make test-coverage` | Tests with coverage into a result bundle |
| `make coverage-check` | Print app-target line coverage and fail below 60 % (currently 68.32 %) |
| `make lint` | SwiftLint, strict |
| `make analyze` | Xcode static analyzer (Release) |
| `make ci` | Everything CI runs: lint, analyze, test-coverage, coverage-check, build |
| `make reset-perms` | Reset Accessibility and Screen Recording grants for `com.alttab.app` |
| `make help` | List all targets |

`make test` and `make build` used to hide failures; they now exit non-zero when something is wrong. Each xcodebuild run logs to `AltTab/build/xcodebuild-<target>.log`, and the Makefile is serial (`.NOTPARALLEL`), so `make -j4 ci` still runs in order. The app does not start its own UI, event tap or Accessibility prompt when it runs as the test host. `make ci` runs the same steps as GitHub Actions and currently passes.

### Build script

| Command | Description |
|---------|-------------|
| `./build.sh build` | Build only (Release) |
| `./build.sh install` | Build and install to `~/Applications` |
| `./build.sh install --system` | Build and install to `/Applications` (sudo) |
| `./build.sh run` | Build and launch from the build directory |
| `./build.sh clean` | Remove build artifacts |
| `./build.sh uninstall` | Remove from `~/Applications` |
| `./build.sh uninstall --system` | Remove from `/Applications` (sudo) |

## Uninstall

```bash
./build.sh uninstall                # Remove from ~/Applications
sudo ./build.sh uninstall --system  # Remove from /Applications
```

Or manually delete `AltTab.app` and remove from Login Items in System Settings.

## Contributing

1. Fork the repo
2. Create a feature branch (`git checkout -b feature/my-feature`)
3. Make your changes
4. Test: `make test` and `make lint` (or `make ci` for everything CI runs)
5. Commit and push
6. Open a Pull Request

## Credits

The techniques for listing and switching to windows on other Spaces and fullscreen windows (finding
windows via `_AXUIElementCreateWithRemoteToken`, focusing an exact window with
`_SLPSSetFrontProcessWithOptions` plus the make-key-window event records, restoring before focusing, and
verifying the result) follow [alt-tab-macos](https://github.com/lwouis/alt-tab-macos) by Louis Pontoise and
contributors (GPL-3.0). AltTab's code is an independent implementation; credit for the approach goes to
that project. See `docs/adr/0002-public-api-first-for-spaces.md`.

## License

[MIT](LICENSE) — Sergio Farfan (sergio.farfan@gmail.com)
