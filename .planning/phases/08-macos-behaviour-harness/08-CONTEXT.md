# Phase 8: macOS Behaviour Harness (design context)

Status: design for steering (2026-12-27). Lane harness-design, read-only on code. Baseline: 326 `func test` in
`AltTabTests`, coverage 77.6 %, CI = lint, analyze, test-coverage, Release build (`.github/workflows/ci.yml`).

## 0. Why

Every Phase 7 bug was a wrong belief about macOS, found by the founder, diagnosed from free-text logs, then fixed
with a hand-written test double that encodes our *new* belief (07-05 stale on-screen bit during a Space change,
07-08 fullscreen re-creates the window ID 8421→8518, 07-09 false success and Steam/CEF with no AX windows, 07-11
cross-Space round 2 never lands 0/12, 07-12 stale negative evidence, placement on two displays, covered window
reported as switched). Nothing records what macOS *actually answered*, so a double can drift from reality and a
macOS update is invisible until UAT. Phase 8 closes that loop: **record the seams, replay them through real code,
check the beliefs live.**

## 1. Seams (what exists today)

| Seam | Production | Test double today | Calls that matter |
|---|---|---|---|
| `WindowFactsProviding` (WindowFacts.swift:121) | `SystemWindowFacts` | inline fakes, `TreeFacts` | runningApps, app(pid:), cgSample, liveWindowIDs, spaceSnapshot, axWindows, fact(for:), focusedWindow, discoverWindows |
| `WindowControlling` (WindowSwitchTypes.swift:125) | `SystemWindowControl` (+ `SkyLightWindowFocus`, `SpacesProbe`) | `RecordingWindowControl` (scripted) | 17 calls incl. frontProcess, makeKey (raw codes), raise, observe, inputContext, restoreFront |
| `AXObserverRegistering` (AppObservers.swift:34) | `SystemAXObserverRegistrar` | `MockAXObserverRegistrar` | register/attach/detach/unregister + the AX notification callback |
| NSWorkspace / app `NotificationCenter` | injected into `WindowTracker` | test centers | activate, launch, terminate, hide, unhide, activeSpaceDidChange, wake, screen parameters |
| Store | `WindowStore.send(WindowEvent)` (ADR 0001) | real | every event = the reducer's input; the tree = its output |
| Diagnostics | `DebugEventLog` (/tmp/alttab-events.log, free text), `WindowDiagnostics` (/tmp/alttab-store.json), switch `Trace` strings | `WindowDiagnosticsTests` | human-readable only, not replayable |

Gaps for replay: (a) `AXUIElement` is opaque, not serialisable; (b) wall-clock time and real queues
(`WindowSwitcher.Timing`: 100 ms samples, 300 ms early round, 1.5 s deadline; 1 s settle rescan); (c)
`EvidenceClock` is a global static; (d) no store snapshot to start a replay from.

## 2. Trace capture

**Format.** JSONL, one object per line, `"v": 1` schema version on every line, gzip on save. Line kinds:
- `header`: schema v, git SHA + dirty, build config, macOS version + build, hardware, displays (frames, scale,
  menu bar), TCC (AX, Screen Recording), each SPI `dlsym` result, Spaces layout at start.
- `checkpoint`: the whole `WindowTree` (needs `Codable` on tree types, elements as tokens) + `EvidenceClock`
  value + SwitchRequests state. Written every 10 s into the ring, so any saved window starts at a checkpoint.
- `call`: `{seq, t_ns (mach continuous), stamp, seam, fn, args, result, err, dur_us, thread}`. One per seam call,
  both directions. `err` is the raw `AXError` / `CGError` / `OSStatus` integer, never a mapped Bool.
- `notif`: workspace/AX notifications `{kind, pid, element?}`, arrival time, thread. `mark`: founder note or trigger.
- `event`: each `WindowEvent` sent to the store + a store digest after it (ids, recency, placements).
- `switch`: request (window id, pid, cached placement, generation), each round step, `SwitchReport` outcome.

