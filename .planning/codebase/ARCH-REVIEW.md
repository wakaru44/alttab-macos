# AltTab — Architecture Review (as built)

**Date:** 2026-12-21 · **Branch:** `evolve` @ `abd05f7` · **Scope:** `AltTab/AltTab/*.swift` (18 files, ~2.1k lines incl. tests dir excluded), `AltTab/AltTabTests/**`, project settings.
**Method:** static read via CodeGraph + direct line reads. Nothing was built or run, so every runtime claim below is *derived from code* and marked "(verify at runtime)" where behaviour depends on macOS.
**Purpose:** input for the next GSD milestone (functional evolution after the refactor milestone).

> **Status as of `3b5c55b` (2026-12-21).** Sections 1-3 and 7 are the review as written at `abd05f7`. Every row in §4, §5 and §6 carries a status: Done (commit) · Phase 7 (Window Tree) · Descoped (founder) · Low priority · Open. Founder direction: personal app, never distributed; the core is a window switcher with an owned, groomed window model (Phase 7). Historical QA/fact-check reports are in git at `8a06af0`.

---

## 1. Summary

The Phase 1 refactor landed: composition root in `AppDelegate`, protocol seams for AX / MRU / enumeration / thumbnails, a `SwitcherViewModel`, an `NSCache`-backed `ThumbnailRepository`. The core loop (Option+Tab → MRU list → release to switch) is coherent.

What is not working well:

1. **Mouse click on a thumbnail does nothing.** The click posts a notification no one observes (`SwitcherPanel.swift:160`). README advertises it (`README.md:118`).
2. **Thumbnails are captured once and never refreshed.** A cache hit skips capture forever (`WindowCapture.swift:55`), and `clearAll()` has no production caller.
3. **Everything heavy runs on the main thread, synchronously, on the hotkey path.** `enumerateWindows()` makes AX calls to every regular app (`WindowEnumerationService.swift:33-55`, `:97-100`) with no AX messaging timeout. One hung app freezes the switcher and can get the event tap disabled.
4. **Stale async capture can overwrite a newer switcher session** (`SwitcherViewModel.swift:42-46`): only `isActive` is checked, there is no session token, so a quick cancel and re-open can show and confirm the previous list.
5. **Only the current Space is visible.** `.optionOnScreenOnly` (`WindowEnumerationService.swift:21`) drops windows on other Spaces, fullscreen apps and hidden (Cmd-H) apps. Only minimized windows are added back through AX.
6. **Screen Recording handling is inconsistent.** The Settings check reports "Granted" whenever the window list is non-empty (`SettingsWindow.swift:208-212`), which is almost always. The better probe `PermissionManager.hasScreenRecordingPermission` (`PermissionManager.swift:54`) is dead code, and capture is attempted on every activation regardless.
7. **No user preferences exist.** There is no `UserDefaults` use anywhere, so the hotkey, appearance, app exclusions and the thumbnail toggle the README describes (`README.md:105`) are all missing.
8. **Signing is ad hoc** (no `DEVELOPMENT_TEAM`, no hardened runtime in `project.pbxproj`), so TCC grants break on every rebuild and the app cannot be notarized.
9. **Architecture docs predate the refactor.** `ARCHITECTURE.md` still describes `WindowModel` as a god object and `AppDelegate` as owning switcher state (see §3).

---

## 2. Architecture as built

### 2.1 Components and dependencies

```
main.swift ──► AppDelegate (composition root, HotkeyDelegate, View↔VM binding)
                 ├─ PermissionManager           (AX prompt + 2s poll → .accessibilityGranted)
                 ├─ PreferencesMenu ─► SettingsWindowController (permissions UI, login item)
                 ├─ HotkeyManager  (CGEvent tap, idle/active FSM)  ──delegate──► AppDelegate
                 ├─ SwitcherPanel  (NSPanel, ThumbnailView cells)   ◄── onUpdate closure
                 ├─ SwitcherViewModel
                 │     ├─ WindowEnumerating  = WindowEnumerationService ─► AccessibilityProviding, MRUTracking
                 │     ├─ ThumbnailCapturing = WindowCapture ─► ThumbnailCaching = ThumbnailRepository (NSCache)
                 │     ├─ WindowActivator   (CONCRETE, no protocol) ─► AccessibilityProviding
                 │     └─ MRUTracking       = MRUTracker
                 └─ WindowTracker (NSWorkspace + per-pid AXObserver) ─► AccessibilityProviding, MRUTracking
AccessibilityService ─► AX C API + private SPI _AXUIElementGetWindow (WindowModel.swift:23-27)
```

