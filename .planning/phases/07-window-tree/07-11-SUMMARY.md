---
phase: 07-window-tree
plan: 11
subsystem: switch
tags: [cross-space, early-retry, re-press, origin-space-repair, diagnostics, two-displays]
dependency_graph:
  requires: [07-10]
  provides: [early round on no Space move, re-press join, origin-Space repair, onFronted panel timing, per-display logging]
key_files:
  created:
    - AltTab/AltTab/SwitchRequests.swift (generation, join, nudges)
    - AltTab/AltTab/WindowSwitchTypes.swift (outcome, observation, verification types, seams; split for lint)
    - .planning/phases/07-window-tree/07-11-switch-table.txt (all 95 switches tabulated)
  modified:
    - AltTab/AltTab/WindowSwitcher.swift, SystemWindowControl.swift, PrivateWindowAPI.swift (SpacesProbe: displays,
      active Space, SLSSpaceSetFrontPSN), SwitcherViewModel.swift (panel ordered out on onFronted)
    - tests: WindowSwitcherTests (+9), WindowSwitchDoubles
metrics:
  tests: 291 -> 300 (all green)
  coverage: 76.50% (2442/3192), minimum 60%
  analyze, lint (0), Release build (0 warnings): green
---

# 07-11 Summary: cross-Space switches on the first press

## Task 1: the log (`07-11-switch-table.txt`)

95 switches: 79 switched, 9 superseded, 6 appOnly, 1 unverified.

- **All 16 non-successes are cross-Space** (the target's Space was not visible). Every same-Space switch landed,
  except one Blender switch that a newer request superseded.
- **The foreman's signature only partly holds.** The before-state "target is already the app's focused window"
  correlates with success: cross-Space with the target unfocused gave 3 switched and 11 failed. But it is not
  enough on its own:
  - **Our in-process round 2 never landed (0 of 12).** That includes rounds that started with Chrome front and
    6476 already focused: 14:49:17, 03:08:30 and 03:10:32.
  - **A fresh press from the same state landed every time** it was tried after a failure: 14:47:23, 14:47:49,
    14:49:17 (second), 03:08:30 (second), 03:10:39. Each took about 470–550 ms, the length of the Space animation.
- **Hypothesis that fits all of this (not proven):** the Space move needs the target to be key already *and* a
  recent user input. Round 1 makes the window key without moving the Space. Round 2, 1.5 s later, is too late
  after the input. A re-press is fresh input.
- The Blender (22:39:52) and ChatGPT (02:57:34) supersedes were newer requests from the founder cycling, not
  failures.

## Task 2: upstream (local copies in `.planning/foreman/work/codex-switch/upstream/`)

- `Window.swift` 390–392: the macOS bug note: switching to a window on another Space switches to that Space and
  then "quickly switches back".
- `Window.swift` 393 and 402–404: captures the origin Space, and the origin front app only when the target is
  *known* to be cross-Space. An unknown Space must not repair the current one (#5586, 394–398).
- `Window.swift` 455–460: `_SLPSSetFrontProcessWithOptions(wid, userGenerated)`, then `onFronted` (the switcher
  panel is ordered out after the front request, :364 and :458), then `makeKeyAndRaise`, then
  `restoreOriginSpaceFront`.
- `Window.swift` 592–597: `restoreOriginSpaceFront`: `SLSSpaceSetFrontPSN(origin Space, origin front PSN)`, skipped
  when the origin front app is the target's app.
- No `CGSManagedDisplaySetCurrentSpace`, show/hide-Spaces call, or input-timing logic exists in the provided
  files. Upstream relies on the same front + make-key + raise sequence, plus its superseding and repair
  (`repairIfSuperseded`, 603–615).

Adopted from upstream: the origin-Space repair and the panel ordered out on `onFronted`. Neither is shown to fix
the same-app case, because the repair is skipped when the origin front app is the target's app. They are
adopted because the brief asks to prefer upstream over guesses.

## Task 3: what changed

- **Early round.** For an off-screen target, if no Space move has started by 300 ms (still off screen, visible
  Spaces unchanged), the next round starts at once. A Space move that has started (visible Spaces changed) is
  waited for and never interrupted. The last round waits the full 1.5 s.
- **Re-press joins** (`SwitchRequests`). A press for the window already in flight is not a new switch: its
  completion waits for the same outcome, and it adds one round straight away (at most 4 in total). Nothing is
  cancelled or lost. A press for another window still supersedes.
- **Diagnostics.** Each round line logs `idle=` (seconds since the last input), the mouse location, the active
  Space, each display's current Space and its Spaces, and the display that holds the target's Space. Misses log
  the same `after:`. The next founder session can then confirm or refute the input-recency hypothesis and the
  two-display effect (Space 6 is on the display whose current Space is 7, which may not be the one with the mouse
  or menu bar).

## Tests (seam replays)

- `testCrossSpace_noSpaceMoveStarted_secondRoundGoesEarly`: the logged failure; round 2 at about 300 ms, then lands.
- `testCrossSpace_spaceMoveStarted_noSecondRound`: a normal cross-Space switch is not interrupted.
- `testCrossSpace_neverMoves_givesUpAfterTwoRounds`.
- `testRePressOfTheSameWindow_joinsAsAnExtraRound_bothCompletionsGetTheOutcome`.
- `testNewerSwitchToAnotherWindow_supersedesAPendingOne`.
- Origin repair: only for a known cross-Space target with another front app, never for an unknown Space.
- `onFronted` runs once, also when the switch fails before fronting.
- Pure parsers for the per-display Spaces and the diagnostics line.

## Not proven

Whether the early round actually moves the Space in the founder's session (UAT H30 and H31). If it does not, the
new `idle=` and per-display lines in the log are the evidence for the next step.
