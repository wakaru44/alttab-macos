---
phase: 06-core-switcher-correctness
plan: 01
subsystem: hotkey, switcher-ui
tags: [state-machine, click-to-switch, mvvm, tests]
dependency_graph:
  requires: []
  provides: [pure-hotkey-fsm, click-to-switch, switcher-controller]
  affects: [HotkeyManager, AppDelegate, SwitcherPanel, SwitcherViewModel]
key_files:
  created:
    - AltTab/AltTab/HotkeyStateMachine.swift
    - AltTab/AltTab/SwitcherController.swift
    - AltTab/AltTabTests/Services/HotkeyStateMachineTests.swift
    - AltTab/AltTabTests/ViewModels/SwitcherControllerTests.swift
    - AltTab/AltTabTests/Views/SwitcherPanelTests.swift
    - AltTab/AltTabTests/Views/ThumbnailViewTests.swift
    - AltTab/AltTabTests/Mocks/MockSwitcherView.swift
  modified:
    - AltTab/AltTab/HotkeyManager.swift
    - AltTab/AltTab/AppDelegate.swift
    - AltTab/AltTab/SwitcherPanel.swift
    - AltTab/AltTab/SwitcherViewModel.swift
    - AltTab/AltTabTests/ViewModels/SwitcherViewModelTests.swift
    - AltTab/AltTab.xcodeproj/project.pbxproj (7 files added, new test group Views)
decisions:
  - "HotkeyStateMachine is a value type: HotkeyInput -> HotkeyOutput(action, swallow); HotkeyManager only maps CGEvents and dispatches"
  - "Click path = closure SwitcherPanel.onSelect -> SwitcherController -> SwitcherViewModel.confirmSelection(at:); the dead .switcherClickedWindow notification is deleted"
  - "After a click the controller calls HotkeyManager.endSession() (.sessionEnded input) so the Option release does not confirm twice"
  - "Q10 handled here because it lives in the machine: Cmd/Ctrl+Option+Tab passes through; Option+Shift+Tab opens with the last window selected (activateReverse)"
  - "SwitcherViewing protocol added because the controller tests need a view double; AppDelegate keeps only composition"
metrics:
  tests: 60 -> 114 (all green)
  coverage: 41.48% -> 60.30% (951/1577)
---

# 06-01 Summary: HotkeyStateMachine + click-to-switch

## What changed
- `HotkeyStateMachine` (new, pure): idle/active, inputs flagsChanged/keyDown/tapDisabled/sessionEnded, actions
  activate/activateReverse/cycleNext/cyclePrevious/confirm/cancel. Behaviour kept from the old inline switch except Q10.
- `HotkeyManager`: event handling is now `input(for:event:)` -> `process(_:)` (machine under the serial queue) -> delegate on main.
  Re-enable polling feeds `.tapDisabled`. New `endSession()`.
- `SwitcherController` (new): binds `SwitcherViewing` <-> `SwitcherViewModel`, implements `HotkeyDelegate`. AppDelegate creates it and keeps a strong reference (HotkeyManager holds its delegate weakly).
- `SwitcherViewModel`: `activate(reverse:)`, `confirmSelection(at:)`.
- `SwitcherPanel`: conforms to `SwitcherViewing`, click calls `onSelect(index)`.

## Evidence
- Criterion 1 (click activates): `SwitcherControllerTests.testClickOnThumbnail_activatesThatWindow`, `testClickOnThumbnail_endsHotkeySession`, `testOptionReleaseAfterClick_doesNotActivateAgain`, `SwitcherPanelTests.testClickOnCell_reportsItsIndex`, `ThumbnailViewTests.testMouseDown_callsOnClicked`, `SwitcherViewModelTests.testConfirmSelection_*`.
- Criterion 5 (FSM extracted, every transition tested): 25 `HotkeyStateMachineTests` cover every idle/active transition plus event mapping (`testInputFor*`, `testModifiersFromFlags_mapsEachFlag`) and manager dispatch (`testManagerProcess_dispatchesActionsToDelegateOnMain`, `testManagerEndSession_preventsConfirmOnOptionRelease`).
- `make test`: 114 tests, 0 failures. `make lint`: 0 violations.

## Deviations
- Q10 (planned for 06-04) done here, since the modifier logic now lives in the machine.
- Not unit-testable: the CGEvent tap install and the real mouse click through AppKit hit-testing; listed in 06-HUMAN-UAT.md.
