---
phase: 08-macos-behaviour-harness
plan: 12
subsystem: window store, window switch, replay harness
key_files:
  modified:
    - AltTab/AltTab/{WindowTree,WindowSwitcher,WindowSwitchTypes,WindowTracker}.swift
    - AltTab/AltTab/{TraceCheckpoint,TraceRecorder,TraceSession,TraceSchema}.swift
    - AltTab/AltTabTests (switcher, tracker, replay and canary contract tests; 08-08 fixture trace regenerated)
    - scripts/fixture.py, scripts/tests/test_fixture.py
metrics:
  tests: 373 XCTest (14 skipped) + 35 Swift Testing, 0 failures
  coverage: 80.08% (4019/5019), gate 75%
---

# 08-12 Summary: Codex re-review fixes

- **Major 1.** A switch that lands on a window without an element now confirms that window in the store, so the next
  switch takes the normal path.
- **Major 2.** The corrective raise of 08-08 runs only while the target has the focus in the front app. It is checked
  when the focus is seen and again after acquiring the element.
- **M3.** When a newer Space snapshot has been accepted, an older scan no longer places windows from its CG rows.
- **M5.** Session replay opens the switcher when the recorded one opened and uses that list at the request. Traces
  without a recorded open still open at the request.
- **Minor 1.** A reaction (`after`) names its target (`raise:e23`, `makeKey:53732`) and holds for one switch attempt.
- **Minor 2.** Checkpoints carry `inFlight`: tracker work and switches not finished yet. The recorder's ring and
  `fixture.py` start at a checkpoint with none, if there is one.
- **Minor 3.** The canary fallback test writes its own baseline files; the shipped files are all checked.

**Limit.** Replay runs a scan in one piece, so it reproduces the final store of an overtaken scan, not the interleaving.
The held-scan tracker tests cover that.
