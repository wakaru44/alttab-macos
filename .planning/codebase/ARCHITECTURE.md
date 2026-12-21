# Architecture

**As-built date:** 2026-12-21 · **Branch:** `evolve` · **Source of truth:** `ARCH-REVIEW.md` §2-3, re-checked against `AltTab/AltTab/*.swift`.
**Diagrams:** `.planning/architecture/workspace.dsl` (C1/C2/C3, see `.planning/architecture/README.md`).
**Supersedes:** the 2026-04-06 version, which described the pre-refactor code (`WindowModel` god object, static `WindowActivator`, state in `AppDelegate`).

## Pattern Overview

**Overall:** Menu bar agent app (`LSUIElement`, accessory activation policy) with lightweight MVVM, constructor-injected services behind protocol seams, and one repository (thumbnail cache). `AppDelegate` is the composition root.

**Key characteristics:**
- Global Option+Tab via a session-level CGEvent tap, running on the **main run loop**.
- `SwitcherViewModel` owns switcher state; `SwitcherPanel` is a passive view bound by an `onUpdate` closure set in `AppDelegate`.
- Six protocols in `Protocols.swift` isolate AX, enumeration, MRU, thumbnail capture/cache and tracking. `WindowActivator` is the one concrete dependency of the ViewModel.
- No `UserDefaults`, no user preferences, no network, no third-party dependencies.
- No Swift Concurrency isolation (`@MainActor`); `SWIFT_VERSION = 5.0`.

## Layers

Dependencies point downwards. Names are Swift types in `AltTab/AltTab/`.

| Layer | Types | Depends on |
|-------|-------|------------|
| Composition root | `main.swift`, `AppDelegate` | everything (builds the graph) |
| Input | `HotkeyManager` (+ `HotkeyDelegate`) | CoreGraphics event tap; delegate = `AppDelegate` |
| Views | `SwitcherPanel`, `ThumbnailView`, `PreferencesMenu`, `SettingsWindowController` | AppKit, `WindowInfo`, ServiceManagement |
| ViewModel | `SwitcherViewModel` | `WindowEnumerating`, `ThumbnailCapturing`, `WindowActivator` (concrete), `MRUTracking` |
| Services | `AccessibilityService`, `WindowEnumerationService`, `MRUTracker`, `WindowTracker`, `WindowActivator`, `WindowCapture`, `PermissionManager` | `AccessibilityProviding`, `MRUTracking`, `ThumbnailCaching` |
| Repository | `ThumbnailRepository` (`NSCache<NSNumber, NSImage>`) | none |
| Model | `WindowInfo` (struct) and the `_AXUIElementGetWindow` SPI declaration, both in `WindowModel.swift` | none |

```
main.swift ──► AppDelegate (composition root, HotkeyDelegate, View<->VM binding)
                 ├─ PermissionManager      (AX prompt + 2 s poll → .accessibilityGranted)
                 ├─ PreferencesMenu ─► SettingsWindowController (permissions UI, login item)
                 ├─ HotkeyManager (CGEvent tap, idle/active)  ──delegate──► AppDelegate
                 ├─ SwitcherPanel (NSPanel + ThumbnailView cells)  ◄── onUpdate closure
                 ├─ SwitcherViewModel
                 │     ├─ WindowEnumerating  = WindowEnumerationService ─► AccessibilityProviding, MRUTracking
                 │     ├─ ThumbnailCapturing = WindowCapture ─► ThumbnailCaching = ThumbnailRepository
                 │     ├─ WindowActivator    (CONCRETE) ─► AccessibilityProviding
                 │     └─ MRUTracking        = MRUTracker
                 └─ WindowTracker (NSWorkspace + per-pid AXObserver) ─► AccessibilityProviding, MRUTracking
AccessibilityService ─► AX C API + private SPI _AXUIElementGetWindow
```

## Components

