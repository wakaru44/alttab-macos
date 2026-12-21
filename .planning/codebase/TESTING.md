# Testing

**As-built date:** 2026-12-21 · **Branch:** `evolve` @ `6951391` (Phase 6 + Codex fixes 06-05) · Inputs: `QA-TRIAGE.md`, core-fix lane report, per-file `grep -c 'func test'`.

## Current State

- **XCTest target `AltTabTests`** (bundle `com.alttab.app.tests`), shared scheme `AltTab`.
- **200 tests, 0 failures**, stable over four consecutive `make test` runs (50 at `8a06af0`, 60 at `fa58334`, 157 at `1467df8`). Every test file is in the target.
- **Coverage:** app-target line coverage **68.32 % (1346/1970 lines)** against a 60 % gate; `make ci` and `make -j4 ci` exit 0 (lint 0 violations, analyze, tests, coverage, Release build). It was 41.48 % before Phase 6 and 69.25 % at `1467df8`; it dipped because `AppDelegate` and the status menu no longer run inside the test host.
- **Test host:** `AltTab.app` still hosts the tests, but `main.swift` installs no `AppDelegate` when `AppEnvironment.isUnitTestHost()` is true (`AppEnvironmentTests`), so `make test` shows no Accessibility prompt and starts no event tap. `SwitcherPanelTests` may still briefly show a panel.
- **Logs and parallelism:** each xcodebuild target writes its own log, `AltTab/build/xcodebuild-<target>.log`; the Makefile is `.NOTPARALLEL`, so `make -j4 ci` still runs in order.
- **Still without direct tests:** `SettingsWindowController`, `PreferencesMenu`, `AppDelegate`, `main.swift`, the event tap glue inside `HotkeyManager` (its logic is in the tested `HotkeyStateMachine`). `PermissionManager` and `AccessibilityGate` now have tests.

## Layout

```
AltTab/AltTabTests/
├── SanityTests.swift                                  1
├── SanityAppEnvironmentTests.swift                    3   `AppEnvironmentTests`: test-host detection
├── Helpers/                                           WindowInfoFactory, Executors (immediate, ManualExecutor with weak self)
├── Mocks/                                             MockAccessibilityService (callLog, raise/setMain calls), MockAXObserverRegistrar,
│                                                        MockMRUTracker, MockSwitcherView, MockThumbnailCache, MockThumbnailCapture
│                                                        (deferCompletion + fireCompletion), MockWindowEnumerator, MockWindowSnapshotter,
│                                                        GatedSnapshotter, MockWindowTracker
├── Services/
│   ├── HotkeyStateMachineTests.swift                  29  every idle/active transition, CGEvent mapping, endSession
│   ├── AccessibilityServiceTests.swift                4   global AX timeout set and retried until trusted
│   ├── AccessibilityGateTests.swift                   7   subscribe-first, fires once, removes token; also `PermissionManagerTests`
│   ├── MRUTrackerTests.swift                          7
│   ├── WindowEnumerationServiceTests.swift            10  pure removingWindows / sortedByMRU + host-independent invariants
│   ├── WindowActivatorTests.swift                     6   call order, element identity, title fallback, first-window last resort
│   ├── WindowCaptureTests.swift                       8   cached first then fresh, eviction, minimized skipped, failed capture keeps cache
│   ├── WindowCaptureOverlapTests.swift                7   stale generation neither stores nor delivers, cancel cancels the task
│   ├── WindowSnapshotterTests.swift                   3   bounded concurrency, duplicate IDs, shared `AsyncLimiter`, cancellation
│   └── ThumbnailRepositoryTests.swift                 8   generations: stale store rejected, eviction
├── ViewModels/
│   ├── SwitcherViewModelTests.swift                   37  sessions, stale results, off-main load, replay of input while loading
│   ├── SwitcherViewModelSerializationTests.swift      10  committed-switch queue: quick switches applied in press order, thumbnail completion hops to main
│   └── SwitcherControllerTests.swift                  9   click switches, click ends the hotkey session, no double activation
├── Views/
│   ├── SwitcherPanelTests.swift                       6
│   └── ThumbnailViewTests.swift                       6
└── Integration/
    ├── EnumerationPipelineTests.swift                 3   mock enumerator, deterministic
    ├── WindowTrackingIntegrationTests.swift           7   activation via NSWorkspace notification center, MRU asserted
    └── WindowTrackerLifecycleTests.swift              29  tokens removed (SpyNotificationCenter), idempotent start, re-arm after grant, AX IPC on the worker, stop/restart discards late results
```

