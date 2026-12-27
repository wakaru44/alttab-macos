---
phase: 08-macos-behaviour-harness
plan: 03
subsystem: fixture pipeline, Phase 7 corpus, replay gaps
tags: [fixtures, scrub, corpus, mutation, uat]
dependency_graph:
  requires: [08-02]
  provides: [make fixture, make fixture-check, make fixture-corpus, scripts/fixture.py, 7 corpus fixtures]
key_files:
  created:
    - scripts/fixture.py, scripts/tests/test_fixture.py
    - scripts/corpus/README.md + 6 reconstructed switch logs
    - AltTab/AltTabTests/Fixtures/{07-08-fullscreen-recreated-id, 07-09-false-success-after-spi,
      07-09-steam-axless-minimized, 07-11-cross-space-round-two, 07-12-covered-after-raise,
      07-12-placement-stale-onscreen, 07-12-superseded-write}/ (trace.jsonl, expect.json, README.md)
  modified:
    - AltTab/AltTab/WindowTracker.swift (TrackerInput.switcherOpened), AppDelegate.swift (sends it)
    - AltTab/AltTab/TraceSchema.swift, TraceEncoder.swift (switcherOpened notif), docs/trace/trace-schema-v1.json
    - AltTab/AltTabTests/Replay/{ReplaySession,ReplayAnswers,ReplayWindowControl,VirtualScheduler,Fixture,
      FixtureReplayTests,ReplayHarnessTests}.swift
    - AltTab/AltTabTests/Fixtures/07-05-space-change-stale-onscreen/trace.jsonl (6-hex title hashes)
    - Makefile (fixture, fixture-check in ci, fixture-corpus), .github/workflows/ci.yml (fixture-check step)
metrics:
  tests: 327 XCTest (1 skipped as before) + 26 Swift Testing in 3 suites (8 fixtures; 1 opt-in skipped); 9 Python
  coverage: 78.41% (3629/4628), minimum 60%
  lint 0, fixture-check clean, analyze green (before the last harness-only edits), Release clean of trace code
---

# 08-03 Summary: fixture pipeline and Phase 7 corpus

## Result

- **New founder failures:** `make fixture TRACE=<saved .jsonl.gz> NAME=<slug>` turns a saved trace into a
  committed fixture. It checks the schema, re-scrubs every string against an allow-list, starts at the oldest
  checkpoint, gzips, and writes expect.json and README stubs for the agent to fill.
- **The Phase 7 corpus:** 8 fixtures (07-05 plus 7 new). Each is green on HEAD and red with its fix put back.
- **First real founder trace:** the replay of an auto-saved hang trace from the UAT session found a matcher gap.
  It is fixed, and that trace now replays with 0 divergences.

## Evidence

| Fixture | Mutation (fix put back, then reverted) | Red result |
|---|---|---|
| 07-08-fullscreen-recreated-id | `recordSwitch` sends the requested ID as landed | `expected 8518 listed`, `8421 absent`, `recency head 8421` |
| 07-09-false-success-after-spi | `landed()` ignores on-screen and Space visibility | `expected 5426 appOnly, got switched` (07-11 also goes red) |
| 07-09-steam-axless-minimized | elementless path returns before the reopen fallback | `expected appOnly, got unverified`; writes lack `reopen` |
| 07-11-cross-space-round-two | no early round (`giveUpEarly` off) | writes: one round instead of two |
| 07-12-covered-after-raise | a covered landing is accepted before the re-raise | writes lack the second `raise` |
| 07-12-superseded-write | the ticket check always passes | `expected 328 superseded, got unverified`; a second round of writes |
| 07-12-placement-stale-onscreen | `SpaceSnapshot.isVisible` always nil (the CG bit wins) | `placement of 6476: expected elsewhere, got onCurrentSpace` |
| 07-05-space-change-stale-onscreen | 08-01: old rule 2 / no settle scan | red (08-01-SUMMARY); trace changed only in hash length since |

