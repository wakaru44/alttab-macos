# Technical Concerns & Debt

**Status as of `3b5c55b` (2026-12-21)** · branch `evolve`. Statuses match `ARCH-REVIEW.md` §4-6 (finding IDs Q/P/A, plans R1-R16). Historical QA and fact-check reports are in git at `8a06af0`.

Founder direction: personal app, never distributed. The core is a window switcher with an owned, groomed window model (Phase 7 Window Tree).

Statuses: **Phase 7** · **Descoped (founder)** · **Low priority** · **Open** · **Monitor** (inherent, no action).

## Resolved (one line each, evidence in `ARCH-REVIEW.md`)

- **Original concerns #1, #3, #6, #7, #8, #13:** tests (200, 68.32 % app coverage, gate 60 %), no Settings polling timer, click-to-select, pure `HotkeyStateMachine`, docs (3394e32, 1787b22), thumbnail latency. Done in 1467df8, 6951391, fa58334. Real-session confirmation of #3, #6, #7, #13 is still manual (06-HUMAN-UAT.md, not run).
- **Findings Q1-Q5, Q9, Q10, P1, P3, A2, A3:** Done (1467df8). The 8 Codex review findings (committed-switch queue, cache generations, capture cancellation and `AsyncLimiter(4)`, `AccessibilityGate`, tracker worker, main-hop completions, deinit spy, `.NOTPARALLEL`): Done (6951391). Behaviour change: two quick Option+Tab taps switch twice (A→B→A).
- **Test debt:** the ten `qa_report.md` findings and X1-X4 (tautology, silent guards, host-dependent enumeration tests, wrong notification center, orphan test file): Done (fa58334). Test host no longer runs `AppDelegate` launch code; parallel `make ci` races fixed (6951391).

## Concerns still standing

| # | Concern | Status | Evidence / what is left |
|---|---------|--------|-------------------------|
| 2 | TCC permission hell (ad hoc signing) | **Descoped (founder)** | Personal app; no Developer ID. Workaround stays: `make reset-perms`, README TCC tip. (R5) |
| 4 | Window enumeration filtering (other Space, fullscreen, hidden-app windows dropped) | **Phase 7** | `.optionOnScreenOnly` still at `WindowEnumerationService.swift:31`; the Window Tree replaces it (R8). Self-filter is PID-only and unit-tested. |
| 5 | Private API `_AXUIElementGetWindow` | **Monitor** | Declared in `WindowModel.swift`. Decision: keep. Watch macOS betas. |
| 9 | Hard-coded configuration | **Open** | No `UserDefaults` in `AltTab/AltTab`: hotkey, appearance, exclusions, thumbnail toggle are constants (R11). |
| 10 | No crash reporting | **Low priority** | Local utility; nothing found. |
| 11 | Event tap attack surface | **Monitor** | Inherent to a key-intercepting tap; no network code. |
| 12 | ScreenCaptureKit data exposure | **Monitor** | Thumbnails in memory only (`NSCache`). |
| 14 | macOS version compatibility | **Monitor** | Minimum 14.0, relies on SPI, not exercised on macOS 15/26. |
| 15 | Mixed concurrency models | **Open** | GCD plus `Task`, no `@MainActor`, `SWIFT_VERSION = 5.0` (R15). |

## Findings still standing (from `ARCH-REVIEW.md` §4-6)

| ID | Sev | Finding | Status |
|----|-----|---------|--------|
| Q6 | M | Settings reports Screen Recording "Granted" almost always (`SettingsWindow.swift:211-220`); `PermissionManager.hasScreenRecordingPermission` unused. | **Open** (R6) |
| Q7 | M | Capture is not gated on Screen Recording; fails each open without the grant. | **Open** (R6) |
| Q8 | M | Launch-at-Login menu state can desync from the Settings checkbox. | **Open** |
| P2 | M | Every change rebuilds the whole panel; `updateSelection` unused by the VM. | **Open** (R10) |
| A1 | M | `SwitcherViewModel` depends on the concrete `WindowActivator` (`SwitcherViewModel.swift:16`). | **Open** |
| A4 | M | `MRUTracker.swift:40` and `WindowEnumerationService.swift:30` call CGWindowList directly; host-dependent enumeration invariants until a provider seam exists. | **Phase 7** (`WindowFacts.swift` seam) |
| P4-P6, A5-A8 | L | Icon lookup per access; forever 2 s re-enable timer and overlapping AX-grant retries; unretained `self` in C callbacks; two permission APIs; `AppDelegate` function length; dead `#available(macOS 13)` branches and hard-coded "Version 1.0"; 16 unconditional `NSLog` sites. | **Open** |
| R7 | M | No Secure Event Input detection or visible "tap gave up" state. | **Open** |
| R9 | — | In-switcher Q/W/M/H actions, ↑/↓, swallowing stray keys. | **Low priority** |
| R16 | — | Panel VoiceOver labels and localization. | **Low priority** |

## Manual only

- `03-HUMAN-UAT.md` (3 items) and `06-HUMAN-UAT.md` (12 items) have not been run. Status: **Open**.

## Where the plan is

Phase 6 delivered R1-R4 and the state machine. Phase 7 (Window Tree) is in progress and covers R8 and R12 (window model, all Spaces, activation). Everything else above is Open or Low priority; distribution is descoped.

*Concerns re-checked against code: 2026-12-21 at `3b5c55b`*
