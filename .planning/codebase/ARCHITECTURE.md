# Architecture

**As-built date:** 2026-12-21 · **Branch:** `evolve` @ `6951391` (Phase 6 and its Codex review fixes, 06-05) · **Sources:** `ARCH-REVIEW.md` §2-3 (as reviewed at `abd05f7`) updated for Phase 6, checked against `AltTab/AltTab/*.swift`.
**Diagrams:** `.planning/architecture/workspace.dsl` (C1/C2/C3, see `.planning/architecture/README.md`).
**History:** the 2026-04-06 version described the pre-refactor code (`WindowModel` god object, static `WindowActivator`, state in `AppDelegate`).

## Pattern Overview

**Overall:** Menu bar agent app (`LSUIElement`, accessory activation policy) with lightweight MVVM, constructor-injected services behind protocol seams and one repository (thumbnail cache). `AppDelegate` is the composition root; `SwitcherController` binds view, ViewModel and hotkeys.

**Key characteristics:**
- Global Option+Tab via a session-level CGEvent tap on the **main run loop**; the tap callback only runs a pure state machine (`HotkeyStateMachine`).
- `SwitcherViewModel` owns switcher state and a **session token**; `SwitcherPanel` is a passive view behind the `SwitcherViewing` protocol.
- Protocol seams in `Protocols.swift`: AX, enumeration, MRU, thumbnail cache, thumbnail capture, window snapshotting, tracking. Also `HotkeyDelegate`, `SwitcherViewing`, `AXObserverRegistering`. `WindowActivator` is the one concrete dependency of the ViewModel (A1, open).
- No `UserDefaults`, no user preferences, no network, no third-party dependencies.
- The app does not start under XCTest: `main.swift` installs `AppDelegate` only when `AppEnvironment.isUnitTestHost()` is false.
- No `@MainActor` isolation; `SWIFT_VERSION = 5.0`. Main-thread rules are by convention and documented on the protocols.

## Layers

| Layer | Types | Depends on |
|-------|-------|------------|
| Composition root | `main.swift`, `AppDelegate`, `AccessibilityGate`, `AppEnvironment` | everything (builds the graph); the gate depends on `AccessibilityRequesting` |
| Input | `HotkeyManager`, `HotkeyStateMachine` (+ `HotkeyDelegate`) | CoreGraphics event tap; delegate = `SwitcherController` |
| Views | `SwitcherPanel` (`SwitcherViewing`), `ThumbnailView`, `PreferencesMenu`, `SettingsWindowController` | AppKit, `WindowInfo`, ServiceManagement |
| ViewModel / controller | `SwitcherViewModel`, `SwitcherController` | `WindowEnumerating`, `ThumbnailCapturing`, `WindowActivator` (concrete), `MRUTracking`, `SwitcherViewing` |
| Services | `AccessibilityService`, `WindowEnumerationService`, `MRUTracker`, `WindowTracker`, `WindowActivator`, `WindowCapture`, `ScreenCaptureSnapshotter` and `AsyncLimiter` (both in `WindowSnapshotter.swift`), `PermissionManager` (`AccessibilityRequesting`) | `AccessibilityProviding`, `MRUTracking`, `ThumbnailCaching`, `WindowSnapshotting`, `AXObserverRegistering` |
| Repository | `ThumbnailRepository` (`NSCache<NSNumber, NSImage>`) | none |
| Model | `WindowInfo` (struct) and the `_AXUIElementGetWindow` SPI declaration, both in `WindowModel.swift` | none |