- **Each mutation is specific.** Each one fails only its own fixture, except M2, which 07-11 also catches. `grep
  MUTATION` finds nothing, and `git diff` shows no change left in `WindowSwitcher.swift`,
  `WindowSwitchTypes.swift` or `WindowFacts.swift`.
- **HEAD gates:** `make lint` 0; `make fixture-check` clean (8 fixtures, 9 Python tests);
  `make test-coverage coverage-check` gives 327 XCTest (1 skipped, as before) and 26 Swift Testing passed, at
  78.41 %. `make analyze` passed after the production edits; only test files changed since.
- **Release:** a scratch build passes `make release-symbols`.
- **Determinism:** the fixture suite passed `-test-iterations 100`, 100/100. Every fixture also passes the JSON
  Schema.
- **Founder UAT trace** (`~/Library/Logs/AltTab/traces/2026-12-27T21-44-45Z-hang.jsonl.gz`, auto-saved on a
  256 ms main-thread stall, macOS 26.7.3, Mac14,6, two displays, 171 s of ring):
  - **Replay:** first run had 5 divergences, now 0 (30 windows, 6 calls).
  - **Scrub:** clean on real recorder output.
  - **Import dry run:** `fixture.py import --fixtures <scratch>` wrote 38 lines, 3.8 KB gzipped. It is not
    committed: there is no bug to expect.

## What the founder trace taught

A burst of six `titleChanged` notifications arrived within 0.7 ms. The worker answered them 5 ms later, after the
next notification. The 08-01 rule only accepted answers before the next input, so those calls went unmatched. The
matcher now has a last fallback: the earliest unused answer after `now`, served without moving virtual time past
the input. A harness test (`burst`) pins it.

## How the corpus was built

- **The Phase 7 logs are gone.** `/tmp/alttab-events.log` starts on 2026-12-27 and mixes in unit-test output.
- **Six cases are switch lines written in the real switcher log format** (`scripts/corpus/*.log`). They are rebuilt
  from the 07-08, 07-09, 07-11 and 07-12 summaries, `07-11-switch-table.txt` and the code. `make fixture-corpus`
  lifts them with `fixture.py from-event-log`, keeping the hand-edited expect.json and README.md
  (`--keep-docs`).
- **Lifted fixtures hold control answers only.** They start from a `resume` checkpoint containing the target
  windows, so no AX facts are needed. Each README says what is reconstructed: timings and the samples between log
  steps.
- **07-12 #3 is a hand-written tracker trace:** liveness plus a Space-change scan with a stale CG bit.

## Deviations

1. **Bug check by mutation on HEAD, not by replaying on the pre-fix commits with `git worktree`.** The harness did
   not exist then (no Scheduling seam, trace types or `recordSwitch`), and `git worktree` writes to `.git`, which
   the brief forbids. Putting each fix back on HEAD tests the same claim, as in the 07-12 N1 practice.
2. **07-12 #1 (stale negative evidence) has no fixture.** It needs the liveness and tracker lanes to overlap. The
   single-executor replay cannot produce that interleaving, which is the gap 08-05's TSan run covers. The reducer
   tests `testDelayedLiveness_olderThanANewWindow_doesNotRemoveIt` and
   `testDelayedScan_olderThanANewWindowOfAnotherApp_doesNotRemoveIt` keep pinning it.
3. **Two replay changes go beyond the plan, both needed for the corpus:**
   - Liveness is a recorded input now (`switcherOpened`, a removal path that was missing from 08-02 traces).
   - Inputs are delivered while a switch lane sleeps (supersede), and writes are attributed per switch.
4. **Lifted fixtures assert write order** (founder answer 5: call order for the switch sequence), plus outcomes and
   store effects.

## For the foreman

- **Possible noise in the hang trigger.** The founder's first auto-save was a 256 ms stall with nothing else
  happening nearby. The 250 ms threshold may be noisy; if more such traces appear, raise it to 500 ms (08-06
  revisits the watchdog).
- **Redundant checkpoints.** Traces carry one checkpoint every 10 s even when the tree did not change (17 in that
  trace). A later plan can skip unchanged checkpoints.
