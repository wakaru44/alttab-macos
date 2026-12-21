# AltTab — Architecture Review (as built)

**Date:** 2026-12-21 · **Branch:** `evolve` @ `abd05f7` · **Scope:** `AltTab/AltTab/*.swift` (18 files, ~2.1k lines incl. tests dir excluded), `AltTab/AltTabTests/**`, project settings.
**Method:** static read via CodeGraph + direct line reads. Nothing was built or run, so every runtime claim below is *derived from code* and marked "(verify at runtime)" where behaviour depends on macOS.
**Purpose:** input for the next GSD milestone (functional evolution after the refactor milestone).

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

| # | Sev | Finding | Evidence |
|---|---|---|---|
| Q1 | H | **Click-to-switch is dead.** `ThumbnailView.mouseDown` → `SwitcherPanel.handleClick` → posts `.switcherClickedWindow`. There are no observers in the codebase, and `SwitcherViewModel.selectWindow(at:)` is only called from tests. A click only changes the highlight, then the Option release confirms whatever is highlighted. | `ThumbnailView.swift:172-174`, `SwitcherPanel.swift:157-162`, `SwitcherViewModel.swift:79-83` |
| Q2 | H | **Thumbnails never refresh.** When the cache has an entry, the capture is skipped, and `clearAll()` has no production caller. The `NSCache` only evicts under memory pressure, so a window shows its first-ever snapshot indefinitely. A reused `CGWindowID` would show another window's image. | `WindowCapture.swift:53-58`, `ThumbnailRepository.swift:15-17` |
| Q3 | H | **Stale capture overwrites a new session.** The completion guard is only `self.isActive`. Sequence: open A, Esc, open B quickly, A's background completion lands and sets `windows` to A's list while `selectedIndex` belongs to B, so confirm can activate the wrong window. Needs a session/generation token. | `SwitcherViewModel.swift:42-46`, `WindowCapture.swift:81-83` |
| Q4 | M | **AX observers are never installed if Accessibility was not granted at launch.** `installAXObserversForRunningApps()` runs once in `startTracking()`. `AXObserverCreate` fails while untrusted, and the grant path only restarts the hotkey, not the tracker, so intra-app focus MRU stays dead until relaunch. (verify at runtime) | `WindowTracker.swift:21-25, 90-95`, `AppDelegate.swift:63, 102-107` |
| Q5 | M | **`stopTracking()` does not remove the workspace observers.** Block-based observers return tokens that are discarded. `removeObserver(self)` does not remove them, and the blocks hold `[weak self]`, so this is a leak rather than a crash. | `WindowTracker.swift:29, 35-44, 58-75` |
| Q6 | M | **The Screen Recording status in Settings is wrong.** `CGWindowListCopyWindowInfo` returns entries without permission (only names are stripped), so the check reports "Granted" almost always. The stricter probe in `PermissionManager` is unused. Neither uses `CGPreflightScreenCaptureAccess()`. | `SettingsWindow.swift:204-213`, `PermissionManager.swift:52-67` |
| Q7 | M | **The capture is not gated on permission.** Every activation calls `SCShareableContent.current`. Without the grant this fails each time, and it may surface the TCC prompt (macOS 15). The comment at `PermissionManager.swift:50-51` describes a guard that is never wired. (verify at runtime) | `WindowCapture.swift:29-31, 46` |
| Q8 | M | **The Launch-at-Login state can desync.** The menu item state is set once at init. Toggling in Settings does not update the menu. | `PreferencesMenu.swift:38`, `SettingsWindow.swift:224-241` |
| Q9 | L | `Dictionary(uniqueKeysWithValues:)` traps on a duplicate `windowID` from SCK. Use `uniquingKeysWith`. | `WindowCapture.swift:48-50` |
| Q10 | L | Option+Shift+Tab from idle opens going *forward*, and Cmd/Ctrl+Option+Tab also opens (modifiers other than Option are not checked). | `HotkeyManager.swift:225` |

### Performance and lifecycle

