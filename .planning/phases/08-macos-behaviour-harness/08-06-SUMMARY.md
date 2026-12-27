---
phase: 08-macos-behaviour-harness
plan: 06
subsystem: observability, accessibility, CI
tags: [os-log, signposts, metrickit, hang-watchdog, accessibility, coverage, github-actions]
dependency_graph:
  requires: [08-05]
  provides: [Log categories, Signposts, MetricKitSink, accessible panel, coverage gate 75, ci.yml + dev.yml]
key_files:
  created:
    - AltTab/AltTab/Observability.swift (Log categories, Signposts: scan / switch / round)
    - AltTab/AltTab/MetricKitSink.swift
    - AltTab/AltTabTests/Services/ObservabilityTests.swift
    - .github/workflows/dev.yml (workflow_dispatch)
  modified:
    - AltTab/AltTab/{WindowSwitcher,WindowTracker,DebugEventLog,TraceSession,AppDelegate,ThumbnailView,SwitcherPanel}.swift
    - AltTab/AltTabTests/Views/SwitcherPanelTests.swift (accessibility audit)
    - .github/workflows/ci.yml, Makefile (COVERAGE_MIN 75)
    - .planning/phases/08-macos-behaviour-harness/{08-CONTEXT.md,08-05-SUMMARY.md} (sanitizer known issue)
metrics:
  tests: 345 XCTest (13 skipped: 12 canaries + 1 as before) + 30 Swift Testing, 0 failures
  coverage: 79.23% (3780/4771), gate now 75%
  lint 0, fixture-check clean, analyze green, Release 0 Swift warnings, release-symbols clean
---

# 08-06 Summary: observability, accessibility, CI trimmed

## Result

- **Signposts.** Instruments can show a switch and each of its rounds as signpost intervals, plus every tracker
  scan. Event-log lines also go to the unified log (`com.alttab.app`, categories `tracker` and `switch`, logged
  `.private` because they hold titles).
- **MetricKit.** Diagnostic payloads (hangs, crashes, CPU and disk exceptions) are written as JSON to
  `~/Library/Logs/AltTab/metrickit/`, next to the traces, in all builds.
- **Hang watchdog.** A real 500 ms main-thread stall saves a trace with a `hang` mark. The threshold is now 400 ms
  (it was 250): the founder's first auto-save was a lone 256 ms stall.
- **Accessibility.** The switcher panel now speaks to VoiceOver. It had no accessibility at all before: each cell
  is a button labelled "<title>, <app>[, minimized | on another Space | app hidden]", the selected cell is
  announced, and pressing switches.
- **Coverage gate** is 75 % (coverage is 79.23 %).
- **CI** runs only basic and security checks on push and pull request: lint and fixture scrub, unit tests with the
  coverage gate, and a gitleaks secret scan, with read-only permissions. The static analyzer and the Release build
  with its no-trace-code check moved to `dev.yml`, run on demand. Sanitizers and canaries stay local.

## Evidence

| Criterion | Check | Result |
|---|---|---|
| Switch rounds as intervals | ran the switcher and tracker tests, then `/usr/bin/log show --signpost --predicate 'subsystem == "com.alttab.app"'` | begin/end pairs: `[com.alttab.app:switch] … begin] switch: window 7` / `end] switch: switched`, `round: round 1` begin/end, `[com.alttab.app:tracker] … scan: <reason>` begin/end (306 lines in 4 min) |
| Forced 500 ms stall saves a trace | `ObservabilityTests.testForcedHalfSecondMainStall_savesATraceWithAHangMark`: real `HangWatchdog`, `Thread.sleep(0.5)` on main | `<iso>-hang.jsonl.gz` saved; mark `trigger: hang`, "main thread stalled ≥ 400 ms" |
| No false hang | `testResponsiveMainThread_savesNothing` (1 s) | nothing saved |
| MetricKit sink | `testMetricKitPayloads_…`: payload JSON written, unique names, same parent as the traces | passed (no real payload yet: MetricKit delivers after use) |
| Accessibility audit | `SwitcherPanelTests.testAccessibility_*`: every accessibility element in the panel has a label (the audit found the unlabelled scroll view, now "Window grid"); cells are buttons with the expected labels; the cell speaks once; selection is announced; press calls the switch | passed |
| Coverage gate 75 % | `make coverage-check` | 79.23 %, minimum 75 % |
| CI shape | workflows parsed (PyYAML), with assertions: ci.yml on push/PR has jobs lint, test, secrets and no analyze or build; dev.yml on workflow_dispatch has analyze, build, release-symbols; both `contents: read`; no sanitize or canary | ok |
| No secret in the repo | safe-anything scan, 246 files, tests and fixtures included | 0 findings |
| Gates | `make lint fixture-check analyze test-coverage coverage-check`; Release build + `make release-symbols` | all green; Release 0 Swift warnings |

## Deviations and limits

1. **No XCUITest smoke.** It needs a UI-test target that launches AltTab, with Accessibility for the runner and
   the global event tap, and this lane must not launch the app. In its place is an in-process accessibility audit
   of the real panel. The panel previously had no accessibility support, so the audit led to real fixes. An
   XCUITest smoke (launch with fake data, open, Tab, Esc, `performAccessibilityAudit`) remains a local, founder-run
   option for later.
2. **Instruments was not opened.** The signposts were verified in the unified log, which carries the same interval
   data the os_signpost instrument displays. Founder check: Instruments, "os_signpost" or "Points of Interest",
   subsystem `com.alttab.app`, then switch to a window.
3. **The CI changes are unverified until the next push** (no git writes in this lane). Risks:
   - the gitleaks action has not run;
   - the `macos-15` runner's default Xcode must support the app target's Swift 6 mode (Xcode 16+ does) and the
     project as Xcode 26 wrote it.
   The first push shows both.
4. **gitleaks was not run locally.** Docker could not pull the image because its credential helper is not on
   PATH, and I did not change the Docker config. safe-anything found no secrets in the working tree; the CI job
   also scans history.
5. **The hang threshold changed: 250 ms → 400 ms.** The context said 250; the founder's first trace showed that
   is noisy.

## Phase 8 status

08-01 to 08-06 are done (08-06 uncommitted). Open items carried forward:
- sanitizer runtimes broken on macOS 26.7.3 with Xcode 26.2, so `make sanitize` is red by design until the next
  Xcode;
- A5's other-Space half;
- the founder's `make canary DISRUPTIVE=1` run;
- XCUITest smoke (optional);
- the first CI run of the new workflows.
