---
phase: 08-macos-behaviour-harness
plan: 13
subsystem: window store, window switch, replay harness
key_files:
  created: [AltTab/AltTabTests/Replay/README.md]
  modified:
    - AltTab/AltTab/{WindowTree,WindowTreeTypes,WindowSwitchTypes,SystemWindowControl}.swift
    - AltTab/AltTabTests (switcher, tracker, facts and replay tests)
    - scripts/fixture.py, scripts/tests/test_fixture.py
metrics:
  tests: 377 XCTest (14 skipped) + 36 Swift Testing, 0 failures
  coverage: 80.21% (4037/5033), gate 75%
---

# 08-13 Summary: Codex re-review 2, last round

- **New major.** A landing report carries the element the switch started from. The store takes the report's element only if
  it holds none or still holds that one; an element the tracker learned meanwhile stays.
- **M3.** A scan's CG rows are compared by their own stamp with the snapshot accepted before the scan. The scan's own Space
  sample no longer makes its older rows look fresh.
- **Major 2.** `observe` reads the front app last, after every read that can block.
- **Minor 1.** A reaction belongs to the recorded attempt it lies in; a later attempt gets its own recorded answers.
- **Minor 2, in part.** `fixture.py import` warns when a trace starts with work in flight, or after the switcher was opened.

`violations()` moved to `WindowTreeTypes.swift` unchanged (lint size limits).

## Known limits
- **Raise after the user leaves (Major 2).** The user can still leave between the front-app sample and the raise. macOS has no
  call that checks and raises in one step. No blocking read is left in that gap.
- **Replay.** An overtaken scan is not interleaved, and an open switcher is not in a checkpoint, because the recorder sees no
  input when the switcher closes without a switch. See `AltTab/AltTabTests/Replay/README.md`.