**What is recorded per seam** (inputs and outputs, timestamped):
- CG: every row of `cgSample` (id, pid, layer, bounds, onScreen, alpha, title→redacted) + raw id set + stamp;
  `liveWindowIDs` result or failure.
- AX: per call the element token, attribute, result, `AXError`; `axWindows` nil vs [] kept distinct (hung app
  ≠ no windows); `discoverWindows` budget used and element-id range tried.
- Spaces/display: `SpaceSnapshot` (visible per display, membership), `SpacesProbe.displays()`, active Space.
- SPI: `frontProcess` FocusAttempt + raw code, `makeKey` raw codes, `restoreFront` CGError, symbol missing.
- Switch: every `observe` sample (frontPID, focused/main id, onScreen, covered), `inputContext` fields
  (idle seconds, mouse, per-display Spaces) as structured fields, not a string.

**Element identity.** An identity table (`CFEqual`/`CFHash`) writes tokens like `"e17"`; replay maps each to a
distinct fake element (as `TreeFacts.element`). Kept: same / different / same element under a new ID (N1).

**How it is wired.** Decorators, no seam changes: `TracingWindowFacts(wrapping:)`, `TracingWindowControl`,
`TracingObserverRegistrar`, plus a tap in `WindowTracker`'s notification handlers and in `WindowStore.send`.
`AppDelegate` wraps the system adapters in `#if DEBUG`; Release compiles none of it (as `WindowDiagnostics`).
Appends go to one serial queue, never the hotkey path; budget < 50 µs per call (signpost, §5).

**Privacy (traces may be committed).** Redaction happens at record time, before the ring:
- Window titles: `{"len": 23, "h": "t:9f2c"}`, HMAC with a per-trace salt that is *not* stored: equality within a
  trace survives, cross-trace linking does not. Empty stays empty (= no Screen Recording; `namesAvailable`).
- App names → bundle ID, kept (Steam/CEF, Chrome, Code behave differently). No bundle ID: `"unbundled:<hash>"`.
- Kept: PIDs, window/Space IDs, bounds, layers, alpha, error codes, mouse location, display frames (no content).
- Never recorded: thumbnails, pixels, AX values other than title/minimized/role/subrole, file paths.
- `make fixture` re-checks (a schema-driven scrub: any string field not on the allow list fails the import).

**When it runs.** Debug builds only, always on, in memory: ring of the last 180 s or 50 000 lines, whichever is
smaller. Saved to `~/Library/Logs/AltTab/traces/<iso>-<reason>.jsonl.gz` (not /tmp, survives reboot) when:
1. the founder picks menu-bar **Save trace…** (or a hotkey) and types one line of what went wrong (`mark`);
2. automatically, on suspicious outcomes: `appOnly`, `unverified`, a removal by absence, a candidate admitted
   then dropped within 5 s, a switch re-pressed for the same window, SPI symbol missing. Rate-limited (1/min).
`/tmp/alttab-events.log` stays as the human view, but is *generated from* the trace lines (one source of truth).

## 3. Replay

**Fixture** = a folder in `AltTab/AltTabTests/Fixtures/<slug>/`:
- `trace.jsonl` (redacted, trimmed to start at a checkpoint), `expect.json`, `README.md` (what the founder
  saw, macOS build, provenance `recorded` | `reconstructed`, fixing plan).
- `expect.json` states **outcomes, not call sequences**: e.g. `{"switch": {"window": 6476, "outcome":
  "switched"}, "store": {"contains": [6476, 1459], "never_removed": [8421], "placement": {"6476":
  "elsewhere"}}, "recency_head": 6476}`. Expectations are what *should* happen; a bug fixture is red on the code
  that had the bug (the 07-12 N1 practice, made mandatory).