Wiring: `AppDelegate.swift:50-84`. Protocols: `Protocols.swift:7-51`.

### 2.2 Threading model (actual)

| Work | Thread | Evidence |
|---|---|---|
| Event tap callback + FSM | **Main run loop** (tap source added to `CFRunLoopGetCurrent()` while `start()` runs on main) | `HotkeyManager.swift:120-121`, `AppDelegate.swift:90/98/106` |
| `serialQueue.sync` around FSM | Main → serial queue, sync. Redundant: every caller is already on main | `HotkeyManager.swift:45,147,167,192,221` |
| Delegate callbacks | `DispatchQueue.main.async` from inside the tap callback | `HotkeyManager.swift:202-204, 227-229` … |
| Window enumeration (CGWindowList + AX for every app) | **Main, synchronous** inside `activate()` | `SwitcherViewModel.swift:36`, `WindowEnumerationService.swift:15-71` |
| Thumbnail cache lookup | Main, synchronous | `WindowCapture.swift:18-26` |
| SCK capture | Global queue → unstructured `Task` → **serial** `await` per window → `main.async` completion | `WindowCapture.swift:29-31, 41-84` |
| AXObserver callbacks, NSWorkspace observers | Main run loop / `.main` queue | `WindowTracker.swift:37,60,69,102` |
| Timers: tap re-enable (2 s, forever), AX poll (2 s until granted) | Main | `HotkeyManager.swift:130`, `PermissionManager.swift:40` |

There is no Swift Concurrency isolation (`@MainActor`) anywhere. `SWIFT_VERSION = 5.0` (`project.pbxproj:539`), so there is no strict concurrency checking.

### 2.3 Flows

- **Permission flow.** At launch, `AXIsProcessTrusted()`. If not trusted, wait 1.5 s, recheck, then `ensureAccessibility()` (system prompt + 2 s poll) and start the hotkey on `.accessibilityGranted` (`AppDelegate.swift:89-110`, `PermissionManager.swift:24-47`). `HotkeyManager` also retries tap creation with backoff (`:67-83`) and through the 2 s re-enable timer (`:135-139`). That is three overlapping retry mechanisms. Screen Recording is never requested or gated at runtime: `WindowCapture` calls `SCShareableContent.current` on every activation (`WindowCapture.swift:46`).
- **Hotkey.** `.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`, mask flagsChanged + keyDown (`HotkeyManager.swift:102-113`). Idle + Option + Tab → active (the Tab is swallowed). While active: Tab / Shift-Tab / ← / → cycle, Esc cancels, Return confirms, releasing Option confirms. All other keys pass through to the front app (`:278-279`).
- **MRU.** Seeded from the on-screen stacking order (`MRUTracker.swift:31-45`). Promoted on app activation (`WindowTracker.swift:34-51`), on AX focused-window change (`:90-104, 121-124`) and on confirm (`SwitcherViewModel.swift:69`). Pruned and extended on each enumeration (`MRUTracker.swift:22-27`).
- **Thumbnails.** Cached images are applied synchronously and the completion fires immediately; then cache misses are captured in the background and the completion fires again (`WindowCapture.swift:14-32`). The cache is an `NSCache` keyed by `CGWindowID` with no invalidation (`ThumbnailRepository.swift:5-17`).
- **Activation.** Unminimize via AX, then `NSRunningApplication.activate()`, then AX raise + `kAXMain`. Matching is by window ID, then by title, then the first window (`WindowActivator.swift:12-68`). The SPI `_AXUIElementGetWindow` is used for every AX↔CG ID match.

---

## 3. Drift vs docs

