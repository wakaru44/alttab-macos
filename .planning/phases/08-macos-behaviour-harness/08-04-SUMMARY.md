---
phase: 08-macos-behaviour-harness
plan: 04
subsystem: live macOS canaries
tags: [canary, expectations, tcc, spaces, ax]
dependency_graph:
  requires: [08-03]
  provides: [make canary, CanaryTests A1-A12, CanaryExpectations/macos-26.json, canary traces]
key_files:
  created:
    - AltTab/AltTabTests/Canaries/{Canary,CanaryWindows,CanaryTests,CanaryContractTests}.swift, README.md
    - AltTab/AltTabTests/CanaryExpectations/macos-26.json (folder resource)
  modified:
    - Makefile (canary target), AltTab/AltTab.xcodeproj/project.pbxproj (Canaries group, CanaryExpectations)
    - docs/trace/trace-schema-v1.json and TraceSchema.swift doc (`source: canary`)
metrics:
  default run: 339 XCTest (12 canaries skipped + 1 as before) + 30 Swift Testing (4 canary contract); 78.41%
  make canary (founder's Mac, macOS 26.7.3 25G342): 6 pass, 6 skip with a named setup, 0 fail
  lint 0, analyze green
---

# 08-04 Summary: macOS canary suite

## Result

`make canary` checks AltTab's twelve macOS assumptions live, on the test host's own windows, against
`CanaryExpectations/macos-26.json`. In this lane's run on the founder's Mac (macOS 26.7.3, two displays):
- **Pass (6):** A1 (AX stops listing a window moved to another Space; CG keeps it), A2 (CG lists minimized windows
  and hidden apps), A3 (a destroyed window leaves CG in ~300 ms; IDs are not reused), A7 (the Space layout and
  window membership parse), A10 (an AX call to a stopped process returns in ~3 ms), A12 (AX unminimize restores
  the window and keeps its ID).
- **Skipped with a named setup (6):**
  - A4, A6, A8, A11 need `DISRUPTIVE=1`: fullscreen, front process, Space switch, key window.
  - A9: Screen Recording is granted, so the assumption can't be tested.
  - A5: inconclusive, see below.

A deliberately wrong expectation (`CANARY_EXPECTATIONS=<file>`, A3 expecting ID reuse) produced:

`MACOS CHANGED A3 (a destroyed window leaves CG quickly; window IDs are not reused within a session): idReused:
expected true on macOS 26.x, observed idReused=false on macOS 26.7.3 (25G342). Depends: ADR 0003 evidence-only
removal, liveness by ID. Trace: /Users/jmorales/Library/Logs/AltTab/canary/2026-12-27T22-09-52Z-canary.jsonl.`

## Evidence

| Criterion | Check | Result |
|---|---|---|
| Pass or skip with a named setup | `make canary` (scratch CANARY_DD and LOG_DIR) | 12 executed, 6 skipped, 0 failures; each skip names its setup |
| Contract message | `make canary CANARY_EXPECTATIONS=<wrong file>`, plus `CanaryContractTests.contractMessage` in the default run | message above; the unit test asserts its exact form and the trace lines |
| Recorded, not just asserted | canary trace for each run in ~/Library/Logs/AltTab/canary/ | header plus one mark per canary (verdict, observed IDs and timings); validates against the JSON Schema |
| Opt-in, never in default runs or CI | default `make test-coverage`; `grep -i canary .github/workflows/ci.yml` | `CanaryTests`: 12 skipped ("runs only through make canary"); no CI reference |
| Expectation file for the running macOS | `CanaryContractTests.expectationsForTheRunningMacOS` / `unknownMajor` | macos-26.json covers A1-A12; macOS 99 falls back to the newest file with "confirm and copy" |
| Gates | `make lint`; `make analyze test-coverage coverage-check` | 0; ANALYZE SUCCEEDED; 339 XCTest, 30 Swift Testing, 78.41 % |

## Findings (for the founder and foreman)

1. **Remote-token discovery (07-07) finds no window of the calling process on macOS 26.7.3: 0 elements, even on
   the current Space.**
   - The 07-12 unit test `testRemoteTokenDiscovery_findsAKnownWindowOfThisProcess` **fails** when its host is
     trusted (checked here with the signed canary build). In normal runs it is always skipped, because the
     default test host is not trusted. It is a test that could not fail, the very thing 07-12 #8 set out to
     remove.
   - Own windows cannot tell an in-process limitation (AX on our own process does not go through IPC, see 2)
     from a real discovery regression for other apps' windows on other Spaces.
   - A5 therefore skips as "inconclusive" instead of claiming a change.
   - **Next step:** a helper process we own (a tiny app with a window), or a check on the founder's machine
     against another app's other-Space window in Debug, by recording a trace with discovery calls. Not fixed
     here: it is a production question, outside 08-04.
2. **AX on our own windows is in-process.** AppKit answers it on the calling thread. The first version ran own-AX
   calls off main to avoid a deadlock, and AppKit trapped in `-[NSWindow deminiaturize:]`, crashing the test host
   during A12. Own-window canaries now run AX on main, and the README states the limit: AppKit's in-process path,
   not the IPC path AltTab uses for other apps.
3. **The signed test host has the founder's Accessibility and Screen Recording grants.** `make canary` signs with
   `AltTab Local Dev`, so the canaries really run. A9 needs a run without Screen Recording, which a person must
   revoke and restore.

## Deviations

1. **No separate test bundle or scheme.** The canaries are a grouped XCTest class in `AltTabTests`, skipped unless
   `make canary` sets `ALTTAB_CANARY=1`, which matches founder answer 7 (a group, opt-in, only via `make canary`).
   XCTest rather than Swift Testing because canaries must skip at runtime with a reason (`XCTSkip`). The cost: 12
   skipped tests show in every default run.
2. **The DISRUPTIVE gate was added.** Four canaries take focus, go fullscreen or switch the user's Space. This lane
   ran without them because the founder may be at the Mac. They need `make canary DISRUPTIVE=1` while nobody is
   using it.
3. **A10 uses a stopped `/bin/sleep`, not a stopped GUI app.** It proves the call is bounded, not the slow path of
   a hung app.
4. **Only the macOS 26 expectation file exists** (founder answer 8). Its values are AltTab's beliefs from Phase 7;
   the first full run (`DISRUPTIVE=1`) confirms or corrects A4, A6, A8 and A11.

## For the founder (UAT)

Once, while not using the Mac, with ≥ 2 Spaces on the main display and the Control-Right Mission Control shortcut
enabled: `make canary DISRUPTIVE=1`. Every canary should pass or skip with a named setup. A `MACOS CHANGED` line
means a belief in macos-26.json is wrong: the trace file shows what was observed.
