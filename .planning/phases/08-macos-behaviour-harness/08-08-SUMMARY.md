---
phase: 08-macos-behaviour-harness
plan: 08
subsystem: window switch, replay harness
key_files:
  created: [AltTab/AltTabTests/Fixtures/08-08-focused-never-raised/]
  modified:
    - AltTab/AltTab/{WindowSwitcher,WindowSwitchTypes,TraceSchema}.swift
    - AltTab/AltTabTests/Replay/{ReplayAnswers,ReplayHarnessTests,Fixture,FixtureReplayTests}.swift
    - AltTab/AltTabTests/Services/WindowSwitcherTests.swift
    - scripts/fixture.py, scripts/tests/test_fixture.py
metrics:
  tests: 353 XCTest (13 skipped) + 31 Swift Testing, 0 failures
  coverage: 79.40% (3813/4802), gate 75%
---

# 08-08 Summary: focused but never raised

**Cause.** Not a startup race. Remote-token discovery had finished and found no Chrome window, so window 53732 had
no AX element. The element-less switch path fronted the window through SkyLight, which focused it inside Chrome, but
never raised it. Its Space did not move, and the reopen fallback then focused another Chrome window.

**Fix.** When the app reports the target focused, `elementless` acquires the element (the focused window now answers)
and raises it. AX only, no second synthetic click. If there is still no element it keeps waiting, then reopens the
app as before. A landing hands the element to the store.

**Harness.** A trace call can carry `after: <control function>`: macOS's reaction to a call the recorded run never
made. Replay serves it only once our code makes that call. `fixture.py import --raise-log --raise-match` lifts it
from a later landed switch of the same window and element. The determinism test decodes each trace once (27 s to
2.5 s, still 100 replays).

**Limits.**
- Not yet seen live: needs a new build and a switch to a Chrome window not visited since launch.
- Discovery still finds no Chrome window. Those windows get their element on the first switch.
- This path does not do the origin-Space front repair (07-12) that the normal path does; it never did.