```
main.swift ──(AppEnvironment.isUnitTestHost? no AppDelegate)──► AppDelegate (composition root)
                 ├─ AccessibilityGate ──► PermissionManager (AccessibilityRequesting: prompt + 2 s poll → .accessibilityGranted)
                 │        └─ onAvailable ─► accessibilityDidBecomeAvailable (hotkey start, tracker re-arm)
                 ├─ PreferencesMenu ─► SettingsWindowController
                 ├─ HotkeyManager (CGEvent tap) ─► HotkeyStateMachine (pure)
                 │        └──delegate──► SwitcherController (HotkeyDelegate)
                 ├─ SwitcherController ◄─onSelect(click)─ SwitcherPanel (SwitcherViewing, NSPanel + ThumbnailView)
                 │        │    └─ endSession() ─► HotkeyManager
                 │        └─► SwitcherViewModel ──onUpdate──► SwitcherController ──show/dismiss──► SwitcherPanel
                 │               ├─ WindowEnumerating  = WindowEnumerationService ─► AccessibilityProviding, MRUTracking
                 │               ├─ ThumbnailCapturing = WindowCapture ─► ThumbnailCaching (ThumbnailRepository, generations),
                 │               │                                         WindowSnapshotting (ScreenCaptureSnapshotter ─► AsyncLimiter ×4)
                 │               ├─ WindowActivator    (CONCRETE) ─► AccessibilityProviding
                 │               └─ MRUTracking        = MRUTracker
                 └─ WindowTracker (NSWorkspace + AXObserverRegistering) ─► AccessibilityProviding, MRUTracking
AccessibilityService ─► AX C API (global messaging timeout 0.5 s) + private SPI _AXUIElementGetWindow
```

## Components