| # | Sev | Finding | Evidence |
|---|---|---|---|
| P1 | H | **Main-thread AX fan-out on every Option+Tab.** `enumerateWindows()` calls `axWindows` for every regular app and `isMinimized` for each window. For each CG window without a title it calls `axWindows` again (title fallback). No `AXUIElementSetMessagingTimeout` is set, so one hung app can block for seconds (AX default ≈ 6 s). The tap runs on the same run loop, so a stall gets it disabled (`tapDisabledByTimeout`) and the switcher is cancelled. | `WindowEnumerationService.swift:33-55, 97-100, 109-116`, `HotkeyManager.swift:163-176` |
| P2 | M | **Full UI rebuild on every change.** `onUpdate` → `SwitcherPanel.show()` tears down and re-creates every `ThumbnailView` and re-frames the panel. That happens at least three times per activation (show, synchronous cache completion, background completion) plus once per Tab press. `updateSelection` exists but the VM never uses it. | `AppDelegate.swift:74-84`, `SwitcherPanel.swift:101-133`, `SwitcherViewModel.swift:40,45,52,58` |
| P3 | M | **SCK capture is serial and fetches shareable content each time.** One `await` per window in a loop, plus `SCShareableContent.current` on every open. Latency grows linearly with the window count. | `WindowCapture.swift:46, 53-75` |
| P4 | L | `WindowInfo.appIcon` does a `NSRunningApplication` lookup on every access, so once per cell per rebuild. | `WindowModel.swift:15-18`, `ThumbnailView.swift:148,152` |
| P5 | L | A 2 s re-enable timer runs for the whole app lifetime, and three overlapping AX-grant retry paths exist (AppDelegate delay, PermissionManager poll, HotkeyManager backoff + timer). | `HotkeyManager.swift:58-63, 67-83, 129-157`, `AppDelegate.swift:94-109` |
| P6 | L | The unretained `self` passed to the C callbacks is safe only because the owners live as long as the app. There is no teardown contract (`stop()` is never called, `CFMachPortInvalidate` is never called). | `HotkeyManager.swift:85-96, 105`, `WindowTracker.swift:100` |

### Pattern conformance (MVVM + protocol DI + repository)

| # | Sev | Finding | Evidence |
|---|---|---|---|
| A1 | M | **The VM → activator seam is concrete.** `SwitcherViewModel` takes `WindowActivator` (a class), so confirm cannot be tested with a mock activator. | `SwitcherViewModel.swift:9,25` |
| A2 | M | **There is no View protocol, and the binding lives in AppDelegate.** View ↔ VM is a closure in the composition root. The panel → VM direction is missing, which is the root cause of Q1. | `AppDelegate.swift:74-84` |
| A3 | M | **`HotkeyManager` has no seam.** The FSM is welded to `CGEvent`/tap state (`handleKeyDown` is private, the callback is a fileprivate C function), so the most fragile logic has zero unit tests. Extract a pure `HotkeyStateMachine(event) -> (action, swallow)`. | `HotkeyManager.swift:161-281` |
| A4 | M | **System APIs are called directly in "services".** `WindowEnumerationService` calls `CGWindowListCopyWindowInfo`, `MRUTracker.init` calls it too, and `WindowCapture` calls SCK, with no provider protocol. Tests either hit the real WindowServer or cannot cover these paths. | `WindowEnumerationService.swift:20-23, 33-35`, `MRUTracker.swift:7-9, 32-35`, `WindowCapture.swift:46, 88-99` |
| A5 | L | `PermissionManager` mixes instance and static state, and Settings re-implements its permission checks. There should be one `PermissionsProviding`. | `PermissionManager.swift:19-67`, `SettingsWindow.swift:177-213` |
| A6 | L | `AppDelegate` size is fine (152 lines). Its `applicationDidFinishLaunching` mixes composition, binding and permission orchestration (`swiftlint:disable function_body_length`). | `AppDelegate.swift:41-111` |
| A7 | L | Dead or legacy code: `#available(macOS 13)` checks under a 14.0 target, `NSApp.activate(ignoringOtherApps:)` (deprecated in 14), a hard-coded "Version 1.0" in About, and an orphaned test file `AltTabTests/WindowEnumerationServiceTests.swift` (not in `project.pbxproj`; the target uses `Services/…`). | `PreferencesMenu.swift:61,68,95,102`, `SettingsWindow.swift:67,225,246`, `project.pbxproj:92,212-216` |
| A8 | L | Logging: unconditional `NSLog` on the hot path (one line per filtered window, several per capture). There is no `os.Logger` category or level control. | `WindowEnumerationService.swift:85,93`, `WindowCapture.swift:15-80` |