| Doc claim | Reality | Where |
|---|---|---|
| "Window Model … `WindowModel.swift` contains enumeration, MRU, AXObserver management" (ARCHITECTURE.md §Layers) | `WindowModel.swift` holds only the `WindowInfo` struct + SPI decl. Logic split into `WindowEnumerationService`, `MRUTracker`, `WindowTracker`, `AccessibilityService` | `WindowModel.swift:1-27` |
| `AppDelegate.currentWindows / selectedIndex / switcherActive` hold state | State lives in `SwitcherViewModel` (`windows`, `selectedIndex`, `isActive`) | `SwitcherViewModel.swift:14-16` |
| "WindowActivator (Enum) … static functions" | `final class` with injected `AccessibilityProviding` | `WindowActivator.swift:4-10` |
| Cycling: "AppDelegate … calls `SwitcherPanel.updateSelection()`" | Every VM change calls `SwitcherPanel.show()`, which rebuilds all cells. `updateSelection` is only reached from a click | `AppDelegate.swift:74-84`, `SwitcherPanel.swift:101-117, 158` |
| Thread safety: "HotkeyManager event tap (background thread)" | Tap runs on the main run loop | `HotkeyManager.swift:121` |
| Entry point line refs (`lines 33-71`, `158-181`) | `applicationDidFinishLaunching` is 42-111; `handleEvent` is 161-186 | `AppDelegate.swift:42`, `HotkeyManager.swift:161` |
| PROJECT.md "11 Swift source files", "No DI / no protocols", "WindowModel god object" | 18 files, DI + 6 protocols in place | `Protocols.swift`, `AppDelegate.swift:50-71` |
| CONCERNS #6 "Click-to-select: missing `mouseDown`" | `mouseDown` exists; the chain breaks later (notification has no observer) | `ThumbnailView.swift:172-174`, `SwitcherPanel.swift:157-162` |
| CONCERNS #7 "3-state idle→capturing→releasing, no sync" | 2 states (`idle`, `active`), serial queue added | `HotkeyManager.swift:39-45` |
| README "Click thumbnail – Select and switch" | Broken (see Q1) | `README.md:118` |
| README "By default app icons; enable *Capture Window Screenshots* in the menu" | No such menu item. Capture is always attempted | `PreferencesMenu.swift:23-56`, `WindowCapture.swift:29` |
| TESTING.md "Zero test coverage" | 15 test files, ~900 lines; phase 02 claims 60-80 % | `AltTab/AltTabTests/**` |
| SwitcherViewModel header "all protocol-typed" deps | `windowActivator: WindowActivator` is concrete | `SwitcherViewModel.swift:5,9,25` |

**Recommendation:** regenerate `ARCHITECTURE.md`, `STRUCTURE.md`, `TESTING.md` and `CONCERNS.md` in Phase 04 (Documentation), using §2 here as the source.

---

## 4. Quality findings

Severity: **H** user-visible bug or freeze risk · **M** correctness or maintainability · **L** hygiene.

### Correctness

| # | Sev | Finding | Evidence | Status | Status evidence |
|---|---|---|---|---|---|
| Q1 | H | **Click-to-switch is dead.** `ThumbnailView.mouseDown` → `SwitcherPanel.handleClick` → posts `.switcherClickedWindow`. There are no observers in the codebase, and `SwitcherViewModel.selectWindow(at:)` is only called from tests. A click only changes the highlight, then the Option release confirms whatever is highlighted. | `ThumbnailView.swift:172-174`, `SwitcherPanel.swift:157-162`, `SwitcherViewModel.swift:79-83` | Done (1467df8) | `SwitcherPanel.onSelect` -> `SwitcherController.didClick`; `.switcherClickedWindow` has no hits |
| Q2 | H | **Thumbnails never refresh.** When the cache has an entry, the capture is skipped, and `clearAll()` has no production caller. The `NSCache` only evicts under memory pressure, so a window shows its first-ever snapshot indefinitely. A reused `CGWindowID` would show another window's image. | `WindowCapture.swift:53-58`, `ThumbnailRepository.swift:15-17` | Done (1467df8) | generation-tagged `ThumbnailRepository.store(_:generation:)` evicts windows not in the new set |
| Q3 | H | **Stale capture overwrites a new session.** The completion guard is only `self.isActive`. Sequence: open A, Esc, open B quickly, A's background completion lands and sets `windows` to A's list while `selectedIndex` belongs to B, so confirm can activate the wrong window. Needs a session/generation token. | `SwitcherViewModel.swift:42-46`, `WindowCapture.swift:81-83` | Done (1467df8) | `SwitcherViewModel.sessionID` bumped per `activate()` (`SwitcherViewModel.swift:98`) |
| Q4 | M | **AX observers are never installed if Accessibility was not granted at launch.** `installAXObserversForRunningApps()` runs once in `startTracking()`. `AXObserverCreate` fails while untrusted, and the grant path only restarts the hotkey, not the tracker, so intra-app focus MRU stays dead until relaunch. (verify at runtime) | `WindowTracker.swift:21-25, 90-95`, `AppDelegate.swift:63, 102-107` | Done (1467df8) | `WindowTrackingService.accessibilityGranted()` (`WindowTracker.swift:116`), called from `AppDelegate.accessibilityDidBecomeAvailable` |
| Q5 | M | **`stopTracking()` does not remove the workspace observers.** Block-based observers return tokens that are discarded. `removeObserver(self)` does not remove them, and the blocks hold `[weak self]`, so this is a leak rather than a crash. | `WindowTracker.swift:29, 35-44, 58-75` | Done (1467df8) | `workspaceTokens` removed by token (`WindowTracker.swift:105`) |
| Q6 | M | **The Screen Recording status in Settings is wrong.** `CGWindowListCopyWindowInfo` returns entries without permission (only names are stripped), so the check reports "Granted" almost always. The stricter probe in `PermissionManager` is unused. Neither uses `CGPreflightScreenCaptureAccess()`. | `SettingsWindow.swift:204-213`, `PermissionManager.swift:52-67` | Open | `SettingsWindow.swift:211-220` still uses the window-list check; `hasScreenRecordingPermission` still unused (R6) |
| Q7 | M | **The capture is not gated on permission.** Every activation calls `SCShareableContent.current`. Without the grant this fails each time, and it may surface the TCC prompt (macOS 15). The comment at `PermissionManager.swift:50-51` describes a guard that is never wired. (verify at runtime) | `WindowCapture.swift:29-31, 46` | Open | no `CGPreflightScreenCaptureAccess` call anywhere (R6) |
| Q8 | M | **The Launch-at-Login state can desync.** The menu item state is set once at init. Toggling in Settings does not update the menu. | `PreferencesMenu.swift:38`, `SettingsWindow.swift:224-241` | Open | menu state set once at init (`PreferencesMenu.swift:41`) |
| Q9 | L | `Dictionary(uniqueKeysWithValues:)` traps on a duplicate `windowID` from SCK. Use `uniquingKeysWith`. | `WindowCapture.swift:48-50` | Done (1467df8) | `uniquingKeysWith` in `WindowSnapshotter.swift:109`; no `uniqueKeysWithValues` left |
| Q10 | L | Option+Shift+Tab from idle opens going *forward*, and Cmd/Ctrl+Option+Tab also opens (modifiers other than Option are not checked). | `HotkeyManager.swift:225` | Done (1467df8) | `HotkeyStateMachine.swift:105` Shift opens reversed; other modifiers pass through |

