# Changelog

All notable changes to AltTab will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

The fork's rework (phases 1-8): a window store, switching across Spaces and fullscreen, and a record-and-replay test harness.

### Added

- Window store: apps with their windows and one global window recency order, changed only through events and a pure reducer. Windows on other Spaces, fullscreen, minimized and hidden-app windows are listed. A window is removed only on evidence (app terminated, window destroyed, ID gone from the window server)
- Switching to windows on other Spaces and fullscreen windows (private SkyLight and remote-token AX APIs, resolved at runtime), with restore-first for minimized windows and verification that the window really came to the front
- Grid switcher panel with click-to-switch
- Debug builds: event log, auto-saved switch traces on failures, store dump and a build label with the git hash (`~/Library/Logs/AltTab/`, owner-only)
- Record-and-replay harness: recorded macOS traces become replay fixtures (titles hashed), plus live canaries of the macOS behaviour AltTab relies on (`make canary`)
- Local self-signed signing identity so permission grants survive rebuilds (`docs/dev-signing.md`)
- Architecture decision records (`docs/adr/`), glossary (`CONTEXT.md`) and C4 model

### Changed

- Swift 6 language mode for the app target
- Hotkey handling is a pure state machine; switch sessions are serialized and a committed switch is never dropped
- CI: lint and fixture scrub on Linux, unit tests and coverage gate (75%) on macOS 26, secret scan

### Fixed

- Windows on other Spaces missing from the list, and windows trimmed because they were not visible
- Switching to fullscreen windows, cross-Space switches that needed a second press, and windows on another Space that were focused but never raised
- Accessibility notifications from child elements (for example a browser's web area) replacing a window's element
- Older scans undoing newer evidence (re-adding a closed window, moving a window back to the Space just left)
- The app no longer fails to load if macOS removes the private window-ID function

**Earlier unreleased changes, before the rework:**

### Changed

- **BREAKING**: Minimum macOS version raised to 14.0+ (Sonoma) from 13.0
- Migrated window thumbnail capture from deprecated `CGWindowListCreateImage` to modern `ScreenCaptureKit` (`SCScreenshotManager`)
- Window screenshots now work reliably on macOS 15 (Sequoia) and all future macOS versions
- Added proper error logging via `os.log` for capture diagnostics
- Individual window capture failures no longer prevent other windows from being captured (graceful per-window fallback)

### Removed

- All legacy `CGWindowListCreateImage` capture code

## [1.1.0] - 2026-03-23

### Fixed

- Event tap failing silently after restart — added retry with exponential backoff so the hotkey recovers when the Accessibility subsystem isn't ready at login time
- Spurious Accessibility permission prompt on reboot — delays the check by 1.5s to let the TCC daemon initialize before prompting

### Changed

- Window titles now read via AXUIElement (Accessibility API) instead of CGWindowList (Screen Recording API), providing meaningful labels for all apps (VS Code project names, Teams chat titles, browser page titles, etc.) without requiring Screen Recording permission
- Removed ScreenCaptureKit dependency for thumbnail capture — avoids the repeated "Screen & System Audio Recording" prompt on macOS 15 (Sequoia); app icons are shown instead
- Screen Recording permission is no longer required or prompted
- Re-enable polling now also recovers from event taps that were never created (not just disabled)

## [1.0.0] - 2026-03-17

### Added

- Option-Tab global hotkey with 3-state machine (idle/active/idle)
- Window enumeration via CGWindowList + AXUIElement for minimized windows
- MRU ordering with per-app AXObserver intra-app focus tracking
- ScreenCaptureKit thumbnail capture (macOS 14+) with CGWindowList fallback (macOS 13)
- Non-activating NSPanel overlay with NSVisualEffectView backdrop
- AXUIElement window activation with unminimize support
- Accessibility permission check with polling until granted
- Screen Recording permission detection with graceful degradation to app icons
- Menu bar status item (no Dock icon)
- Launch at Login via SMAppService (macOS 13+)
- Build/install script with `--system` flag for /Applications
- Shift-Tab, Arrow keys, Escape, Enter, and mouse click navigation

[1.1.0]: https://github.com/sergio-farfan/alttab-macos/releases/tag/v1.1.0
[1.0.0]: https://github.com/sergio-farfan/alttab-macos/releases/tag/v1.0.0