**Replay adapters** (test target, implement the same seams):
- `ReplayWindowFacts`, `ReplayWindowControl`, `ReplayObserverRegistrar`, `ReplayNotifications`. Each serves
  the recorded answer for the matching call.
- Matching: by `(seam, fn, args)` with the latest recorded answer whose `t_ns` ≤ virtual now. Calls the trace
  never saw are a **divergence**, reported with the call and the nearest recorded calls; the test fails unless
  `expect.json` allows a fallback (`"unrecorded": "nil"`). Strict sequence matching is rejected: any legitimate
  refactor (one extra AX read) would break every fixture.
- Writes (`raise`, `frontProcess`, `unminimize`, `restoreFront`) are recorded as *calls made by our code*; the
  replay answers them from the trace and additionally exposes the list, so a test can assert "no write after
  supersede" without a hand double.
- Notifications and store-driving inputs are injected at their recorded virtual times.

**Prerequisite: time and threads.** Real store/tracker/switcher code must run deterministically:
- a `Clock`/`Scheduler` seam (`now()`, `after(_:_:)`, `queue`) injected into `WindowSwitcher`, `WindowTracker`
  (settle rescan), `SwitchRequests`, liveness; production = `DispatchQueue` + `ContinuousClock`; replay = a
  virtual clock that advances to the next recorded timestamp and drains a single serial executor;
- `EvidenceClock` becomes an injected counter (default global) so replay stamps match recorded order.
This is the riskiest code change of the phase (touches every timing path) and goes first (08-01).

**Behavioural tests.** One Swift Testing suite, parameterised over the fixture folders
(`@Test(arguments: Fixture.all)`): build the real `WindowStore` + `WindowTracker` + `WindowSwitcher` +
`SwitcherViewModel` against the replay adapters, play, assert `expect.json`. XCTest stays for the rest (both
run under `xcodebuild test`; Xcode 16+). A fixture that diverges or fails prints the fixture README line, the
macOS build it was recorded on, and the first divergent call.

**Founder bug report → fixture (one command).**
1. Founder: menu **Save trace…**, one line of text. Nothing else.
2. Agent: `make fixture TRACE=~/Library/Logs/AltTab/traces/<file> NAME=<slug>` runs
   `scripts/fixture.py` (uv venv, host per CLAUDE.md): validates schema v, re-scrubs, trims to the last
   checkpoint before the first `mark`/auto-trigger minus 30 s, writes the folder with an `expect.json` stub
   that is filled from the founder's sentence (the agent edits it, the founder never does).
3. Agent runs the suite: the new fixture must be red on HEAD. Then fix; then green. A fix without a red fixture
   is not done (definition of done for every Phase 8+ bug plan).
4. Old free-text logs: `scripts/fixture.py --from-event-log` lifts the structured parts of 07-08..07-12 switch
   lines (ids, placement, SPI codes, rounds, outcome) into `reconstructed` fixtures. They are weaker (no AX
   answers) and say so.

## 4. Canary suite (live, opt-in)

**Where.** A separate test bundle `AltTabCanaries`, own scheme, `make canary`. Never in CI and never in
`make test` (CI runners have no TCC grant and one Space). Host app = the founder's signed Debug AltTab, because TCC
grants follow the code signature; canaries that need AX skip with "AX not trusted for <path>" rather than fail.
Fixtures the canaries need are their own windows (the test host opens NSWindows) so no user app is touched.
Cross-Space canaries move their own window with SPI (test-only; symbol to verify in 08-04) and need the
founder to have ≥ 2 Spaces; two-display canaries skip with a reason when one display is attached.

**Assumptions under test** (ID → where we depend on it):