### Performance and lifecycle

| # | Sev | Finding | Evidence | Status | Status evidence |
|---|---|---|---|---|---|
| P1 | H | **Main-thread AX fan-out on every Option+Tab.** `enumerateWindows()` calls `axWindows` for every regular app and `isMinimized` for each window. For each CG window without a title it calls `axWindows` again (title fallback). No `AXUIElementSetMessagingTimeout` is set, so one hung app can block for seconds (AX default ≈ 6 s). The tap runs on the same run loop, so a stall gets it disabled (`tapDisabledByTimeout`) and the switcher is cancelled. | `WindowEnumerationService.swift:33-55, 97-100, 109-116`, `HotkeyManager.swift:163-176` | Done (1467df8) | `AXUIElementSetMessagingTimeout` 0.5 s (`AccessibilityService.swift:12`); `collectWindows()` off main (`SwitcherViewModel.swift:107`) |
| P2 | M | **Full UI rebuild on every change.** `onUpdate` → `SwitcherPanel.show()` tears down and re-creates every `ThumbnailView` and re-frames the panel. That happens at least three times per activation (show, synchronous cache completion, background completion) plus once per Tab press. `updateSelection` exists but the VM never uses it. | `AppDelegate.swift:74-84`, `SwitcherPanel.swift:101-133`, `SwitcherViewModel.swift:40,45,52,58` | Open | `updateSelection` exists but the VM still drives full `show()` rebuilds (R10) |
| P3 | M | **SCK capture is serial and fetches shareable content each time.** One `await` per window in a loop, plus `SCShareableContent.current` on every open. Latency grows linearly with the window count. | `WindowCapture.swift:46, 53-75` | Done (1467df8) | `AsyncLimiter(limit: 4)` (`WindowSnapshotter.swift:42`) |
| P4 | L | `WindowInfo.appIcon` does a `NSRunningApplication` lookup on every access, so once per cell per rebuild. | `WindowModel.swift:15-18`, `ThumbnailView.swift:148,152` | Open | `WindowInfo.appIcon` still computed (`WindowModel.swift:30`) |
| P5 | L | A 2 s re-enable timer runs for the whole app lifetime, and three overlapping AX-grant retry paths exist (AppDelegate delay, PermissionManager poll, HotkeyManager backoff + timer). | `HotkeyManager.swift:58-63, 67-83, 129-157`, `AppDelegate.swift:94-109` | Open | 2 s `reEnableTimer` (`HotkeyManager.swift:144`) and `PermissionManager.pollTimer` remain (R6) |
| P6 | L | The unretained `self` passed to the C callbacks is safe only because the owners live as long as the app. There is no teardown contract (`stop()` is never called, `CFMachPortInvalidate` is never called). | `HotkeyManager.swift:85-96, 105`, `WindowTracker.swift:100` | Open | no `stop()` caller or teardown contract added |