Total 200 (sums per file by `grep -c 'func test'`; the core-fix report quotes 31 for the state machine, the grep says 29).

Production seams the tests use: `WindowEnumerationService.removingWindows(ownedBy:from:)` and `sortedByMRU(_:mruOrder:)` (pure), injected executors in `SwitcherViewModel`, `WindowSnapshotting` behind `WindowCapture`, `AXObserverRegistering`, PID source and `NotificationCenter` in `WindowTracker`, the timeout setter in `AccessibilityService`.

## Running

All commands run on the host (Xcode is native; this project is exempt from the Docker-first rule, see `CLAUDE.md`).

| Command | Does |
|---------|------|
| `make test` | `xcodebuild test` (Debug, macOS). Fails on a failing test; it no longer swallows errors. |
| `make test-coverage` | Same with `-enableCodeCoverage` and a result bundle (`RESULT_BUNDLE`, default `build/coverage.xcresult`). |
| `make coverage-check` | Prints app-target line coverage from the bundle and fails below `COVERAGE_MIN` (60). `REPORT_ONLY=1` prints without failing. |
| `make ci` | `lint`, `analyze`, `test-coverage`, `coverage-check`, `build`, in CI order. |

## QA triage outcome

`QA-TRIAGE.md` found 10 weak or wrong tests in the old `qa_report.md`; `fa58334` addressed them (no tautologies or silent returns, mock enumerator in the pipeline tests, right notification center in the tracking tests, order and element identity in the activator tests). The MRU "non-deterministic" claim was invalid.

Remaining limits:

- `testEnumerateWindows_excludesSelfPID` and the bounds / no-duplicate-ID tests still call the real CGWindowList. They assert invariants true on any host (an empty list passes), not host content. Hermetic coverage of the filter and sort is in the pure-function tests.
- Q5 (`stopTracking` never removed block-based observers) was found by the test-fix lane and **fixed in Phase 6** (`WindowTrackerLifecycleTests.testStopTracking_removesWorkspaceObservers`, `testDeinit_removesObservers`).

## What can and cannot be tested

| Area | Approach |
|------|----------|
| ViewModel, controller, MRU, repository, activator, enumeration, capture, tracker | Unit and integration tests with protocol mocks and injected executors. |
| Hotkey logic | `HotkeyStateMachine` is pure and fully covered; the CGEvent tap itself needs Accessibility and is not unit-tested. |
| CGWindowList, `NSRunningApplication` | No provider protocol yet (A4): tests hit the real system or skip those paths. |
| ScreenCaptureKit | Behind `WindowSnapshotting`; the real implementation is checked only by the UAT items. |
| AX observers | Registration is behind `AXObserverRegistering`; real callbacks need Accessibility. |
| UI (panel, settings) | `SwitcherPanel` and `ThumbnailView` have unit tests; no XCUITest target; Settings is verified by hand. |
| TCC-dependent behaviour | Not automatable on CI (no UI session, no grants). Manual only. |

## Manual checks still pending

- `.planning/phases/03-quality-assurance/03-HUMAN-UAT.md`: no CPU spike with Settings open, **Refresh Status** works, Option+Tab lists the expected windows. Status `partial`, three items pending.
- `.planning/phases/06-core-switcher-correctness/06-HUMAN-UAT.md`: real-session checks (real click, quick switch, reverse open, Cmd/Ctrl combos untouched, fresh thumbnails, evicted closed window, many windows, hung app, grant after launch, app launched after AltTab, no Screen Recording, test host behaviour). Not run by the lane.

## Next steps

1. Run the two UAT files on a real session.
2. Test-host guard: done in 06-05 (`AppEnvironment`).
3. Add provider seams for CGWindowList and `NSRunningApplication` (A4) and a `WindowActivating` protocol (A1).

---

*Testing analysis: 2026-12-21 (as built, `6951391`)*
