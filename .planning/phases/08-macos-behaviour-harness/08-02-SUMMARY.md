---
phase: 08-macos-behaviour-harness
plan: 02
subsystem: Debug trace recorder, tracker/store/switcher taps, replay of switches, panel label, CI check
tags: [recorder, redaction, ring-buffer, auto-save, event-log, replay, debug-label]
dependency_graph:
  requires: [08-01]
  provides: [TraceRecorder, tracing decorators, TraceSession, switch replay, resume checkpoints, release-symbols]
key_files:
  created:
    - AltTab/AltTab/TraceRecorder.swift (#if DEBUG: ring, triggers, save)
    - AltTab/AltTab/TraceEncoder.swift (#if DEBUG: tokens, redaction, line building, event-log render, gzip, header)
    - AltTab/AltTab/TraceTaps.swift (#if DEBUG: TracingWindowFacts, TracingWindowControl, TraceObservation)
    - AltTab/AltTab/TraceSession.swift (#if DEBUG: app wiring, 10 s checkpoints, HangDetector/HangWatchdog, Save Trace…)
    - AltTab/AltTabTests/Replay/{ReplayAnswers,ReplayWindowControl,TraceRecorderTests}.swift
  modified:
    - AltTab/AltTab/WindowTracker.swift (TrackerInput, receive funnel + onInput, resumeTracking)
    - AltTab/AltTab/WindowStore.swift (onApplied), WindowSwitcher.swift (onSwitch)
    - AltTab/AltTab/WindowSwitchTypes.swift (SwitchEvent, WindowStoring.recordSwitch), SwitcherViewModel.swift (uses it)
    - AltTab/AltTab/AppDelegate.swift (Debug: decorators, session, menu item), PreferencesMenu.swift (addDebugItem)
    - AltTab/AltTab/SwitcherPanel.swift (Debug build label), DebugEventLog.swift (sink + write)
    - AltTab/AltTab/TraceSchema.swift (switch line; JSONValue via JSONSerialization)
    - AltTab/AltTabTests/Replay/{ReplaySession,ReplayWindowFacts,VirtualScheduler,Fixture,FixtureReplayTests}.swift
    - AltTab/AltTabTests/Views/SwitcherPanelTests.swift (label test)
    - docs/trace/trace-schema-v1.json, Makefile (release-symbols, in ci), .github/workflows/ci.yml (one step)
metrics:
  tests: 327 XCTest (326 + label test; 1 skipped as before) + 24 Swift Testing in 3 suites (1 opt-in, skipped by default)
  coverage: 78.31% (3622/4625), minimum 60% (Debug-only UI glue is the uncovered part)
  lint 0, analyze green, Release build green; release-symbols clean on Release, fails on Debug
---

# 08-02 Summary: Debug trace recorder

## Result

Debug builds now record what macOS answers at the facts and control seams, every tracker input, every store event
and every switch request and outcome. They hold the last 180 s in memory, starting at a checkpoint, and save a gzip
JSONL trace on **Save Trace…** or on the founder's triggers. A saved trace replays through the real store, tracker
and switcher with zero divergences. Release builds contain none of it. The switcher panel shows "Debug build · 1.1 (2)"
bottom-right in Debug only.

## Evidence

| Criterion | Check | Result |
|---|---|---|
| Record → save → replay, zero divergences | `TraceRecorderTests.roundTrip`: a live session (real store, tracker, switcher over doubles wrapped by the decorators; start, Space change + settle, AX window created, switch, app quit) saved through `save(reason:note:)`, read back from the `.jsonl.gz`, replayed | 0 divergences; same store shape (`3:onCurrentSpace`, `4:elsewhere`); switch `switched` in both; switch writes visible |
| Mid-session start | `resume`: replay from the 2 s checkpoint (`tracker: resume`) | 0 divergences, same store |
| No flake | round trip, resume and fixture suites at `-test-iterations 100` | 100/100 each, 0 failures |
| Saved file is standard | exported recorded trace: `gzip -t` and jsonschema against `docs/trace/trace-schema-v1.json` | ok, ok (07-05 fixture too) |
| Opt-in replay of any saved trace | `TEST_RUNNER_ALTTAB_REPLAY_TRACE=<file>` on the exported trace | `2 windows, 1 switch reports, 30 calls, 0 divergences`; skipped in normal runs |
| Redaction | `redaction`: titles "Quarterly salary review.xlsx", "W4", "W9"; app names "Editor", "Browser" | none in the saved trace; `com.example.app10` (bundle ID) kept; equal titles hash equally within a trace, differently across traces; empty stays empty; no bundle ID → `unbundled:<hash>` |
| Release has no tracer | `make release-symbols RELEASE_APP=<scratch Release>` (nm + strings on every binary in Contents/MacOS) | clean; the same check on the Debug app fails (finds `HangWatchdog` in `AltTab.debug.dylib`), so the check can fail; Release has no "Debug build" string |
| Caller cost | `callerCost`: p95 of `recordCall` for a 40-row CG sample, 1 000 calls, real serial queue | < 50 µs (asserted) |
| Triggers | `triggers`: unverified → saves `-unverified`; re-press within 1.5 s → `-repress`; failed → `-failed`; second trigger within 60 s → nothing; appOnly and superseded → nothing | as stated; `HangDetector` reports once per stall at ≥ 250 ms |
| Ring | `ringTrim` (ring 5 s): after the next checkpoint the ring starts at the newest checkpoint older than the window | starts at the 2 s checkpoint |
| Event log from the trace | `eventLog`: tracker text, `input …`, `switch request …`, `switch report …`, `MARK …` lines in trace order; no JSON | as stated |
| Debug label | `SwitcherPanelTests.testDebugBuild_showsBuildLabelBottomRight` | label text, right half, bottom quarter |
| Existing behaviour | 326 earlier XCTest tests unchanged and green; inputs now enter through `receive`, with the same handlers and log lines | green |
| Gates | `make lint`; `make analyze test-coverage coverage-check` (scratch DERIVED_DATA/RESULT_BUNDLE/LOG_DIR) | 0; ANALYZE SUCCEEDED; 78.31 % |

## How it works

- **Taps, no new behaviour.**
  - Every notification handler and the AX observer callback call `WindowTracker.receive(TrackerInput)`. Its
    `onInput` hook sees each input first.
  - `WindowStore.onApplied` gets the event and the resulting tree, outside the lock.
  - `WindowSwitcher.onSwitch` gets each request and each report.
  - The facts and control seams are wrapped by decorators in `AppDelegate` (Debug only), plus the running-app
    list.
- **Hot path.** A caller takes a timestamp and enqueues a builder. Tokens, redaction and JSON encoding run on the
  recorder's utility queue, at about 1.4 ms per 40-row CG sample, never on main.
- **Redaction at record time.**
  - Titles become `{len, h}`: HMAC-SHA256 with a random per-recorder key that is never written, 3 bytes shown.
  - Apps become bundle IDs.
  - Free-text event-log lines, which can carry raw titles (the rejections line), pass through the recorder
    queue to `/tmp/alttab-events.log` but are never stored in the ring.
- **Checkpoints.** One `start` checkpoint before `startTracking`, then a `resume` checkpoint every 10 s from a main
  timer, where store sends happen. Trimming happens when a checkpoint arrives, so the ring always begins at one.
- **Replay additions.**
  - `ReplayAnswers` now serves facts and control alike.
  - Serving an answer moves virtual time to the moment macOS gave it, so switch deadlines see real latency.
  - Switch requests are injected at their recorded times. Completions go through `recordSwitch`, the same rule
    as the UI.
  - `expect.json` `switch` entries check the outcome and, optionally, the write order (founder answer 5).

## Deviations and limits

1. **The founder-machine 2-minute session was not run.** The brief says no app launch. The scripted session above
   is the in-lane equivalent. UAT for the foreman or founder:
   1. Run the Debug build for 2 minutes.
   2. Pick Save Trace… with a note.
   3. Run `cd AltTab && TEST_RUNNER_ALTTAB_REPLAY_TRACE=~/Library/Logs/AltTab/traces/<file>.jsonl.gz xcodebuild -project AltTab.xcodeproj -scheme AltTab -derivedDataPath <scratch> -configuration Debug -destination 'platform=macOS' test -only-testing:AltTabTests/FixtureReplayTests`.

   Expected: 0 divergences.
2. **p95 is measured by a test, not by signposts.** Signposts come in 08-06.
3. **Save Trace… is a menu item only.** There is no global hotkey; the founder asked for "a manual Save trace
   command".
4. **No observer-registration decorator.** Registration is not a decision input, and replay stays permissive.
5. **Resume checkpoints can miss work in flight.** A scan whose calls precede the checkpoint and whose store send
   follows it is not replayed from that checkpoint. 08-03 should start fixtures at the oldest checkpoint and check
   that the replay matches.
6. **Event digests are recorded, not yet asserted in replay.** The `switch` line is additive, so v stays 1.
7. **The tracker still logs Space, wake and display changes as text.** The renderer skips those notif lines to
   avoid duplicates.