### Pattern conformance (MVVM + protocol DI + repository)

| # | Sev | Finding | Evidence | Status | Status evidence |
|---|---|---|---|---|---|
| A1 | M | **The VM → activator seam is concrete.** `SwitcherViewModel` takes `WindowActivator` (a class), so confirm cannot be tested with a mock activator. | `SwitcherViewModel.swift:9,25` | Open | `SwitcherViewModel.swift:16` still takes concrete `WindowActivator`; tests use it with the mock AX |
| A2 | M | **There is no View protocol, and the binding lives in AppDelegate.** View ↔ VM is a closure in the composition root. The panel → VM direction is missing, which is the root cause of Q1. | `AppDelegate.swift:74-84` | Done (1467df8) | `SwitcherController` + `SwitcherViewing` (`SwitcherController.swift:14`) |
| A3 | M | **`HotkeyManager` has no seam.** The FSM is welded to `CGEvent`/tap state (`handleKeyDown` is private, the callback is a fileprivate C function), so the most fragile logic has zero unit tests. Extract a pure `HotkeyStateMachine(event) -> (action, swallow)`. | `HotkeyManager.swift:161-281` | Done (1467df8) | pure `HotkeyStateMachine.swift`, `HotkeyStateMachineTests` |
| A4 | M | **System APIs are called directly in "services".** `WindowEnumerationService` calls `CGWindowListCopyWindowInfo`, `MRUTracker.init` calls it too, and `WindowCapture` calls SCK, with no provider protocol. Tests either hit the real WindowServer or cannot cover these paths. | `WindowEnumerationService.swift:20-23, 33-35`, `MRUTracker.swift:7-9, 32-35`, `WindowCapture.swift:46, 88-99` | Phase 7 | SCK, AX registration, AX timeout are behind seams; `MRUTracker.swift:40` and `WindowEnumerationService.swift:30` still call CGWindowList directly; Phase 7 `WindowFacts.swift` adds the provider seam |
| A5 | L | `PermissionManager` mixes instance and static state, and Settings re-implements its permission checks. There should be one `PermissionsProviding`. | `PermissionManager.swift:19-67`, `SettingsWindow.swift:177-213` | Open | `PermissionManager` static/instance mix and `SettingsWindow` own checks remain (R6) |
| A6 | L | `AppDelegate` size is fine (152 lines). Its `applicationDidFinishLaunching` mixes composition, binding and permission orchestration (`swiftlint:disable function_body_length`). | `AppDelegate.swift:41-111` | Open | `AppDelegate` still carries the function-length disable |
| A7 | L | Dead or legacy code: `#available(macOS 13)` checks under a 14.0 target, `NSApp.activate(ignoringOtherApps:)` (deprecated in 14), a hard-coded "Version 1.0" in About, and an orphaned test file `AltTabTests/WindowEnumerationServiceTests.swift` (not in `project.pbxproj`; the target uses `Services/…`). | `PreferencesMenu.swift:61,68,95,102`, `SettingsWindow.swift:67,225,246`, `project.pbxproj:92,212-216` | Open | `#available(macOS 13)` at `PreferencesMenu.swift:65,72`, `SettingsWindow.swift:70,233`; "Version 1.0" at `PreferencesMenu.swift:106`; orphan test file itself is Done (deleted in fa58334) |
| A8 | L | Logging: unconditional `NSLog` on the hot path (one line per filtered window, several per capture). There is no `os.Logger` category or level control. | `WindowEnumerationService.swift:85,93`, `WindowCapture.swift:15-80` | Open | `NSLog` still used (16 call sites), no `os.Logger` |

### Error handling

The approach is permissive: AX failures become empty arrays or `nil` (`AccessibilityService.swift:8-10,17-19`), SCK errors are logged (`WindowCapture.swift:71-78`), and the login-item error shows a modal (`PreferencesMenu.swift:77-82`). The gaps: AX set and perform return codes are ignored (`AccessibilityService.swift:44-54`), so activation reports nothing when the raise fails, and nothing tells the user when the tap gave up (`HotkeyManager.swift:68-70`) or when Secure Event Input blocks it.

---

## 5. Limitations matrix (vs. user expectations of a macOS alt-tab switcher)

Legend: ✅ works · 🟡 partial · ❌ missing · 💥 broken. "(rt)" = needs runtime confirmation.

