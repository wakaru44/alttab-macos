# Technical Concerns & Debt

**Status date:** 2026-12-21 · **Branch:** `evolve` @ `6951391` (after Phase 6 and its Codex review fixes) · Sources: `FACTCHECK-2026-12-21.md` §3 (status of the original 15), `ARCH-REVIEW.md` §4-5 (new findings), `QA-TRIAGE.md`.
Supersedes the 2026-04-06 list, which predated the Phase 1-3 refactor and still pointed at `WindowModel.swift` as a god object and at "zero tests".

Legend: **FIXED** · **PARTIAL** · **OPEN** · **MONITOR** (inherent, no action) · **IN PROGRESS**.

## Part 1. The original 15 concerns, re-checked

| # | Concern | Status | Evidence / what is left |
|---|---------|--------|-------------------------|
| 1 | Zero test coverage | **FIXED** | Phase 2 created the XCTest target; `fa58334` made it honest and hermetic; Phase 6 and 06-05 brought it to 200 tests, 0 failures and **68.32 %** app line coverage (gate 60 %, `make ci` and `make -j4 ci` green); the test host no longer runs `AppDelegate`. No tests yet for Settings, `PreferencesMenu`, `AppDelegate`. |
| 2 | TCC permission hell (ad hoc signing) | **OPEN** | `CODE_SIGN_STYLE = Automatic`, no team or Developer ID, so grants break on rebuild. Phase 5 plan 05-02 (signing) is blocked on the founder's Apple account. Workaround: `make reset-perms` and the README TCC tip. |
| 3 | Expensive permission polling | **FIXED**, needs UAT 1 | `753e377` removed the Settings timer; **Refresh Status** button instead. Only `SCShareableContent.current` left is in the capture path (`WindowCapture`). `PermissionManager` still polls the cheap `AXIsProcessTrusted()` every 2 s until granted. |
| 4 | Window enumeration filtering (68 % dropped) | **PARTIAL** | Self-filter is PID-only (`removingWindows(ownedBy:from:)`, unit-tested); layer/bounds rejects are logged. `layer == 0`, positive bounds and `.optionOnScreenOnly` are unchanged, so other-Space, fullscreen and hidden-app windows are still dropped (ARCH-REVIEW §5, R8). UAT 3 pending. |
| 5 | Private API dependency (`_AXUIElementGetWindow`) | **OPEN, accepted** | Declared in `WindowModel.swift`, used in `AccessibilityService.swift`. Decision: keep. Watch macOS betas. |
| 6 | Click-to-select | **FIXED**, needs UAT | ARCH-REVIEW Q1 showed the chain was dead (`.switcherClickedWindow` had no observer). Phase 6 (R1): `SwitcherPanel` reports `onSelect(index)`, `SwitcherController` ends the hotkey session and calls `confirmSelection(at:)`. Unit tests `SwitcherControllerTests`, `SwitcherPanelTests`, `ThumbnailViewTests`; a real click is 06-HUMAN-UAT #1. |
| 7 | Fragile hotkey state machine | **FIXED**, needs UAT | The logic is the pure `HotkeyStateMachine` (idle/active, 29 tests covering every transition, tap-disabled and session-ended). `HotkeyManager` keeps the tap glue: backoff retry, 2 s re-enable timer. Not done: Secure Event Input detection and user-visible "tap gave up" state (R7). |
| 8 | No documentation | **FIXED** | Phase 4: README, C4 workspace, refreshed codebase docs (04-01), docstrings and rationale comments (04-02). |
| 9 | Hard-coded configuration | **OPEN** | No `UserDefaults` anywhere: hotkey, appearance, app exclusions, thumbnail toggle are all constants. Settings window only shows permissions and login item. Fix: R11. |
| 10 | No crash reporting | **OPEN** | Nothing found. Low priority for a local utility. |
| 11 | Event tap attack surface | **MONITOR** | A key-intercepting tap is inherent. Mitigated by the Accessibility grant and no network code. |
| 12 | ScreenCaptureKit data exposure | **MONITOR** | Thumbnails live in memory only (`NSCache`), never persisted. |
| 13 | Thumbnail capture latency | **FIXED**, needs UAT | Phase 6 (R3): captures run up to 4 at a time with one `SCShareableContent` fetch per call; every visible window is re-captured on each open and closed windows are evicted. UAT 5-7. |
| 14 | macOS version compatibility | **MONITOR** | Minimum 14.0; relies on SPI; not exercised on macOS 15/26 in CI. |
| 15 | Mixed concurrency models | **OPEN** | GCD plus `Task`, no `@MainActor`, Swift 5 mode. Fix: R15. |