| ID | Assumption | Depends |
|---|---|---|
| A1 | AX `kAXWindows` lists only current-Space windows (own window moved to Space 2 disappears from AX, stays in CG) | ADR 0003, reconcile |
| A2 | `CGWindowListCopyWindowInfo(.optionAll)` lists windows on all Spaces, minimized, hidden apps | ADR 0002 liveness |
| A3 | A destroyed window's ID leaves CG within N ms; IDs are not reused within a session | evidence-only removal |
| A4 | Fullscreen re-creates the window under a new CGWindowID; the AX element stays equal | 07-08, N1 rekey |
| A5 | `_AXUIElementCreateWithRemoteToken` token layout (pid, 0, 0x636f636f, element id) finds an other-Space window | 07-07 discovery |
| A6 | `_SLPSSetFrontProcessWithOptions`, `SLPSPostEventRecordTo`, `SLSSpaceSetFrontPSN` resolve and return 0 for an own window | 07-08/10/11 |
| A7 | `CGSCopyManagedDisplaySpaces` / `CGSCopySpacesForWindows` / `CGSCopyWindowsWithOptionsAndTags` shapes parse | SpaceSnapshot |
| A8 | Notification order on a Space change: `activeSpaceDidChange` arrives before AX answers for the new Space; CG on-screen bit may lag (measure lag) | 07-05 settle rescan |
| A9 | Without Screen Recording `kCGWindowName` is empty for other apps' windows | `namesAvailable` |
| A10 | `AXUIElementCopyAttributeValue` on a stopped app times out at the set messaging timeout, not forever | 06-05 F5 |
| A11 | Make-key record buffer (0x100, length 0xF8 at 0x04) is accepted (key window changes) | 07-10 |
| A12 | `kAXMinimized=false` restores and the window keeps its ID (or report new ID) | 07-09 restore |

**Expectations are versioned.** `AltTabCanaries/expectations/macos-14.json`, `macos-15.json`, `macos-26.json`:
per assumption the expected value and measured tolerances (e.g. A8 lag p95). Runner picks the file for the
running major; an unknown major runs the newest file and the header says "first run on macOS N: confirm and
copy". Each run writes a canary trace (same schema) to `~/Library/Logs/AltTab/canary/` so a change is
recorded, not just asserted.

**Failure message contract.** `MACOS CHANGED A4 (fullscreen re-creates window id): expected new id on macOS
15.x, observed same id 8421 on macOS 26.2 (25C56). Depends: ADR 0002 update, WindowTree rekey (07-12 N1).
Trace: ~/Library/Logs/AltTab/canary/<file>.` A canary that cannot set up (no 2nd Space) is `skipped` with the
setup it needs, never green.

**Cadence.** `make canary` after each macOS update and before closing a phase that touched a seam (§7: other
switchers learn this from issue reports, the "mystery" to avoid).

## 5. Strict native standards

Current: Swift 5 language mode, warnings as errors (Swift + C), hardened runtime, deployment 14.0, SwiftLint,
static analyzer in CI, 60 % coverage gate.

