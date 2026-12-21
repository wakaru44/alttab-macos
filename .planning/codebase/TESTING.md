# Testing

**As-built date:** 2026-12-21 · **Branch:** `evolve` @ `fa58334` (test-fix) and `fe78c3a` (CI) · Inputs: `QA-TRIAGE.md`, `FACTCHECK-2026-12-21.md`, test-fix and CI lane reports.

## Current State

- **XCTest target `AltTabTests`** (bundle `com.alttab.app.tests`), shared scheme `AltTab`.
- **60 tests, 0 failures** (was 50 before `fa58334`). All 8 test files are in the target; the orphan root `WindowEnumerationServiceTests.swift` is deleted and its PID test now lives in the Services file.
- **Coverage:** app-target line coverage is **41.48 % (711/1714 lines)**, below the 60 % gate, so `make coverage-check` and therefore `make ci` fail by design. The earlier "60-80 %" claim for Phase 2 was never backed by a number. Closing the gap is Phase 6 success criterion 7.
- **No tests exist for:** `HotkeyManager` (state machine welded to `CGEvent`), `SwitcherPanel`, `ThumbnailView`, `PreferencesMenu`, `SettingsWindowController`, `PermissionManager`, `WindowCapture`, `AppDelegate`.

## Layout

```
AltTab/AltTabTests/
├── SanityTests.swift                                 1
├── Helpers/WindowInfoFactory.swift                   builders for WindowInfo
├── Mocks/                                            MockAccessibilityService (raiseWindowCalls, setMainWindowCalls,
│                                                       ordered callLog), MockThumbnailCapture (deferCompletion + fireCompletion),
│                                                       MockMRUTracker, MockThumbnailCache, MockWindowEnumerator, MockWindowTracker
├── Services/
│   ├── MRUTrackerTests.swift                         7
│   ├── WindowEnumerationServiceTests.swift           10  (pure removingWindows / sortedByMRU tests + host-independent invariants)
│   ├── WindowActivatorTests.swift                    6   (call order, element identity, title fallback, first-window last resort)
│   └── ThumbnailRepositoryTests.swift                4
├── ViewModels/SwitcherViewModelTests.swift           22
└── Integration/
    ├── EnumerationPipelineTests.swift                3   (mock enumerator, deterministic)
    └── WindowTrackingIntegrationTests.swift          7   (activation via NSWorkspace.shared.notificationCenter, MRU asserted)
```

Production seam added by test-fix: `WindowEnumerationService.removingWindows(ownedBy:from:)` and `sortedByMRU(_:mruOrder:)` are static pure functions, so the self-PID filter and "visible before minimized" sort are tested without the real WindowServer.

## Running

All commands run on the host (Xcode is native; this project is exempt from the Docker-first rule, see `CLAUDE.md`).

| Command | Does |
|---------|------|
| `make test` | `xcodebuild test` (Debug, macOS). Fails on a failing test; it no longer swallows errors. |
| `make test-coverage` | Same with `-enableCodeCoverage` and a result bundle (`RESULT_BUNDLE`, default `build/coverage.xcresult`). |
| `make coverage-check` | Prints app-target line coverage from the bundle and fails below `COVERAGE_MIN` (60). `REPORT_ONLY=1` prints without failing. |
| `make ci` | `lint`, `analyze`, `test-coverage`, `coverage-check`, `build`, in CI order. |

## QA triage outcome

`QA-TRIAGE.md` found 10 weak or wrong tests in the old `qa_report.md`; `fa58334` addressed them: tautology and silent-return assertions replaced, the pipeline tests use `MockWindowEnumerator`, the tracking tests post to the right notification center and assert `promoteToFront`, activator tests check order and element identity, the overwrite test asserts the new image, and `SwitcherViewModelTests` covers thumbnail completion and cancel-before-completion. The MRU "non-deterministic" claim was invalid and left as is.

Remaining limits:

- `testEnumerateWindows_excludesSelfPID` and the bounds / no-duplicate-ID tests still call the real CGWindowList. They assert invariants true on any host (an empty list passes), not host content. Hermetic coverage of the filter and sort is in the pure-function tests.
- **Open production bug found while testing (Q5):** `WindowTracker.stopTracking()` calls `removeObserver(self)`, but the three workspace observers are block-based and must be removed by token, so they are never removed; after stop, activation still promotes the MRU and the closures leak. A "no promote after stopTracking" test would fail today, so it was not added. Planned in Phase 6 (criterion 6).

## What can and cannot be tested

| Area | Approach |
|------|----------|
| ViewModel, MRU, repository, activator, enumeration logic | Unit tests with protocol mocks (works today). |
| CGWindowList, `NSRunningApplication`, ScreenCaptureKit calls | No provider protocol yet (ARCH-REVIEW A4): tests either hit the real system or skip those paths. Provider seams are planned (R13). |
| `HotkeyManager` state machine | Needs a pure `HotkeyStateMachine` extraction (A3, R13). |
| AXObserver callbacks | Real callbacks need Accessibility; `handleFocusedWindowChanged` is `fileprivate`. The `didActivateApplication` path is testable through `NSWorkspace.shared.notificationCenter`. |
| UI (panel, settings) | No XCUITest target; verified by hand (see `03-HUMAN-UAT.md`). |
| TCC-dependent behaviour | Not automatable on CI (no UI session, no grants). Manual only. |

## Manual checks still pending

`.planning/phases/03-quality-assurance/03-HUMAN-UAT.md`: no CPU spike with Settings open, **Refresh Status** works, Option+Tab lists the expected windows (minimized included, own window excluded). Status `partial`, three items pending.

## Next steps

1. Raise app-target coverage from 41.48 % to 60 % (largest untested logic: `HotkeyManager`, `WindowCapture`, `PermissionManager`). Phase 6.
2. Extract `HotkeyStateMachine` and test every transition (R13). Phase 6.
3. Fix Q5 (`stopTracking` token removal) and add the "no promote after stop" test. Phase 6.

---

*Testing analysis: 2026-12-21 (as built)*
