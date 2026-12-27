---
phase: 08-macos-behaviour-harness
plan: 01
subsystem: test harness (replay), tracker/switcher time seam, store clock
tags: [replay, determinism, trace-schema, fixtures, swift-testing]
dependency_graph:
  requires: []
  provides: [Scheduling seam, injectable EvidenceClock, trace schema v1, checkpoint, replay harness, fixture suite]
key_files:
  created:
    - AltTab/AltTab/Scheduling.swift (Scheduling, SchedulerLane, DispatchScheduler; tracker/switcher scheduler inits)
    - AltTab/AltTab/TraceSchema.swift (#if DEBUG: TraceLine v1, TraceFile, header/call/notif/mark/event, JSONValue)
    - AltTab/AltTab/TraceCheckpoint.swift (#if DEBUG: TraceCheckpoint, TraceTree <-> WindowTree, fact values)
    - docs/trace/trace-schema-v1.json (JSON Schema twin)
    - AltTab/AltTabTests/Replay/{VirtualScheduler,ReplayWindowFacts,ReplaySession,Fixture}.swift
    - AltTab/AltTabTests/Replay/{FixtureReplayTests,ReplayHarnessTests}.swift (Swift Testing)
    - AltTab/AltTabTests/Fixtures/07-05-space-change-stale-onscreen/{trace.jsonl,expect.json,README.md}
  modified:
    - AltTab/AltTab/WindowFacts.swift (EvidenceClock: instance + shared; `next()` unchanged)
    - AltTab/AltTab/WindowStore.swift (init(tree:clock:); events stamped by the injected clock)
    - AltTab/AltTab/WindowTree.swift (restore init, in an extension)
    - AltTab/AltTab/WindowTracker.swift (defaults from DispatchScheduler; settleDelay constant)
    - AltTab/AltTab/WindowSwitcher.swift (defaults from DispatchScheduler)
    - AltTab/AltTab.xcodeproj/project.pbxproj (new files; Fixtures folder as a test resource)
metrics:
  tests: 326 XCTest (unchanged, 1 skipped as before) + 14 Swift Testing (2 suites), all green
  coverage: 78.99% (2971/3761), minimum 60%
  lint 0, analyze green, Release build green; Release binary: 0 trace symbols
---

# 08-01 Summary: deterministic replay spike

## Result

A trace now replays through the real `WindowStore` and `WindowTracker` on virtual time and is checked against
outcomes in `expect.json`. The reconstructed 07-05 fixture is green on HEAD and red when either half of the 07-05
fix is removed. Production behaviour is unchanged: the app uses the same queues, delays and clock as before.

## Evidence

| Criterion | Check | Result |
|---|---|---|
| Fixture green on HEAD | `FixtureReplayTests` in `make test-coverage` | passed |
| Red with the 07-05 rule put back | temporary mutation in `WindowTree.reconcile`: remove a known window that AX did not list while CG reports it on screen | red: `store: 11 was removed during the replay (removed in order: [11, 12, 21])` (same for 12, 21), plus two divergences: the mutated code called `discoverWindows` for 501 and 502, which the trace never saw |
| Red without the settle rescan | temporary mutation: no `settle` scan in `spaceOrWakeChanged` | red: `placement of 11: expected elsewhere, got onCurrentSpace` (same for 12, 21) |
| Existing tests unchanged and green | `make test-coverage` | 326 executed, 1 skipped (as before), 0 failures |
| No flake | `-test-iterations 100` on the fixture suite; each iteration also replays the fixture 100 times in process and compares digests (tree + every call) | 100/100 passed, 0 failures |
| Timings identical | defaults now come from `DispatchScheduler`: axQueue async, global utility, main `asyncAfter(1 s)`, main async, `Thread.sleep`, `Date()`; `WindowSwitcherTests` (54) unchanged and green | green |
| No tracer in Release | Release build to scratch, `nm` | 0 `Trace*` / `JSONValue` symbols |
| Lint, analyze, coverage | `make lint`; `make analyze test-coverage coverage-check` (scratch DERIVED_DATA, RESULT_BUNDLE, LOG_DIR) | 0 violations; ANALYZE SUCCEEDED; 78.99 % |
| Schema twin agrees | fixture `trace.jsonl` validated against `docs/trace/trace-schema-v1.json` (jsonschema, ephemeral `uv` env) | ok |

## How replay works

- **Time.** `VirtualScheduler` implements `Scheduling`: every lane (main, tracker, liveness, switcher) runs on one
  serial executor, ordered by due time, then by scheduling order. `sleep` moves virtual time (switch polls).
- **Stamps.** The store and the replay facts share one `EvidenceClock(startingAt: checkpoint.clock)`, so stamps
  follow call order exactly as in the app.
- **Start state.** The checkpoint restores the tree (elements as tokens). v1 checkpoints say `"tracker": "start"`:
  replay calls `startTracking()` at the checkpoint time and the trace holds that scan's answers.
- **Inputs.** Space change, wake and screen-parameter notifications are posted to the tracker's own (private)
  notification centers, so the real wiring runs. App notifications (activate, launch, terminate, hide) enter at the
  tracker's handler for them: a recorded PID cannot be turned back into an `NSRunningApplication`.
- **Answers.** Matched by `(seam, fn, args)`, never by call order. A call at virtual `now` gets the earliest unused
  recorded answer in `[now, boundary)`, where `boundary` is the next input or the next scheduled work. If there is
  none, it gets the latest recorded answer before `boundary`. A call with no recorded answer is a divergence and
  fails the fixture (unless `"unrecorded": "nil"`), with the nearest recorded calls in the message.
- **Outcomes.** `expect.json` checks `store.contains`, `absent`, `never_removed` (every removal during the replay is
  recorded), `placement`, `recency_head`, and the tree invariants.

## Deviations from 08-CONTEXT

1. **Matching rule refined.** The plain "latest answer with `t_ns` ≤ now" serves a stale answer. A recorded answer
   comes after its cause (worker latency), and the settle scan's answer would also feed the first scan, which hides
   exactly the 07-05 bug. The windowed rule above fixes this. "Latest before" stays as the fallback.
2. **`SwitchRequests` takes no scheduler.** It has no time dependency (generation and locks only), so there is
   nothing to inject.
3. **Deferred to 08-02, the recorder:**
   - `ReplayWindowControl`: switch fixtures need the control seam recorded. An `expect.json` with `"switch"` fails
     as unsupported.
   - Matched observer-registration calls: replay uses the permissive `MockAXObserverRegistrar`, because
     registration is not a decision input.
   - A `resume` checkpoint mode for traces trimmed mid-session.
   - The `switch` line kind, added without a version bump.
   - `event` lines are defined but not yet checked during replay.
4. **Fixtures stay plain JSONL.** gzip comes with the fixture pipeline (08-03).
5. **The 07-05 fixture is reconstructed, not recorded.** It is written from 07-05-SUMMARY, where the stale bit was
   inferred, never observed live. Its README says so. A recorded trace replaces it once 08-02 exists.

## Next (08-02)

Tracing decorators produce exactly these line types: `TraceCall` for facts, control and observers,
`TraceNotification` and the checkpoint. The token table is the production twin of `ReplayElements`. Redaction
writes `TraceTitle`. Add the Debug-only "Debug build · <version>" panel label (founder answer 3).
