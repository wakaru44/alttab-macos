---
phase: 06-core-switcher-correctness
plan: 03
subsystem: accessibility, enumeration, viewmodel
tags: [ax-timeout, off-main, responsiveness]
dependency_graph:
  requires: [06-02]
  provides: [ax-messaging-timeout, off-main-collection, pending-input-replay]
  affects: [AccessibilityService, WindowEnumerationService, Protocols, SwitcherViewModel]
key_files:
  created:
    - AltTab/AltTabTests/Services/AccessibilityServiceTests.swift
    - AltTab/AltTabTests/Helpers/Executors.swift
  modified:
    - AltTab/AltTab/AccessibilityService.swift
    - AltTab/AltTab/WindowEnumerationService.swift
    - AltTab/AltTab/Protocols.swift
    - AltTab/AltTab/SwitcherViewModel.swift
    - AltTab/AltTabTests/Mocks/MockWindowEnumerator.swift
    - AltTab/AltTabTests/ViewModels/SwitcherViewModelTests.swift
    - AltTab/AltTabTests/ViewModels/SwitcherControllerTests.swift
    - AltTab/AltTabTests/Integration/EnumerationPipelineTests.swift
    - AltTab/AltTab.xcodeproj/project.pbxproj (2 files added)
decisions:
  - "Global AX messaging timeout 0.5 s via the system-wide element (plan said 0.25 s; 0.5 s leaves slow-but-alive apps room while still ~12x below the ~6 s default)"
  - "AXUIElementSetMessagingTimeout returns kAXErrorAPIDisabled (-25211) while the app is untrusted (seen in the test host), so it is retried before each app query until it succeeds"
  - "WindowEnumerating split: collectWindows() (background-safe, no MRU) + orderedByMRU(_:) (main); enumerateWindows() kept as a protocol extension"
  - "SwitcherViewModel takes background/main executors; activate() returns immediately, the panel appears when the list arrives"
  - "Input during loading is not lost: cycles are counted, confirm/cancel are recorded and applied when the list arrives (quick Option+Tab release still switches to the previous window, without showing the panel or capturing thumbnails)"
metrics:
  tests: 129 -> 141 (all green); make analyze clean
---

# 06-03 Summary: AX timeout + off-main enumeration

## Evidence (criterion 4)
- Timeout: `AccessibilityServiceTests.testInit_setsGlobalMessagingTimeoutOnSystemWideElement`, `testTimeoutFailsUntilTrusted_isRetriedOnNextQuery_thenNotAgain`, `testDefaultTimeout_isWellBelowAXDefault`, `testQueriesOnUnknownPID_returnEmptyWithoutBlocking`.
- Off the tap path: `SwitcherViewModelTests.testActivate_collectsOffMainThenOrdersOnMain` (real executors: collection off main, MRU ordering on main), `testActivate_doesNotTouchMainUntilListArrives`.
- Input while loading: `testCycleWhileLoading_isApplied`, `testReverseWithCyclesWhileLoading_wraps`, `testConfirmWhileLoading_isReplayedWhenListArrives`, `testCancelWhileLoading_dropsResult`, `testStaleLoad_isIgnored`, `testEmptyList_staysInactive`.
- The tap callback itself only runs `HotkeyStateMachine.handle` and dispatches (06-01).

## Residual risk (UAT)
- WindowActivator (raise/unminimize) and WindowTracker focus queries still run on main; each AX call is now bounded by the 0.5 s timeout rather than ~6 s. A real hung app is a manual check in 06-HUMAN-UAT.md.
- `NSWorkspace.shared.runningApplications` is read from the background queue in collectWindows(); Apple documents NSWorkspace as usable from any thread, but this is worth watching in UAT.