| Standard | Benefit here | Cost | Verdict |
|---|---|---|---|
| Swift 6 language mode + complete strict concurrency | The Phase 7 Codex blockers were ordering/races across tracker worker, liveness queue, switch queue, main. The compiler would flag cross-queue `AXUIElement`/tree sharing | Medium–high: AX/CG types are non-Sendable C types; needs `@unchecked Sendable` wrappers with a written reason, `@preconcurrency import ApplicationServices` | **Do**, staged: complete checking as warnings in Swift 5 mode first (08-05), then flip |
| `@MainActor` on UI + store reads; workers as explicit isolated types | Makes "never block main" a compile rule (hotkey tap) | Low after the above | **Do** with Swift 6 |
| Thread Sanitizer test run | Finds the races replay cannot (replay is single-executor) | Slow (~5–10×), some false positives in AppKit | **Do**: `make test-tsan`, run in CI as a separate job (no TCC needed) |
| Address + Undefined Behavior Sanitizers | `unsafeBitCast` of `dlsym` pointers, raw event-record buffers (WindowFocusEvent), CF bridging | Cheap | **Do**: `make test-asan` in CI |
| Main Thread Checker, warnings as errors | Already on | none | keep |
| XCUITest for the panel | Real panel, keyboard, fake data (the presentation lane's `SwitcherScreenshotTests` is the seed) | XCUITest needs AX for the runner + launches the app; flaky with global hotkeys | **Partial**: keep the in-process panel tests (deterministic); one XCUITest smoke (launch with `-fakeData`, open, Tab, Esc) locally only |
| Accessibility audit (`XCUIApplication.performAccessibilityAudit`, macOS 14+) | VoiceOver labels for cells; cheap once XCUITest exists | Low | **Do** in the same smoke |
| `os.Logger` categories (tracker, store, switch, spi, canary) + `os_signpost` intervals | Instruments shows switch rounds and scan cost; replaces string logs for humans; privacy markers (`.private`) native | Low | **Do**; trace recorder stays the machine record |
| Hang/crash diagnostics: MetricKit (`MXHangDiagnostic`, `MXCrashDiagnostic`) | Real hangs on the hotkey path are the worst failure | MetricKit needs days of use; personal app | **Do** (subscribe, write payloads next to traces) |
| Hang watchdog in Debug (main run loop stall > 250 ms → auto-save trace) | Catches AX-on-main regressions with the trace attached | Low | **Do** |
| Mutation testing (muter) | We already do manual mutation checks per fix | Tooling fragile on Xcode betas | **Skip**; keep the manual "put the bug back" step in plan acceptance |
| Snapshot-image tests of the panel | Pixel diffs | Brittle across macOS | **Skip** (layout assertions exist) |
| Notarization, App Sandbox | Distribution hardening | Incompatible with AX/SPI use; no distribution | **Skip** (product decision) |
| Coverage gate raise 60 → 75 % | Current 77.6 % | none | **Do** (ratchet, never lower) |

## 6. Plans (riskiest first)

**08-01 Deterministic replay spike (riskiest).** Clock/Scheduler seam, injected `EvidenceClock`, `Codable`
tree checkpoint, trace schema v1 (Swift types + JSON Schema file), replay adapters, Swift Testing fixture
suite. One `reconstructed` fixture: 07-05 Space change (stale on-screen bit) runs through real tracker + store.
*Accept:* fixture green on HEAD and red with the 07-05 rule put back; 326+ existing tests unchanged and green;
same fixture passes 100/100 runs (no flake); no production behaviour change (timings identical, asserted by
existing switch tests).

**08-02 Recorder.** Tracing decorators for the three seams + notifications + store + switch; element identity
table; redaction; ring buffer; checkpoint every 10 s; Save trace… menu + hotkey + auto-triggers; event log
generated from trace. *Accept:* Debug session trace round-trips (record → replay) with zero divergences for a
scripted 2-minute session on the founder's machine; Release binary contains no tracer symbols (`nm` check in
`make ci`); redaction test: a trace from windows with known titles contains none of them; recorder p95 < 50 µs
per call (signpost).

