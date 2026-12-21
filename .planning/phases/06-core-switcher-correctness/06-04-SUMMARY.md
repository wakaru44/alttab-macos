---
phase: 06-core-switcher-correctness
plan: 04
subsystem: window-tracking, ci
tags: [observer-lifecycle, accessibility-grant, coverage]
dependency_graph:
  requires: [06-03]
  provides: [token-based-observers, ax-observer-rearm, ci-green]
  affects: [WindowTracker, Protocols, AppDelegate]
key_files:
  created:
    - AltTab/AltTabTests/Integration/WindowTrackerLifecycleTests.swift
    - AltTab/AltTabTests/Mocks/MockAXObserverRegistrar.swift
  modified:
    - AltTab/AltTab/WindowTracker.swift
    - AltTab/AltTab/Protocols.swift
    - AltTab/AltTab/AppDelegate.swift
    - AltTab/AltTabTests/Mocks/MockWindowTracker.swift
    - AltTab/AltTab.xcodeproj/project.pbxproj (2 files added)
decisions:
  - "Workspace observers are kept as tokens and removed one by one (Q5); startTracking() is idempotent"
  - "AX registration sits behind AXObserverRegistering; an observer is stored only when AXObserverAddNotification succeeded, so failures are retried"
  - "WindowTrackingService.accessibilityGranted() re-arms observers for every running regular app; AppDelegate calls it with hotkeyManager.start() on both grant paths (Q4)"
  - "Activation of an app without an observer also retries registration (apps that just launched often reject AX until ready)"
  - "Tests inject a private NotificationCenter and a PID provider, so they never touch the host app's tracker"
  - "Task 3 (extra view smoke tests for coverage) not needed: coverage already 69.25%"
metrics:
  tests: 141 -> 157 (all green, 4 consecutive runs)
  coverage: 69.25% (1171/1691)
  make_ci: exit 0
---

# 06-04 Summary: tracker lifecycle + CI gate

## Evidence
- Criterion 6, Q5 (observers removed by token): `WindowTrackerLifecycleTests.testStopTracking_removesWorkspaceObservers`, `testStartTrackingTwice_promotesOnce`, `testRestartAfterStop_observesAgain`, `testDeinit_removesObservers`.
- Criterion 6, Q4 (re-armed after the grant): `testFailedRegistration_isRetriedOnAccessibilityGranted`, `testAccessibilityGranted_doesNotDuplicateObservers`, `testAccessibilityGranted_beforeStart_doesNothing`, `testAccessibilityGranted_picksUpAppsLaunchedMeanwhile`, `testActivation_armsMissingObserver`, `testTerminateNotification_unregistersThatApp`, `testTerminate_unregistersObserver`, `testLaunch_regularApp_registers_accessoryApp_doesNot`, `testFocusedWindowCallback_promotesWindow`, `testRegistrationContext_isTheTracker`.
- Criterion 7: `make ci` exit 0 (lint 0 violations, ANALYZE SUCCEEDED, 157 tests 0 failures, coverage 69.25% >= 60%, Release BUILD SUCCEEDED).

## Not unit-tested
- `SystemAXObserverRegistrar` (real AXObserver) and the AppDelegate grant path: UAT.
