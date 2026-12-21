<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS_14%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/swift-5.9%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9+">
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
- **Shift-Tab** and the **←** / **→** arrow keys move the highlight backward / forward
- **Return** confirms, **Escape** cancels without switching
- Window titles through the Accessibility API, so they work without Screen Recording
- Window thumbnails through ScreenCaptureKit when Screen Recording is granted; app icons otherwise
- Includes minimized windows (listed after visible ones, restored on switch)
- MRU (most recently used) ordering, including switches between windows of the same app
- Menu bar utility, no Dock icon
- Launch at Login (`SMAppService`)
- Zero dependencies: pure Swift + AppKit, about 2,100 lines in 18 files

## Limitations

AltTab is a work in progress. What does not work today, so you are not surprised:

- **Clicking a thumbnail does not switch.** It only moves the highlight; the switch happens when you release Option. (Tracked as Q1 in `.planning/codebase/ARCH-REVIEW.md`.)
- **Only windows on the current Space are listed.** Windows on other Spaces, in other fullscreen apps, and in hidden (Cmd-H) apps do not appear.
- **Thumbnails are captured once per window** and not refreshed afterwards.
- **No preferences.** The hotkey (Option-Tab), appearance and app exclusions are fixed. There is no setting to turn thumbnails on or off: capture is attempted on every open and falls back to icons when Screen Recording is missing.
- **Hover does not select**, and there are no in-switcher actions (quit, close, minimize, hide).
- The switcher uses `NSScreen.main`, which with multiple displays is usually the menu-bar screen rather than the one you are working on (not yet verified at runtime), and it shows a single scrolling row.
- **Ad hoc signing.** Every rebuild looks like a new app to macOS, so permission grants can stop working (see [Permissions](#permissions)).

The full list with code references is in `.planning/codebase/ARCH-REVIEW.md` and `.planning/codebase/CONCERNS.md`.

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
| <kbd>←</kbd> <kbd>→</kbd> | Highlight previous / next |
| Release <kbd>Option</kbd> | Switch to the highlighted window |
| <kbd>Return</kbd> | Confirm |
| <kbd>Escape</kbd> | Cancel, dismiss switcher |

## How It Works

AltTab installs a **CGEvent tap** at the session level to intercept keyboard events globally. A two-state machine (idle, active) tracks the Option hold and Tab presses; tap creation retries with backoff, and a disabled tap is re-enabled. The tap runs on the main run loop.

When the switcher opens, window enumeration combines `CGWindowListCopyWindowInfo` (windows on the current Space) with `AXUIElement` queries (minimized windows). Titles come from `kAXTitleAttribute`, which needs only Accessibility. MRU order is kept by `NSWorkspace` activation notifications and per-app `AXObserver` callbacks, so intra-app switches (for example Cmd-\`) are tracked.

The switcher is a **non-activating NSPanel** that floats above other windows without taking focus. It first shows app icons, then ScreenCaptureKit thumbnails replace them as they are captured in the background. Switching uses `AXUIElement` to unminimize and raise the specific window.

## Architecture

Lightweight MVVM with constructor-injected services behind protocols. `AppDelegate` is the composition root; `SwitcherViewModel` owns the switcher state; `SwitcherPanel` is bound to it by a closure.

```
AltTab/AltTab/
├── main.swift                     # Entry point
├── AppDelegate.swift              # Composition root, hotkey delegate, VM <-> view binding
├── Protocols.swift                # Seams: AccessibilityProviding, WindowEnumerating, ThumbnailCaching,
│                                  #   ThumbnailCapturing, MRUTracking, WindowTrackingService
├── HotkeyManager.swift            # CGEvent tap + idle/active state machine
├── SwitcherViewModel.swift        # Switcher state: windows, selection, activate/cycle/confirm/cancel
├── SwitcherPanel.swift            # NSPanel overlay
├── ThumbnailView.swift            # One window cell
├── WindowModel.swift              # WindowInfo value type
├── AccessibilityService.swift     # AX API wrapper
├── WindowEnumerationService.swift # CGWindowList + AX window listing
├── MRUTracker.swift               # MRU order
├── WindowTracker.swift            # NSWorkspace + AXObserver feeding the MRU
├── WindowActivator.swift          # Unminimize / activate / raise
├── WindowCapture.swift            # ScreenCaptureKit thumbnails
├── ThumbnailRepository.swift      # NSCache of thumbnails
├── PermissionManager.swift        # Accessibility prompt + poll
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
| `make coverage-check` | Print app-target line coverage and fail below 60 %. Currently **fails: 41.48 %** |
| `make lint` | SwiftLint, strict |
| `make analyze` | Xcode static analyzer (Release) |
| `make ci` | Everything CI runs: lint, analyze, test-coverage, coverage-check, build |
| `make reset-perms` | Reset Accessibility and Screen Recording grants for `com.alttab.app` |
| `make help` | List all targets |

`make test` and `make build` used to hide failures; they now exit non-zero when something is wrong. `make ci` therefore fails today on the coverage gate until more tests land.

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

## License

[MIT](LICENSE) — Sergio Farfan (sergio.farfan@gmail.com)