- **`main.swift`**: creates `NSApplication.shared`, assigns `AppDelegate`, runs.
- **`AppEnvironment`**: `isUnitTestHost()` reads the process environment (`XCTestConfigurationFilePath`, `XCTestBundlePath`, `XCTestSessionIdentifier`). `main.swift` uses it so `make test` never starts the status item, the Accessibility prompt, the event tap or AX observers.
- **`AccessibilityGate`**: runs the Accessibility-dependent startup exactly once. It subscribes to `.accessibilityGranted` **before** checking trust (so a grant between two checks cannot be missed), fires at once if trusted, otherwise rechecks after 1.5 s (TCC may still be settling at login) and then asks its `AccessibilityRequesting` to prompt. It removes its observer after firing.
- **`AppDelegate`**: sets the accessory policy, installs the status item, builds all services, the `SwitcherController`, the `HotkeyManager` and the gate, starts `WindowTracker`. When the gate fires, `accessibilityDidBecomeAvailable()` starts the hotkey and calls `windowTracker.accessibilityGranted()` (re-arm AX observers); this also runs, harmlessly, when the app was already trusted.
- **`HotkeyManager`**: owns the CGEvent tap (`.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`; flagsChanged + keyDown). Maps each `CGEvent` to a `HotkeyInput`, runs it through the machine under a serial queue (redundant today, all callers are on main), swallows or passes the event, then dispatches the resulting `HotkeyAction` to its delegate on main. Retries tap creation with backoff and re-enables a disabled tap on a 2 s timer (a disabled tap feeds `.tapDisabled`). `endSession()` resets the machine after a click.
- **`HotkeyStateMachine`**: pure value logic, `idle` and `active`. Option+Tab opens (the Tab is swallowed); Option+Shift+Tab opens with the last window selected; Tab, Shift-Tab, ← and → cycle; Esc cancels; Return or Option release confirms. Cmd/Ctrl+Option+Tab are not intercepted. Other keys pass through.
- **`SwitcherController`**: `HotkeyDelegate`. Sets `viewModel.onUpdate` to render (`show` while active, else `dismiss`) and `view.onSelect` to the click handler. A click while active ends the hotkey session first, then `viewModel.confirmSelection(at:)`, so the later Option release cannot confirm twice.
- **`SwitcherViewModel`**: `windows`, `selectedIndex`, `isActive`, `sessionID`. `activate(reverse:)` starts a new session: windows are collected on a background queue (`collectWindows()`), then ordered by MRU on main (`orderedByMRU`). The result of a superseded, **uncommitted** session is dropped. Keys pressed while loading are recorded and replayed. A session whose Option release already arrived is *committed*: it is queued and switches as soon as its list arrives, in press order, and is never dropped; the next session waits behind it and is ordered by the MRU those switches updated. Thumbnails are requested from `WindowCapture` behind the session token, and capture completions are re-applied on main because delivery may come from any thread. `cancel()` and a new `activate` call `cancelCapture()`. `cycleNext/Previous`, `confirm`, `confirmSelection(at:)`, `cancel`, `selectWindow(at:)`.
- **`WindowEnumerationService`**: `collectWindows()` (safe off main, no MRU access): on-screen CGWindowList entries filtered by layer 0, positive bounds and own PID (`removingWindows(ownedBy:from:)`), plus minimized windows through AX, with AX title fallback. `orderedByMRU(_:)` (main): prunes the MRU and sorts (`sortedByMRU`), visible before minimized.
- **`MRUTracker`**: ordered `CGWindowID` list seeded from CGWindowList stacking order; `promoteToFront`, `orderedIDs`, `prune`. Main-thread state.
- **`WindowTracker`**: `NSWorkspace` activation, launch and terminate observers (removed by token on `stopTracking`/`deinit`) and one AX observer per running regular app except its own process. AX IPC (observer register/unregister, focused-window and window-ID queries, `applyMessagingTimeoutIfNeeded()`) runs on the serial worker queue `com.alttab.window-tracker.ax`; the observer table, run-loop `attach`/`detach` and MRU promotion stay on main behind a tracking-generation check, so a stop or restart discards late worker results. `AXObserverRegistering` is split accordingly (`register`/`unregister` on the worker, `attach`/`detach` on main; `SystemAXObserverRegistrar` in the app). `startTracking()` is idempotent; `accessibilityGranted()` and app activation re-arm failed registrations.
- **`WindowActivator`**: unminimize via AX, `NSRunningApplication.activate()`, raise and set main. Match order: window ID, title, first window.
- **`WindowCapture`**: per open: cancels the previous capture task, begins a cache generation (`beginGeneration(keeping:)` evicts closed windows), delivers cached thumbnails synchronously, then re-captures **every visible window** through `WindowSnapshotting` in a cancellable detached task. A capture that was superseded or cancelled neither stores nor delivers; the fresh set is stored only if its generation is still newest, then delivered (any thread; the ViewModel hops to main). Failed captures keep the cached image; minimized windows are not captured.
- **`ScreenCaptureSnapshotter`** (`WindowSnapshotter.swift`): ScreenCaptureKit implementation of `WindowSnapshotting`: one `SCShareableContent` fetch per call, duplicate window IDs tolerated (Q9). Every capture takes a permit from the shared **`AsyncLimiter`** (actor semaphore, 4 permits, FIFO), so overlapping opens together never exceed 4 ScreenCaptureKit screenshots; a cancelled call stops scheduling.
- **`ThumbnailRepository`**: `NSCache` keyed by window ID plus a key set (NSCache cannot enumerate). One lock makes eviction, the generation counter and writes atomic: `beginGeneration(keeping:)` evicts and invalidates earlier generations, `store(_:generation:)` rejects stale writers.
- **`SwitcherPanel` / `ThumbnailView`**: non-activating floating `NSPanel`; `onSelect(index)` reports clicks. `show()` still rebuilds every cell on each update (P2). Width capped at 85 % of `NSScreen.main`; single row, scrolls.
- **`AccessibilityService`**: AX C API wrapper. Sets a global AX messaging timeout of **0.5 s**; AX answers `kAXErrorAPIDisabled` while the app is untrusted, so the call is retried until it succeeds once.
- **`PermissionManager`** (`AccessibilityRequesting`): `ensureAccessibility()` posts `.accessibilityGranted` at once if already trusted; otherwise prompts and polls (one timer only) every 2 s until granted. Trust check, prompt, center and interval are injectable. `hasScreenRecordingPermission` has no caller.
- **`PreferencesMenu` / `SettingsWindowController`**: status bar menu (Settings, Launch at Login, About, Quit); settings window with permission status, **Refresh Status** (no polling timer) and a login-item checkbox through `SMAppService.mainApp`.

## Data Flow

**Open (Option+Tab).** Tap callback → `HotkeyManager` → `HotkeyStateMachine` idle→active → `SwitcherController.hotkeyDidActivate()` → `SwitcherViewModel.activate()`: new session, `collectWindows()` on a background queue, then on main `orderedByMRU` → `onUpdate` → `SwitcherPanel.show()` → `WindowCapture.captureThumbnails` (cached images now, fresh ones when ScreenCaptureKit returns) → `onUpdate` again, both guarded by the session token.