**08-03 Fixture pipeline + Phase 7 corpus.** `make fixture`, `scripts/fixture.py` (uv), scrub, trim,
`--from-event-log`. Fixtures for every Phase 7 founder failure: Space transition (07-05), fullscreen ID
re-creation 8421→8518 (07-08), false success after SPI (07-09), Steam/CEF AX-less minimized (07-09 H27), cross-
Space 6476/1459 on two displays round 2 (07-11/12 case 1), placement with stale CG bit (07-12 #3), covered after
re-raise (07-12 #7), superseded write (07-12 #4), stale negative evidence (07-12 #1). *Accept:* each red on the
commit before its fix (checked by `git worktree` replay) and green on HEAD; README per fixture; CI runs them.

**08-04 Canary suite.** `AltTabCanaries` bundle, A1–A12, expectation files for the running macOS (26) and 15
if the founder has a 15 machine, failure-message contract, canary traces. *Accept:* `make canary` on the founder's
machine: every canary passes or skips with a named setup; deliberately wrong expectation produces the
contract message; not referenced by `ci.yml`.

**08-05 Concurrency hardening.** Complete strict concurrency checking (warnings), annotate isolation, Sendable
wrappers with reasons, then Swift 6 mode; TSan + ASan/UBSan jobs. *Accept:* Swift 6 mode builds with 0 warnings;
TSan run of the full suite clean (or each suppression documented); CI has both sanitizer jobs.
*Steered (founder answer 9): `make sanitize` local only, no CI jobs.* **Known issue (2026-12-27):** on macOS
26.7.3 with Xcode 26.2 both sanitizer runtimes fail on an empty C program (TSan segfaults in its startup, ASan/UBSan
hangs), so no sanitizer has run on AltTab. `make sanitize` probes the runtimes, says so and exits 1; retry after
the next Xcode update (08-05-SUMMARY, Open 1).

**08-06 Observability + UI checks.** Logger categories, signposts for scan/switch rounds, MetricKit, hang
watchdog → auto trace, XCUITest smoke + accessibility audit, coverage gate 75 %. *Accept:* Instruments shows
switch rounds as intervals; a forced 500 ms main stall saves a trace with a `hang` mark; a11y audit passes.

**Ongoing rule (after 08-03).** Every bug plan starts from a trace; every seam change runs `make canary`.

## 7. What mature switchers do (and where this relies on them)

From memory, not re-read here, except the local alt-tab-macos copies (verify before quoting further):
- **alt-tab-macos**: unit tests for pure logic only (local `WindowFocusEventTests.swift`, `WindowFocusEventSpecs.md`);
  OS behaviour is learned from issues and user debug logs and kept as code comments (`Window.swift` 390–398 Space
  bounce, #5586). This phase turns such findings into executable fixtures.
- **yabai**: no automated suite; per-release breakage found by users. **Rectangle**: minimal tests, manual checks.
- **Amethyst**: unit tests over protocol-wrapped windows/screens with fakes: our seam pattern, no recorded reality.
- **Hammerspoon**: in-app XCTest host running tests against live APIs with TCC: closest to our canary suite.
Apple guidance: Swift 6 migration guide (staged strict concurrency), Xcode sanitizers, `os.Logger` privacy,
MetricKit, `performAccessibilityAudit` (macOS 14+). Record/replay = golden-master testing at the OS seam.

## 8. Open decisions for the founder (steering dashboard)

| # | Decision | Recommendation |
|---|---|---|
| D1 | Commit traces to the repo (redacted) or keep them local only? | Commit fixtures (trimmed, redacted, gz < 200 KB); keep raw saved traces local |
| D2 | Keep bundle IDs in traces (Steam/Chrome identity) or hash them too? | Keep: behaviour is per app; titles are the sensitive part |
| D3 | Recorder always on in Debug, or only after a toggle? | Always on (ring in memory); you cannot predict the bug |
| D4 | Auto-save on suspicious outcomes, or only on your command? | Both, rate-limited; auto traces are kept 7 days locally |
| D5 | Fixture expectations: outcomes only, or also call order for SPI sequences? | Outcomes; call-order only where order *is* the behaviour (front→onFronted→makeKey→raise, already unit-tested) |
| D6 | Swift 6 mode in this phase, or only strict checking as warnings? | Warnings in 08-05, flip to Swift 6 in the same plan if ≤ 2 days; else its own plan |
| D7 | Canaries may move their own window across Spaces with SPI (test-only)? | Yes; no user windows are touched |
| D8 | Which macOS versions get expectation files? | The one you run (26) now; add a file when you upgrade, never backfill |
| D9 | Sanitizer jobs in CI (≈ +15 min) or local only? | CI for ASan/UBSan, TSan nightly or on PRs touching tracker/switch |
| D10 | Replace `/tmp/alttab-events.log` text with output generated from the trace? | Yes; one source of truth, same human-readable lines |