- **`main.swift`**: creates `NSApplication.shared`, assigns `AppDelegate`, runs.
- **`AppDelegate`**: sets the accessory policy, installs the status item, builds all services, starts `WindowTracker`, binds `onUpdate` to `SwitcherPanel.show`/`dismiss`, starts `HotkeyManager` when `AXIsProcessTrusted()` (after a 1.5 s recheck, then `PermissionManager.ensureAccessibility()` and the `.accessibilityGranted` observer). Forwards `HotkeyDelegate` calls to the ViewModel.
- **`HotkeyManager`**: CGEvent tap (`.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`; mask flagsChanged + keyDown). Two states, `idle` and `active`, guarded by a serial queue that is redundant today because every caller is on main. Retries tap creation with backoff and re-enables a disabled tap on a 2 s timer. Option+Tab (the Tab is swallowed) opens; Tab, Shift-Tab, ← and → cycle; Esc cancels; Return or Option release confirms; other keys pass through to the front app.
- **`SwitcherViewModel`**: `windows`, `selectedIndex`, `isActive`; `activate()`, `cycleNext()`, `cyclePrevious()`, `confirm()`, `cancel()`, `selectWindow(at:)` (test-only caller). `activate()` enumerates synchronously, shows, then asks `WindowCapture` for thumbnails; the completion is guarded only by `isActive`.
- **`WindowEnumerationService`**: on-screen CGWindowList entries filtered by layer 0, positive bounds and own PID, plus minimized windows through AX; pruned and sorted through `MRUTracking`, visible before minimized. The self-PID filter and the sort are static pure functions (`removingWindows(ownedBy:from:)`, `sortedByMRU(_:mruOrder:)`) so tests need no WindowServer. Window titles fall back to AX when Screen Recording is absent.
- **`MRUTracker`**: ordered `CGWindowID` list seeded from CGWindowList stacking order; `promoteToFront`, `orderedIDs`, `prune`.
- **`WindowTracker`**: `NSWorkspace` activation, launch and terminate notifications, plus one `AXObserver` per running app for focused-window changes; promotes the focused window in the MRU. Installs observers once at `startTracking()`.
- **`WindowActivator`**: unminimize via AX, `NSRunningApplication.activate()`, raise and set main. Window match order: window ID, then title, then first window.
- **`WindowCapture`**: applies cached thumbnails and fires the completion immediately, then captures cache misses with ScreenCaptureKit on a background queue (serial per window) and fires the completion again. Falls back to app icons on failure.
- **`ThumbnailRepository`**: `NSCache` keyed by window ID, no invalidation.
- **`SwitcherPanel` / `ThumbnailView`**: non-activating floating `NSPanel` with a horizontal strip. `show()` rebuilds every cell on each ViewModel change. Size is capped at 85 % of `NSScreen.main`'s width, single row, scrolls.
- **`PermissionManager`**: prompts for Accessibility and polls `AXIsProcessTrusted()` every 2 s until granted, then posts `.accessibilityGranted`. `hasScreenRecordingPermission` has no caller.
- **`PreferencesMenu` / `SettingsWindowController`**: status bar menu (Settings, Launch at Login, About, Quit) and a settings window with permission status, a **Refresh Status** button (no polling timer) and a login-item checkbox through `SMAppService.mainApp`.

## Data Flow

**Open (Option+Tab).** Tap callback → `HotkeyManager` idle→active → `AppDelegate.hotkeyDidActivate()` → `SwitcherViewModel.activate()` → `enumerateWindows()` (main thread, AX per app) → `onUpdate` → `SwitcherPanel.show()` → `WindowCapture.captureThumbnails` (cached images now, fresh ones later) → `onUpdate` again.

**Cycle.** Tab / Shift-Tab / ← / → → `HotkeyDelegate` → VM `cycleNext`/`cyclePrevious` → `onUpdate` → full `SwitcherPanel.show()` rebuild. `updateSelection(index:)` exists but only the click path reaches it.

**Confirm / cancel.** Return or Option release → VM `confirm()` → `cancel()` (clears state, `onUpdate` dismisses) → `WindowActivator.activate(window:)` → `MRUTracking.promoteToFront`. Esc → `cancel()`.

**Click (broken).** `ThumbnailView.mouseDown` → `SwitcherPanel.handleClick` → highlight + `NotificationCenter` post of `.switcherClickedWindow`. No observer exists, so a click only moves the highlight; the Option release then confirms whatever is highlighted (Q1).

**MRU.** Seeded from the on-screen stacking order; promoted on app activation and AX focused-window change (`WindowTracker`) and on confirm; pruned on each enumeration.

## Threading (actual)

| Work | Thread |
|------|--------|
| Event tap callback and state machine | Main run loop |
| `serialQueue.sync` around the state machine | Main → serial queue, sync (redundant) |
| Window enumeration (CGWindowList + AX for every regular app) | **Main, synchronous**, on the hotkey path |
| Thumbnail cache lookup | Main |
| ScreenCaptureKit capture | Global queue → `Task`, serial per window → `main.async` completion |
| AXObserver and NSWorkspace callbacks | Main run loop |
| Timers (tap re-enable, 2 s forever; AX poll, 2 s until granted) | Main |

## Entry Points

- `main.swift`: process start.
- `AppDelegate.applicationDidFinishLaunching` (`AppDelegate.swift:42`): composition and permission orchestration.
- `HotkeyManager.handleEvent` (`HotkeyManager.swift:161`): every intercepted key event.

## Error Handling

Permissive: AX failures become empty arrays or `nil`; ScreenCaptureKit errors are logged and the cell shows the app icon; the login-item error shows a modal. Gaps: AX set/perform return codes are ignored, nothing tells the user when the event tap gave up or when Secure Event Input blocks it, and capture is attempted on every open without a Screen Recording check.

## Cross-Cutting

- **Logging:** unconditional `NSLog`, including on the hot path; no `os.Logger` categories.
- **Permissions:** Accessibility (required) and Screen Recording (optional, thumbnails). Never requested for Screen Recording at runtime; the Settings status uses a weak CGWindowList probe (Q6).
- **Signing:** ad hoc, automatic style, no `DEVELOPMENT_TEAM`; TCC grants break on rebuild (see `docs/Lessons learnt.md`).
- **Private API:** `_AXUIElementGetWindow` SPI maps AX elements to `CGWindowID`.

## Drift fixed in this revision

The 2026-04-06 text said `WindowModel.swift` held enumeration, MRU and observers; that `AppDelegate` held `currentWindows`/`selectedIndex`/`switcherActive`; that `WindowActivator` was an enum of static functions; that cycling called `SwitcherPanel.updateSelection()`; and that the event tap ran on a background thread. None of these is true on `evolve`. Full table: `ARCH-REVIEW.md` §3.

---

*Architecture analysis: 2026-12-21 (as built, branch `evolve`)*