**Cycle.** Tab / Shift-Tab / ← / → → machine → controller → VM `cycleNext`/`cyclePrevious` → `onUpdate` → `SwitcherPanel.show()` (full rebuild, P2).

**Confirm / cancel.** Return or Option release → VM `confirm()` → state cleared, `onUpdate` dismisses → `WindowActivator.activate(window:)` → `MRUTracking.promoteToFront`. Esc → `cancel()`.

**Click.** `ThumbnailView.mouseDown` → `SwitcherPanel` `onSelect(index)` → `SwitcherController.didClick` → `endHotkeySession()` (machine back to idle) → `viewModel.confirmSelection(at:)` (activate that window). The Option release afterwards is ignored by the idle machine. Ignored when the switcher is not active.

**Permission.** `AccessibilityGate.start()` subscribes, then checks trust. Trusted at launch, granted in the 1.5 s window, or granted later via `.accessibilityGranted` → `accessibilityDidBecomeAvailable()` → `hotkeyManager.start()` and `windowTracker.accessibilityGranted()`, once.

**MRU.** Seeded from the on-screen stacking order; promoted on app activation and AX focused-window change (`WindowTracker`) and on confirm; pruned on each ordering.

## Threading

| Work | Thread |
|------|--------|
| Event tap callback and state machine | Main run loop (state machine only; no AX, no enumeration) |
| `serialQueue.sync` around the machine | Main → serial queue, sync (redundant) |
| `collectWindows()` (CGWindowList + AX for every regular app) | **Background queue** (`.userInteractive`), AX calls bounded by the 0.5 s timeout |
| `orderedByMRU`, MRU, view updates, cache lookups | Main |
| ScreenCaptureKit capture | Detached, cancellable task; shared limiter allows 4 captures at once. Completions may arrive on **any** thread; the ViewModel hops to main |
| Tracker AX IPC (observer registration, focused-window and window-ID queries) | Serial worker queue `com.alttab.window-tracker.ax`; results applied on main |
| AXObserver callbacks (run-loop sources attached on main), NSWorkspace callbacks | Main run loop; the window-ID lookup is handed to the worker |
| Timers (tap re-enable, 2 s forever; AX poll, 2 s until granted) | Main |

## Entry Points

- `main.swift`: process start; no `AppDelegate` under XCTest.
- `AppDelegate.applicationDidFinishLaunching`: composition and permission orchestration.
- `HotkeyManager` event tap callback: every intercepted key event.

## Error Handling

Permissive: AX failures become empty arrays or `nil`; a failed or late capture leaves the cached thumbnail or the app icon; the login-item error shows a modal. Gaps: AX set/perform return codes are ignored, nothing tells the user when the event tap gave up or when Secure Event Input blocks it, and capture is attempted on every open without a Screen Recording check (Q7).

## Cross-Cutting

- **Logging:** unconditional `NSLog`, including on the hot path; no `os.Logger` categories (A8).
- **Permissions:** Accessibility (required) and Screen Recording (optional). Screen Recording is never requested at runtime; the Settings status uses a weak CGWindowList probe (Q6).
- **Signing:** ad hoc, automatic style, no `DEVELOPMENT_TEAM`; TCC grants break on rebuild (`docs/Lessons learnt.md`).
- **Private API:** `_AXUIElementGetWindow` SPI maps AX elements to `CGWindowID`.
- **Testing seams:** executors (`background`, `main`) are injected into `SwitcherViewModel` and `WindowTracker` (`worker`, `main`, the `WorkExecutor` typealias); `WindowCapture` takes a snapshotter and a deliver closure; `WindowTracker` also takes a registrar, a PID source and a `NotificationCenter`; `AccessibilityService` takes the timeout setter; `AccessibilityGate` and `PermissionManager` take trust, prompt, scheduler and center.

## Known open architecture gaps

A1 concrete `WindowActivator` seam; A4 CGWindowList and `NSRunningApplication` called directly; A5 two permission paths; P2 full panel rebuild; single Space only (R8); no preferences (R11). Details in `ARCH-REVIEW.md` ("Status after Phase 6") and `CONCERNS.md`.

---

*Architecture analysis: 2026-12-21 (as built, branch `evolve` @ `6951391`)*
