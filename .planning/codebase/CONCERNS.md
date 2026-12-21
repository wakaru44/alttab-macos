# Technical Concerns & Debt

**Status date:** 2026-12-21 · **Branch:** `evolve` · Sources: `FACTCHECK-2026-12-21.md` §3 (status of the original 15), `ARCH-REVIEW.md` §4-5 (new findings), `QA-TRIAGE.md`.
Supersedes the 2026-04-06 list, which predated the Phase 1-3 refactor and still pointed at `WindowModel.swift` as a god object and at "zero tests".

Legend: **FIXED** · **PARTIAL** · **OPEN** · **MONITOR** (inherent, no action) · **IN PROGRESS**.

## Part 1. The original 15 concerns, re-checked

| # | Concern | Status | Evidence / what is left |
|---|---------|--------|-------------------------|
| 1 | Zero test coverage | **FIXED** (coverage short of gate) | Phase 2 created the XCTest target; `fa58334` made it honest and hermetic: 60 tests, 0 failures, orphan test file gone. App-target line coverage is **41.48 %**, below the 60 % gate (see `TESTING.md`); closing it is Phase 6. |
| 2 | TCC permission hell (ad hoc signing) | **OPEN** | `CODE_SIGN_STYLE = Automatic`, no team or Developer ID, so grants break on rebuild. Phase 5 plan 05-02 (signing) is blocked on the founder's Apple account. Workaround: `make reset-perms` and the README TCC tip. |
| 3 | Expensive permission polling | **FIXED**, needs UAT 1 | `753e377` removed the Settings timer; **Refresh Status** button instead. Only `SCShareableContent.current` left is in the capture path (`WindowCapture`). `PermissionManager` still polls the cheap `AXIsProcessTrusted()` every 2 s until granted. |
| 4 | Window enumeration filtering (68 % dropped) | **PARTIAL** | Self-filter is PID-only; layer/bounds rejects are logged. `layer == 0`, positive bounds and `.optionOnScreenOnly` are unchanged, so other-Space, fullscreen and hidden-app windows are still dropped (ARCH-REVIEW §5). UAT 3 pending. |
| 5 | Private API dependency (`_AXUIElementGetWindow`) | **OPEN, accepted** | Declared in `WindowModel.swift`, used in `AccessibilityService.swift`. Decision: keep. Watch macOS betas. |
| 6 | Click-to-select | **OPEN** (re-scoped) | The original cause ("missing `mouseDown`") is stale: `ThumbnailView.mouseDown` exists. The chain breaks later: `SwitcherPanel.handleClick` posts `.switcherClickedWindow` and nothing observes it; `SwitcherViewModel.selectWindow(at:)` has no production caller. FACTCHECK §3 called this FIXED; the ARCH-REVIEW trace (Q1) is the later and deeper reading and wins. Fix: R1. |
| 7 | Fragile hotkey state machine | **PARTIAL** | Now 2 states (`idle`, `active`), a serial queue, tap-disable recovery and a 2 s re-enable timer. Still no tests and no seam (A3); the queue is redundant (all callers on main). Fix: R13. |
| 8 | No documentation | **IN PROGRESS** | Phase 4 plan 04-01: README, C4 workspace, refreshed codebase docs. Docstrings and rationale comments are plan 04-02 (blocked until the code lanes merge). |
| 9 | Hard-coded configuration | **OPEN** | No `UserDefaults` anywhere: hotkey, appearance, app exclusions, thumbnail toggle are all constants. Settings window only shows permissions and login item. Fix: R11. |
| 10 | No crash reporting | **OPEN** | Nothing found. Low priority for a local utility. |
| 11 | Event tap attack surface | **MONITOR** | A key-intercepting tap is inherent. Mitigated by the Accessibility grant and no network code. |
| 12 | ScreenCaptureKit data exposure | **MONITOR** | Thumbnails live in memory only (`NSCache`), never persisted. |
| 13 | Thumbnail capture latency | **OPEN** | Capture is serial per window and `SCShareableContent.current` is fetched on every open (P3); thumbnails are never refreshed (Q2). Fix: R3. |
| 14 | macOS version compatibility | **MONITOR** | Minimum 14.0; relies on SPI; not exercised on macOS 15/26 in CI. |
| 15 | Mixed concurrency models | **OPEN** | GCD plus `Task`, no `@MainActor`, Swift 5 mode. Fix: R15. |

