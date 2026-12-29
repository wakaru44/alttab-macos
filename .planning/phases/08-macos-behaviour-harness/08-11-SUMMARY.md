---
phase: 08-macos-behaviour-harness
plan: 11
subsystem: replay harness, canaries
key_files:
  created: [AltTab/AltTabTests/Fixtures/08-11-handoff-own-element/]
  deleted: [AltTab/AltTabTests/SanityTests.swift]
  modified:
    - AltTab/AltTabTests/Replay/{ReplaySession,Fixture,ReplayAnswers}.swift
    - AltTab/AltTabTests/Canaries/ and CanaryExpectations/macos-26.json
    - AltTab/AltTabTests/Services/{AccessibilityServiceTests,WindowSwitcherTests}.swift
    - scripts/fixture.py, scripts/tests/test_fixture.py
metrics:
  tests: 368 XCTest (14 skipped: 13 canaries + 1) + 32 Swift Testing, 0 failures
  coverage: 80.01% (3970/4962), gate 75%
  canary: 7 passed, 6 skipped (4 disruptive, A5 and A9 setup), 0 failures
---

# 08-11 Summary: test honesty (Codex review 3, M5-M7, m3)

- **M5.** A fixture's switch request now opens the real `SwitcherViewModel` on the replayed store and confirms the window.
  The element and placement it asserts are the ones the switcher received. Only `08-07-stale-child-element` keeps
  `"requests": "recorded"`, because it shows what macOS did with a child element our code no longer offers.
- **New fixture `08-11-handoff-own-element`.** The recorded and offered elements differ, and only the offered one can
  land. `after` can now name an element (`raise:e1573`); `from-event-log --own-element-match` lifts such a case.
- **M6.** The contract tests no longer depend on the running macOS. `make canary` prints a line when it has no baseline.
- **M7.** A10 proves each step: the app answered, it was stopped, the read timed out, the app answered again.
  Expectations can hold lower bounds (`min_`).
- **A13 (new).** A child element names its window: the live check of the 08-09 element rule.
- **m3.** `SanityTests` is gone; `SanityAppEnvironmentTests` already checks the test host.
