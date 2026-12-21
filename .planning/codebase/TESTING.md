# Testing

**As-built date:** 2026-12-21 · **Branch:** `evolve` @ `1467df8` (Phase 6) · Inputs: `QA-TRIAGE.md`, core-fix lane report, per-file `grep -c 'func test'`.

## Current State

- **XCTest target `AltTabTests`** (bundle `com.alttab.app.tests`), shared scheme `AltTab`.
- **157 tests, 0 failures**, stable over four consecutive runs (50 at `8a06af0`, 60 at `fa58334`). Every test file is in the target.
- **Coverage:** app-target line coverage **69.25 % (1171/1691 lines)** against a 60 % gate; `make ci` exits 0 (lint 0 violations, analyze, tests, coverage, Release build). It was 41.48 % before Phase 6.
- **Test host:** `AltTab.app` hosts the tests, so `AppDelegate.applicationDidFinishLaunching` runs during `make test`: on an untrusted machine the Accessibility prompt can appear after 1.5 s, on a trusted one a live event tap starts, and `SwitcherPanelTests` may briefly show the panel. Core-fix suggested skipping launch when `XCTestConfigurationFilePath` is set (coverage would drop to about 66 %); not done, the foreman decides.
- **Still without direct tests:** `SettingsWindowController`, `PreferencesMenu`, `PermissionManager`, `AppDelegate` (only incidental coverage), the event tap glue inside `HotkeyManager` (its logic is in the tested `HotkeyStateMachine`).

## Layout

```
AltTab/AltTabTests/
├── SanityTests.swift                                  1
├── Helpers/                                           WindowInfoFactory, Executors (immediate, ManualExecutor)
├── Mocks/                                             MockAccessibilityService (callLog, raise/setMain calls), MockAXObserverRegistrar,
│                                                        MockMRUTracker, MockSwitcherView, MockThumbnailCache, MockThumbnailCapture
│                                                        (deferCompletion + fireCompletion), MockWindowEnumerator, MockWindowSnapshotter,
│                                                        MockWindowTracker
├── Services/
│   ├── HotkeyStateMachineTests.swift                  29  every idle/active transition, CGEvent mapping, endSession
│   ├── AccessibilityServiceTests.swift                4   global AX timeout set and retried until trusted
│   ├── MRUTrackerTests.swift                          7
│   ├── WindowEnumerationServiceTests.swift            10  pure removingWindows / sortedByMRU + host-independent invariants
│   ├── WindowActivatorTests.swift                     6   call order, element identity, title fallback, first-window last resort
│   ├── WindowCaptureTests.swift                       8   cached first then fresh, eviction, minimized skipped, failed capture keeps cache
│   ├── WindowSnapshotterTests.swift                   3   bounded concurrency, duplicate IDs
│   └── ThumbnailRepositoryTests.swift                 5   incl. removeAll(except:)
├── ViewModels/
│   ├── SwitcherViewModelTests.swift                   37  sessions, stale results, off-main load, replay of input while loading
│   └── SwitcherControllerTests.swift                  9   click switches, click ends the hotkey session, no double activation
├── Views/
│   ├── SwitcherPanelTests.swift                       6
│   └── ThumbnailViewTests.swift                       6
└── Integration/
    ├── EnumerationPipelineTests.swift                 3   mock enumerator, deterministic
    ├── WindowTrackingIntegrationTests.swift           7   activation via NSWorkspace notification center, MRU asserted
    └── WindowTrackerLifecycleTests.swift              16  observers removed by token, idempotent start, re-arm after grant, private NotificationCenter
```

Total 157 (sums per file; the core-fix report quotes 31 for the state machine, the grep says 29, the total matches).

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
- `.planning/phases/06-core-switcher-correctness/06-HUMAN-UAT.md`: 12 real-session checks (real click, quick switch, reverse open, Cmd/Ctrl combos untouched, fresh thumbnails, evicted closed window, many windows, hung app, grant after launch, app launched after AltTab, no Screen Recording, test host behaviour). Not run by the lane.

## Next steps

1. Run the two UAT files on a real session.
2. Decide on the test-host guard (skip launch under XCTest).
3. Add provider seams for CGWindowList and `NSRunningApplication` (A4) and a `WindowActivating` protocol (A1).

---

*Testing analysis: 2026-12-21 (as built, `1467df8`)*