### Error handling

The approach is permissive: AX failures become empty arrays or `nil` (`AccessibilityService.swift:8-10,17-19`), SCK errors are logged (`WindowCapture.swift:71-78`), and the login-item error shows a modal (`PreferencesMenu.swift:77-82`). The gaps: AX set and perform return codes are ignored (`AccessibilityService.swift:44-54`), so activation reports nothing when the raise fails, and nothing tells the user when the tap gave up (`HotkeyManager.swift:68-70`) or when Secure Event Input blocks it.

---

## 5. Limitations matrix (vs. user expectations of a macOS alt-tab switcher)

Legend: ✅ works · 🟡 partial · ❌ missing · 💥 broken. "(rt)" = needs runtime confirmation.

| Area | Status | Notes / evidence |
|---|---|---|
| Option+Tab open, Tab/Shift-Tab cycle, release confirm | ✅ | `HotkeyManager.swift:225-245, 199-205` |
| ← / → cycle | ✅ | `HotkeyManager.swift:247-257` |
| ↑ / ↓, Home/End, number keys | ❌ | not handled, passed through to the front app (`:273-279`) |
| Esc cancel / Return confirm | ✅ | `HotkeyManager.swift:259-271` |
| Q quit app / W close window / M minimize / H hide from switcher | ❌ | no actions, and `AccessibilityProviding` has no close/press-button API (`Protocols.swift:7-16`) |
| Stray keys while open | 🟡 | passed through to the focused app while the panel is up (`HotkeyManager.swift:278-279`) |
| Mouse hover highlight | 🟡 | cosmetic only, does not move the selection (`ThumbnailView.swift:187-197`) |
| Mouse click to switch | 💥 | Q1 |
| Configurable hotkey / second hotkey (e.g. per-app Option+`) | ❌ | Option and Tab are hard-coded (`HotkeyManager.swift:190,225`) |
| Per-window list | ✅ | one cell per CG window |
| Per-app grouping mode | ❌ | — |
| MRU ordering (app + intra-app focus) | 🟡 | works when AX was granted before launch, see Q4 (`WindowTracker.swift`) |
| Minimized windows listed + restored | ✅ | AX path (`WindowEnumerationService.swift:32-55`, `WindowActivator.swift:16-18,29-38`), sorted after visible ones (`:64`) |
| Hidden apps (Cmd-H) windows | ❌ | not on screen and not minimized, so they are dropped (`WindowEnumerationService.swift:21, 39`); activation path would work |
| Windows on other Spaces | ❌ | `.optionOnScreenOnly` (`WindowEnumerationService.swift:21`) |
| Fullscreen apps (own Space) | ❌ | same, unless it is the current Space (rt) |
| Switch across Spaces (jump to window's Space) | ❌ | not reachable, since such windows are not listed |
| Multi-display: windows on all displays listed | ✅ | CGWindowList is global (rt) |
| Multi-display: panel on the active/mouse screen | 🟡 | `NSScreen.main` for an accessory, non-key app is usually the menu-bar screen, not the screen in use (`SwitcherPanel.swift:120`) (rt) |
| Panel visible over fullscreen apps | 🟡 | `.canJoinAllSpaces, .fullScreenAuxiliary` at `.floating` level (`SwitcherPanel.swift:41-44`); may sit under some fullscreen/overlay windows (rt) |
| Many windows | 🟡 | single horizontal row clamped to 85 % of the screen width, scroll only (`SwitcherPanel.swift:121-123`) |
| Thumbnails | 🟡 | first capture only, never refreshed (Q2); serial capture (P3) |
| Works without Screen Recording (icons) | ✅ | icon fallback (`ThumbnailView.swift:150-157`); Settings status is wrong (Q6) |
| Window titles without Screen Recording | ✅ | AX title fallback (`WindowEnumerationService.swift:97-100`) |
| Activation raises the exact window | 🟡 | ID, then title, then first-window fallback. `NSRunningApplication.activate()` from a background accessory is subject to macOS 14 cooperative activation and may not bring the app forward (`WindowActivator.swift:21`) (rt) |
| Responsiveness with a hung app | 💥 (risk) | P1, no AX timeout |
| Settings persistence (any prefs) | ❌ | no `UserDefaults` in the codebase |
| Appearance options (size, theme, show/hide titles) | ❌ | constants (`SwitcherPanel.swift:22-25`, `WindowCapture.swift:6-7`) |
| App blacklist / exclude apps | ❌ | — |
| Launch at login | ✅ | `SMAppService.mainApp` (`PreferencesMenu.swift:67-84`); menu state may desync (Q8) |
| Accessibility onboarding | 🟡 | prompt + poll works; MRU observers are not re-armed after grant (Q4) |
| Screen Recording onboarding | 🟡 | manual "open System Settings" only, and the status check is wrong (Q6) |
| Secure Event Input (password fields, some terminals) | 🟡 | event taps get no keys; the switcher silently does nothing, with no detection or feedback |
| Signing / TCC stability | 💥 | ad hoc: no `DEVELOPMENT_TEAM` and no `ENABLE_HARDENED_RUNTIME` in `project.pbxproj`; grants lost each rebuild (`docs/Lessons learnt.md`) |
| Distribution (notarized DMG, updates) | ❌ | no hardened runtime, no notarization, no updater |
| macOS support | 🟡 | min 14.0 (`project.pbxproj:443`), relies on SPI `_AXUIElementGetWindow` (`WindowModel.swift:23-27`); not exercised on macOS 15/26 in CI |
| Localization / VoiceOver on panel | ❌ | hard-coded English strings; cells expose no accessibility labels (`ThumbnailView.swift`) |

---

## 6. Recommendations (candidate GSD phases / plans)

Effort: S ≤ ½ day · M ≈ 1-2 days · L ≈ 3-5 days. Ordered by priority.

### P0: fix what is broken in the core loop (one phase, "Core switcher correctness")

| ID | Plan | Fixes | Effort |
|---|---|---|---|
| R1 | **Click to switch.** Add a `SwitcherViewing` protocol with `onSelect(index)`. Route panel clicks to `vm.selectWindow` + `vm.confirm()`. Update the HotkeyManager state (force idle) so the Option release does not double-confirm. Remove `.switcherClickedWindow`. Tests on the VM. | Q1, A2 | S-M |
| R2 | **Session token for async capture.** The VM increments `sessionID` on each `activate()`, and the completion is dropped unless the id matches. Add a regression test with the mock capture. | Q3 | S |
| R3 | **Thumbnail freshness.** Always re-capture visible windows in the background (show cached first, replace when fresh). Evict on window close (`prune` hook) and add a TTL. Make capture concurrent (`TaskGroup`, cap ~4) and cache `SCShareableContent` per session. | Q2, P3, Q9 | M |
| R4 | **Off-main enumeration + AX timeout.** Set `AXUIElementSetMessagingTimeout` (~0.25 s) on app elements. Run the AX enumeration on a background queue, show the CG-only list instantly, then merge the minimized/titled windows. Keep the tap callback free of any work. | P1 | M |

### P1: permissions, signing, reliability (phase "Trust & distribution"; merges into the pending Phase 05 Build & Assets)

| ID | Plan | Fixes | Effort |
|---|---|---|---|
| R5 | **Stable signing.** Developer ID team, hardened runtime, notarization in `make release`, and a documented `tccutil` dev workflow. | signing row | S-M (needs Juan's Apple account) |
| R6 | **Single `PermissionsProviding`.** Use `CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess`, gate SCK capture on it, live status in Settings, and one AX-grant path that starts both the hotkey and `WindowTracker` (re-arming observers). | Q4, Q6, Q7, A5, P5 | M |
| R7 | **Tap robustness.** Detect Secure Event Input (`IsSecureEventInputEnabled`) and show a menu-bar hint. Show a user-visible state when the tap gives up. Check the other modifiers (Q10). | Q10, Secure Input row | S |

### P2: functional parity users expect (phase "Switcher parity")

| ID | Plan | Effort |
|---|---|---|
| R8 | **All Spaces / hidden / fullscreen windows.** Enumerate via AX `kAXWindowsAttribute` per app as the source of truth, joined with CGWindowList (without `.optionOnScreenOnly`) for bounds and layer. Add a Space indicator and activation that switches Space (raise via AX after app activation; evaluate the SkyLight SPI risk explicitly). | L |
| R9 | **In-switcher actions.** Q quit, W close (AX close button press), M minimize, H hide; ↑/↓ for the grid; swallow the other keys while the panel is open. Extend `AccessibilityProviding`. | M |
| R10 | **Panel on the active screen + grid layout.** Choose the screen from the mouse location or the focused window's frame. Use a multi-row grid when the windows exceed one row. Do selection-only updates (`updateSelection`) instead of a rebuild. | M (fixes P2) |
| R11 | **Preferences persistence.** A `SettingsStore` over `UserDefaults`: hotkey (Option or Cmd + Tab / \`), thumbnails on/off (makes the README true), app exclusion list, show minimized/hidden, appearance size. Settings UI tab. | M-L |
| R12 | **Reliable activation.** Measure `NSRunningApplication.activate()` from an accessory app on 14/15/26. If refused, add the documented fallback (activate with options, or the `_SLPSSetFrontProcessWithOptions` SPI with a feature flag). | M (spike first) |

### P3: maintainability (fold into the Phase 04 Documentation plan or a "Seams" quick task)

| ID | Plan | Effort |
|---|---|---|
| R13 | Extract a pure `HotkeyStateMachine` and unit-test every transition (tap disabled mid-session, Esc, Return, Shift). Protocol for `WindowActivating`. Provider protocols for CGWindowList and SCK. | M (fixes A1, A3, A4) |
| R14 | Regenerate the architecture docs from §2–3. Delete the orphaned test file, the dead `#available` branches and `hasScreenRecordingPermission` (or wire it in R6). `os.Logger` with categories, debug-only verbose logs. | S (fixes A7, A8) |
| R15 | Adopt `@MainActor` on the VM, views and trackers, and move to Swift 5.10/6 language mode with strict concurrency warnings. | M |
| R16 | Panel accessibility (VoiceOver labels on cells) and localizable strings. | S-M |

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

---

## 8. Status after Phase 6 (2026-12-21)

Added by the docs lane from the core-fix report; sections 1-7 above are the review as written at `abd05f7` and are not rewritten. Phase 6 landed as `1467df8` (`make ci` green, 157 tests, app line coverage 69.25 %).

| Finding | Status | How |
|---------|--------|-----|
| Q1 click-to-switch | **Resolved** | `SwitcherPanel.onSelect`, `SwitcherController.didClick` ends the hotkey session then `confirmSelection(at:)`; `.switcherClickedWindow` removed (R1) |
| Q2 thumbnails never refresh | **Resolved** | every visible window re-captured per open; closed windows evicted (`removeAll(except:)`) (R3) |
| Q3 stale capture overwrites session | **Resolved** | `sessionID` in `SwitcherViewModel`; late results dropped (R2) |
| Q4 observers not armed after late grant | **Resolved** | `WindowTrackingService.accessibilityGranted()`, called from `AppDelegate.accessibilityDidBecomeAvailable()`; activation also re-arms missing observers |
| Q5 `stopTracking` leaks observers | **Resolved** | workspace tokens stored and removed; `startTracking` idempotent |
| Q9 duplicate-ID trap | **Resolved** | tolerant index in `ScreenCaptureSnapshotter` |
| Q10 modifiers not checked | **Resolved** | Option+Shift+Tab opens reversed; Cmd/Ctrl+Option+Tab pass through |
| P1 main-thread AX fan-out | **Resolved** | global AX timeout 0.5 s (not 0.25 s; retried until trusted); `collectWindows()` off main, `orderedByMRU` on main, keys pressed while loading are replayed |
| P3 serial capture | **Resolved** | up to 4 concurrent captures, one `SCShareableContent` fetch per call |
| A2 binding in `AppDelegate` | **Resolved** | `SwitcherController` + `SwitcherViewing` |
| A3 no hotkey seam | **Resolved** | pure `HotkeyStateMachine`, 29 tests |
| **A1 concrete `WindowActivator`** | **Open** | tests use it with the mock AX, so no seam was added |

Still open from the review: Q6, Q7, Q8, P2, A4 (partly: SCK, AX observer registration and AX timeout are behind seams; CGWindowList and `NSRunningApplication` are not), A5-A8, P4-P6, and everything in §5 marked missing (Spaces, preferences, in-switcher actions). Real-session confirmation is in `.planning/phases/06-core-switcher-correctness/06-HUMAN-UAT.md` (not yet run).