| Area | Status | Notes / evidence | Plan status | Plan evidence |
|---|---|---|---|---|
| Option+Tab open, Tab/Shift-Tab cycle, release confirm | ✅ | `HotkeyManager.swift:225-245, 199-205` | Done (baseline) | `HotkeyStateMachine.swift` open/cycle/confirm transitions |
| ← / → cycle | ✅ | `HotkeyManager.swift:247-257` | Done (baseline) | `HotkeyStateMachine.swift` arrow cases |
| ↑ / ↓, Home/End, number keys | ❌ | not handled, passed through to the front app (`:273-279`) | Low priority | R9 |
| Esc cancel / Return confirm | ✅ | `HotkeyManager.swift:259-271` | Done (baseline) | `HotkeyStateMachine.swift` cancel and confirm cases |
| Q quit app / W close window / M minimize / H hide from switcher | ❌ | no actions, and `AccessibilityProviding` has no close/press-button API (`Protocols.swift:7-16`) | Low priority | R9 |
| Stray keys while open | 🟡 | passed through to the focused app while the panel is up (`HotkeyManager.swift:278-279`) | Low priority | R9 (swallow other keys) |
| Mouse hover highlight | 🟡 | cosmetic only, does not move the selection (`ThumbnailView.swift:187-197`) | Open | R10 |
| Mouse click to switch | 💥 | Q1 | Done (1467df8) | Q1 resolved, `SwitcherController.didClick` |
| Configurable hotkey / second hotkey (e.g. per-app Option+`) | ❌ | Option and Tab are hard-coded (`HotkeyManager.swift:190,225`) | Open | R11 |
| Per-window list | ✅ | one cell per CG window | Done (baseline) | one cell per window |
| Per-app grouping mode | ❌ | — | Open | no grouping mode; not on the Phase 7 list |
| MRU ordering (app + intra-app focus) | 🟡 | works when AX was granted before launch, see Q4 (`WindowTracker.swift`) | Phase 7 | per-window recency order (success criterion 4) |
| Minimized windows listed + restored | ✅ | AX path (`WindowEnumerationService.swift:32-55`, `WindowActivator.swift:16-18,29-38`), sorted after visible ones (`:64`) | Done (baseline) | AX minimized path in `WindowEnumerationService.swift` |
| Hidden apps (Cmd-H) windows | ❌ | not on screen and not minimized, so they are dropped (`WindowEnumerationService.swift:21, 39`); activation path would work | Phase 7 | R8, success criterion 3 |
| Windows on other Spaces | ❌ | `.optionOnScreenOnly` (`WindowEnumerationService.swift:21`) | Phase 7 | R8, success criterion 3 |
| Fullscreen apps (own Space) | ❌ | same, unless it is the current Space (rt) | Phase 7 | R8, success criterion 3 |
| Switch across Spaces (jump to window's Space) | ❌ | not reachable, since such windows are not listed | Phase 7 | R8, success criterion 5 |
| Multi-display: windows on all displays listed | ✅ | CGWindowList is global (rt) | Done (baseline) | CGWindowList is global |
| Multi-display: panel on the active/mouse screen | 🟡 | `NSScreen.main` for an accessory, non-key app is usually the menu-bar screen, not the screen in use (`SwitcherPanel.swift:120`) (rt) | Open | R10 |
| Panel visible over fullscreen apps | 🟡 | `.canJoinAllSpaces, .fullScreenAuxiliary` at `.floating` level (`SwitcherPanel.swift:41-44`); may sit under some fullscreen/overlay windows (rt) | Open | R10 (rt) |
| Many windows | 🟡 | single horizontal row clamped to 85 % of the screen width, scroll only (`SwitcherPanel.swift:121-123`) | Open | R10 |
| Thumbnails | 🟡 | first capture only, never refreshed (Q2); serial capture (P3) | Done (1467df8) | Q2 and P3 resolved; every open re-captures, 4 concurrent |
| Works without Screen Recording (icons) | ✅ | icon fallback (`ThumbnailView.swift:150-157`); Settings status is wrong (Q6) | Done (baseline) | icon fallback in `ThumbnailView.swift`; wrong Settings status is Q6, Open |
| Window titles without Screen Recording | ✅ | AX title fallback (`WindowEnumerationService.swift:97-100`) | Done (baseline) | AX title fallback in `WindowEnumerationService.swift` |
| Activation raises the exact window | 🟡 | ID, then title, then first-window fallback. `NSRunningApplication.activate()` from a background accessory is subject to macOS 14 cooperative activation and may not bring the app forward (`WindowActivator.swift:21`) (rt) | Phase 7 | R12 folded into success criterion 5 |
| Responsiveness with a hung app | 💥 (risk) | P1, no AX timeout | Done (1467df8) | P1 resolved, AX timeout 0.5 s and off-main collection |
| Settings persistence (any prefs) | ❌ | no `UserDefaults` in the codebase | Open | R11 (no `UserDefaults` in `AltTab/AltTab`) |
| Appearance options (size, theme, show/hide titles) | ❌ | constants (`SwitcherPanel.swift:22-25`, `WindowCapture.swift:6-7`) | Open | R11 |
| App blacklist / exclude apps | ❌ | — | Open | R11 |
| Launch at login | ✅ | `SMAppService.mainApp` (`PreferencesMenu.swift:67-84`); menu state may desync (Q8) | Done (baseline) | `SMAppService.mainApp`; menu desync is Q8, Open |
| Accessibility onboarding | 🟡 | prompt + poll works; MRU observers are not re-armed after grant (Q4) | Done (1467df8) | Q4 resolved |
| Screen Recording onboarding | 🟡 | manual "open System Settings" only, and the status check is wrong (Q6) | Open | R6 (Q6, Q7) |
| Secure Event Input (password fields, some terminals) | 🟡 | event taps get no keys; the switcher silently does nothing, with no detection or feedback | Open | R7 |
| Signing / TCC stability | 💥 | ad hoc: no `DEVELOPMENT_TEAM` and no `ENABLE_HARDENED_RUNTIME` in `project.pbxproj`; grants lost each rebuild (`docs/Lessons learnt.md`) | Descoped (founder) | personal app, never distributed; `make reset-perms` stays as the dev workflow |
| Distribution (notarized DMG, updates) | ❌ | no hardened runtime, no notarization, no updater | Descoped (founder) | R5; no notarization or updater |
| macOS support | 🟡 | min 14.0 (`project.pbxproj:443`), relies on SPI `_AXUIElementGetWindow` (`WindowModel.swift:23-27`); not exercised on macOS 15/26 in CI | Open | macOS 15/26 unexercised; SPI risk accepted (CONCERNS #5, #14) |
| Localization / VoiceOver on panel | ❌ | hard-coded English strings; cells expose no accessibility labels (`ThumbnailView.swift`) | Low priority | R16 |

---

## 6. Recommendations (candidate GSD phases / plans)

Effort: S ≤ ½ day · M ≈ 1-2 days · L ≈ 3-5 days. Ordered by priority.

### P0: fix what is broken in the core loop (one phase, "Core switcher correctness")

| ID | Plan | Fixes | Effort | Status | Status evidence |
|---|---|---|---|---|---|
| R1 | **Click to switch.** Add a `SwitcherViewing` protocol with `onSelect(index)`. Route panel clicks to `vm.selectWindow` + `vm.confirm()`. Update the HotkeyManager state (force idle) so the Option release does not double-confirm. Remove `.switcherClickedWindow`. Tests on the VM. | Q1, A2 | S-M | Done (1467df8) | Q1/A2 resolved |
| R2 | **Session token for async capture.** The VM increments `sessionID` on each `activate()`, and the completion is dropped unless the id matches. Add a regression test with the mock capture. | Q3 | S | Done (1467df8) | Q3 resolved |
| R3 | **Thumbnail freshness.** Always re-capture visible windows in the background (show cached first, replace when fresh). Evict on window close (`prune` hook) and add a TTL. Make capture concurrent (`TaskGroup`, cap ~4) and cache `SCShareableContent` per session. | Q2, P3, Q9 | M | Done (1467df8) | Q2/P3/Q9 resolved |
| R4 | **Off-main enumeration + AX timeout.** Set `AXUIElementSetMessagingTimeout` (~0.25 s) on app elements. Run the AX enumeration on a background queue, show the CG-only list instantly, then merge the minimized/titled windows. Keep the tap callback free of any work. | P1 | M | Done (1467df8) | P1 resolved |

### P1: permissions, signing, reliability (phase "Trust & distribution"; merges into the pending Phase 05 Build & Assets)

| ID | Plan | Fixes | Effort | Status | Status evidence |
|---|---|---|---|---|---|
| R5 | **Stable signing.** Developer ID team, hardened runtime, notarization in `make release`, and a documented `tccutil` dev workflow. | signing row | S-M (needs Juan's Apple account) | Descoped (founder) | personal app, never distributed |
| R6 | **Single `PermissionsProviding`.** Use `CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`, gate SCK capture on it, live status in Settings, and one AX-grant path that starts both the hotkey and `WindowTracker` (re-arming observers). | Q4, Q6, Q7, A5, P5 | M | Open | Q6, Q7, A5, P5 open; Q4 part Done (1467df8) |
| R7 | **Tap robustness.** Detect Secure Event Input (`IsSecureEventInputEnabled`) and show a menu-bar hint. Show a user-visible state when the tap gives up. Check the other modifiers (Q10). | Q10, Secure Input row | S | Open | no `IsSecureEventInputEnabled`; Q10 part Done (1467df8) |

### P2: functional parity users expect (phase "Switcher parity")

| ID | Plan | Effort | Status | Status evidence |
|---|---|---|---|---|
| R8 | **All Spaces / hidden / fullscreen windows.** Enumerate via AX `kAXWindowsAttribute` per app as the source of truth, joined with CGWindowList (without `.optionOnScreenOnly`) for bounds and layer. Add a Space indicator and activation that switches Space (raise via AX after app activation; evaluate the SkyLight SPI risk explicitly). | L | Phase 7 | Window Tree, success criteria 2-3 |
| R9 | **In-switcher actions.** Q quit, W close (AX close button press), M minimize, H hide; ↑/↓ for the grid; swallow the other keys while the panel is open. Extend `AccessibilityProviding`. | M | Low priority | founder: Q/W/M/H later |
| R10 | **Panel on the active screen + grid layout.** Choose the screen from the mouse location or the focused window's frame. Use a multi-row grid when the windows exceed one row. Do selection-only updates (`updateSelection`) instead of a rebuild. | M (fixes P2) | Open | P2 open; `updateSelection` unused by the VM |
| R11 | **Preferences persistence.** A `SettingsStore` over `UserDefaults`: hotkey (Option or Cmd + Tab / \`), thumbnails on/off (makes the README true), app exclusion list, show minimized/hidden, appearance size. Settings UI tab. | M-L | Open | no `UserDefaults` |
| R12 | **Reliable activation.** Measure `NSRunningApplication.activate()` from an accessory app on 14/15/26. If refused, add the documented fallback (activate with options, or the `_SLPSSetFrontProcessWithOptions` SPI with a feature flag). | M (spike first) | Phase 7 | activation across Spaces, success criterion 5 |

### P3: maintainability (fold into the Phase 04 Documentation plan or a "Seams" quick task)

| ID | Plan | Effort | Status | Status evidence |
|---|---|---|---|---|
| R13 | Extract a pure `HotkeyStateMachine` and unit-test every transition (tap disabled mid-session, Esc, Return, Shift). Protocol for `WindowActivating`. Provider protocols for CGWindowList and SCK. | M (fixes A1, A3, A4) | Open | state machine Done (1467df8, A3); `WindowActivating` protocol Open (A1); CGWindowList provider Phase 7 (A4) |
| R14 | Regenerate the architecture docs from §2–3. Delete the orphaned test file, the dead `#available` branches and `hasScreenRecordingPermission` (or wire it in R6). `os.Logger` with categories, debug-only verbose logs. | S (fixes A7, A8) | Open | docs Done (3394e32, 1787b22); dead `#available`, `os.Logger` Open (A7, A8) |
| R15 | Adopt `@MainActor` on the VM, views and trackers, and move to Swift 5.10/6 language mode with strict concurrency warnings. | M | Open | no `@MainActor`, `SWIFT_VERSION = 5.0` |
| R16 | Panel accessibility (VoiceOver labels on cells) and localizable strings. | S-M | Low priority | no accessibility labels or localization |

**Suggested milestone shape:** Phase A = R1-R4 (P0). Phase B = R5-R7, merged with the pending 05 Build & Assets. Phase C = R8-R12. R13-R16 ride along: R13 with Phase A because it de-risks R1, R14 with the pending 04 Documentation.

---

## 7. Citation spot-check (lane VERIFY)

Re-read after writing; all matched:

1. `SwitcherPanel.swift:160`: `NotificationCenter.default.post(name: .switcherClickedWindow …` ✔ (no observer: grep for `switcherClickedWindow` finds only `SwitcherPanel.swift:160,170`)
2. `WindowCapture.swift:55`: `if thumbnailCache.thumbnail(for: window.windowID) != nil {` ✔
3. `SwitcherViewModel.swift:43`: `guard let self = self, self.isActive else { return }` ✔
4. `WindowEnumerationService.swift:21`: `[.optionOnScreenOnly, .excludeDesktopElements],` ✔
5. `SettingsWindow.swift:212`: `return !(windowList?.isEmpty ?? true)` ✔
6. `SwitcherPanel.swift:120`: `guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }` ✔