**Totals (15):** FIXED 6 (#1, #3, #6, #7, #8, #13; #3, #6, #7, #13 await UAT) · PARTIAL 1 (#4) · OPEN 5 (#2, #5, #9, #10, #15) · MONITOR 3 (#11, #12, #14).
The old summary said "10 issues" and "Critical 3, Warnings 5, Debt 5" while the body listed 15; those totals were wrong.

## Part 2. Findings added by the architecture review

Full detail with line references: `ARCH-REVIEW.md` §4; resolution recorded in its "Status after Phase 6" section. Severity: H user-visible or freeze risk, M correctness, L hygiene.

| ID | Sev | Finding | Status |
|----|-----|---------|--------|
| Q1 | H | Click-to-switch was dead (same as concern #6). | **Resolved** Phase 6 (R1) |
| Q2 | H | Thumbnails never refreshed; a reused `CGWindowID` could show another window's image. | **Resolved** (R3) |
| Q3 | H | Stale async capture could overwrite a newer switcher session. | **Resolved** (R2, session token) |
| P1 | H | Main-thread AX fan-out on every Option+Tab with no AX timeout. | **Resolved** (R4: 0.5 s global timeout, collection off main) |
| Q4 | M | AX observers installed once at launch; a late Accessibility grant never re-armed `WindowTracker`. | **Resolved** (`accessibilityGranted()`) |
| Q5 | M | `stopTracking()` leaked the block-based workspace observers. | **Resolved** (tokens removed; tests) |
| Q6 | M | Settings reports Screen Recording "Granted" almost always; `PermissionManager.hasScreenRecordingPermission` is dead code. | Open |
| Q7 | M | Capture is not gated on Screen Recording; fails every activation without the grant. | Open |
| Q8 | M | Launch-at-Login menu state can desync from the Settings checkbox. | Open |
| P2 | M | Every change rebuilds the whole panel. | Open (R10) |
| P3 | M | Serial capture and per-open `SCShareableContent` fetch. | **Resolved** (R3) |
| A1 | M | `SwitcherViewModel` depends on the concrete `WindowActivator`. | **Open** |
| A2 | M | View-to-VM binding lived in `AppDelegate`; no panel-to-VM direction. | **Resolved** (`SwitcherController`, `SwitcherViewing`) |
| A3 | M | `HotkeyManager` had no seam and no tests. | **Resolved** (`HotkeyStateMachine`) |
| A4 | M | Services call CGWindowList / `NSRunningApplication` directly (SCK, AX registration now behind seams). | Open (partly) |
| Q9 | L | `Dictionary(uniqueKeysWithValues:)` trap on duplicate window IDs. | **Resolved** |
| Q10 | L | Option+Shift+Tab opened forward; Cmd/Ctrl+Option+Tab also opened. | **Resolved** (reverse open; other modifiers pass through) |
| P4-P6, A5-A8 | L | Icon lookup per access; forever timer and overlapping AX-grant retries; unretained `self` in C callbacks; two permission APIs; `AppDelegate` function length; dead `#available` branches; unconditional `NSLog` on the hot path. | Open |

## Part 2b. Codex review of Phase 6 (06-05), all fixed

Eight confirmed findings, fixed in `6951391` with red or mutation-checked tests: (1) a confirmed quick switch was dropped by the next session, now a committed-switch queue; (2) an older capture could re-insert evicted windows or overwrite newer thumbnails, now cache generations; (3) unbounded capture work, now cancellation and a shared `AsyncLimiter(4)`; (4) an Accessibility grant could land between two checks, now `AccessibilityGate` (subscribe first, fire once); (5) the tracker's AX IPC stalled the main run loop, now a serial worker; (6) capture completions mutated state on the caller's thread, now hopped to main; (7) the deinit test could not see retained tokens, now a spy center; (8) parallel `make ci` races on one log, now `.NOTPARALLEL` and per-target logs. Behaviour change: two quick Option+Tab taps now switch twice (A→B→A).

## Part 3. Documentation and test debt

- **Resolved:** the orphan `WindowEnumerationServiceTests.swift` (deleted in `fa58334`); the ten `qa_report.md` findings; the 60 % coverage gap (now 69.25 %).
- **Open:** host-dependent enumeration invariants until a CGWindowList provider seam exists (A4).
- **Resolved (06-05):** the test host no longer runs `AppDelegate` launch code (`AppEnvironment.isUnitTestHost()`); parallel `make ci` races fixed (`.NOTPARALLEL`, per-target logs).
- **Resolved:** docstrings and rationale comments (Phase 4 plan 04-02, comment-only diff).
- **Manual only:** `03-HUMAN-UAT.md` (3 items) and `06-HUMAN-UAT.md` (12 items) have not been run.

## Where the plan is

Phase 6 (Core Switcher Correctness) delivered Phase A of `ARCH-REVIEW.md` §6: R1-R4, R13, Q4, Q5, Q9, Q10. Next: trust and distribution (R5-R7; signing plan 05-02 is blocked on the founder's Apple account) and switcher parity (R8-R12: all Spaces, in-switcher actions, panel placement and grid, preferences, reliable activation). R14 (docs) is Phase 4.

---

*Concerns re-checked: 2026-12-21 after Phase 6*