**Totals (15):** FIXED 2 · PARTIAL 2 · IN PROGRESS 1 · OPEN 7 (#2, #5, #6, #9, #10, #13, #15) · MONITOR 3.
The old summary said "10 issues" and "Critical 3, Warnings 5, Debt 5" while the body listed 15; those totals were wrong.

## Part 2. Findings added by the architecture review (all OPEN)

Full detail with line references: `ARCH-REVIEW.md` §4. Severity: H user-visible or freeze risk, M correctness, L hygiene.

| ID | Sev | Finding |
|----|-----|---------|
| Q1 | H | Click-to-switch is dead (same as concern #6). |
| Q2 | H | Thumbnails never refresh; a reused `CGWindowID` could show another window's image. |
| Q3 | H | Stale async capture can overwrite a newer switcher session (no session token). |
| P1 | H | Main-thread AX fan-out on every Option+Tab with no AX messaging timeout; a hung app freezes the switcher and can get the tap disabled. |
| Q4 | M | AX observers are installed once at launch; a late Accessibility grant never re-arms `WindowTracker`. |
| Q5 | M | **Still open, confirmed by the test-fix lane.** `stopTracking()` calls `removeObserver(self)`, which does not remove block-based observers; after stop, activation still promotes the MRU and the closures leak. Fix in Phase 6 (store tokens). |
| Q6 | M | Settings reports Screen Recording "Granted" almost always; the stricter `PermissionManager.hasScreenRecordingPermission` is dead code. |
| Q7 | M | Capture is not gated on Screen Recording; fails every activation without the grant. |
| Q8 | M | Launch-at-Login menu state can desync from the Settings checkbox. |
| P2 | M | Every change rebuilds the whole panel (3+ rebuilds per activation). |
| P3 | M | Serial capture and per-open `SCShareableContent` fetch. |
| A1 | M | `SwitcherViewModel` depends on the concrete `WindowActivator`. |
| A2 | M | View-to-VM binding lives in `AppDelegate`; no panel-to-VM direction. |
| A3 | M | `HotkeyManager` has no seam and no tests. |
| A4 | M | Services call CGWindowList / SCK / `NSWorkspace` directly with no provider protocol. |
| Q9, Q10, P4-P6, A5-A8 | L | `Dictionary(uniqueKeysWithValues:)` trap on duplicate IDs; Option+Shift+Tab opens forward and other modifiers are not checked; icon lookup per access; forever timer and three overlapping AX-grant retries; unretained `self` in C callbacks; two permission APIs; `AppDelegate` function length; dead `#available` branches and an orphaned test file; unconditional `NSLog` on the hot path. |

## Part 3. Documentation and test debt

- **Resolved:** the orphan `AltTabTests/WindowEnumerationServiceTests.swift` was deleted in `fa58334`; the ten `qa_report.md` findings were addressed there.
- **Open:** `TEST-09` was recorded as satisfied without a number; the measured figure is 41.48 % against a 60 % gate (BUILD-07).
- **Open:** the host-dependent enumeration invariants noted in `TESTING.md` (real CGWindowList) until a provider seam exists (A4).
- The README advertised click-to-switch and a "Capture Window Screenshots" toggle; neither works or exists as described. Corrected in Phase 4 (plan 04-01).

## Where the plan is

Recommended sequencing is in `ARCH-REVIEW.md` §6 (R1-R16). **Phase 6, Core Switcher Correctness** (ROADMAP) now carries Phase A: R1-R4, R13, Q4, Q5 and the 60 % coverage gate. Trust and distribution (R5-R7) merges with Phase 5 (signing plan 05-02 is blocked on the founder). Switcher parity (R8-R12) is later. R14 rides with Phase 4.

---

*Concerns re-checked: 2026-12-21*
