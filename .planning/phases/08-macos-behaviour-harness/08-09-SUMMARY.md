---
phase: 08-macos-behaviour-harness
plan: 09
subsystem: window store
key_files:
  created: [AltTab/AltTabTests/Fixtures/08-09-child-title-first/]
  modified:
    - AltTab/AltTab/{WindowTree,WindowTreeTypes,WindowFacts,AccessibilityService,Protocols,PrivateWindowAPI,TraceCheckpoint,TraceEncoder}.swift
    - AltTab/AltTabTests (tree, facts and tracker tests, mocks, replay fixture)
    - scripts/fixture.py, scripts/tests/test_fixture.py
metrics:
  tests: 360 XCTest (13 skipped) + 31 Swift Testing, 0 failures
  coverage: 79.27% (3851/4858), gate 75%
---

# 08-09 Summary: store correctness (Codex review 3, M1-M3)

- **M1, child elements.** A notification's element is checked: a window is used as is, a child is replaced by the
  window it names. If it names none, the fact only shows that a known window lives; it never confirms a candidate or
  adds a window. Title changes in traces older than this check count as unchecked.
- **M2, closed windows coming back.** The store keeps the newest successful CG sample. An AX fact or CG row older than
  that sample is refused when the sample lacks its ID. This also covers windows the store never knew. It refuses
  admission only: no new removal rule.
- **M3, placement going back.** A Space snapshot is stamped before it is read. The scan and liveness lanes share one
  freshness check, and placement always comes from the newest accepted snapshot.
- **Harness.** `fixture.py import --from-seq --inputs-until` cuts one moment out of a long trace. `expect.json` can
  name the element the store must hold (`store.element`).

The admission filter moved to `WindowTreeTypes.swift` unchanged (lint size limits).

**Limits.** The element check itself (`AXRole`, `AXWindow`) has only run against a mock, not a live app. The newest CG
sample is not in trace checkpoints, so a replay starting between a sample and an overtaken scan can differ from the app.
