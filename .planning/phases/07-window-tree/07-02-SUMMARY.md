---
phase: 07-window-tree
plan: 02
subsystem: window model, tracking
tags: [window-store, ax-observers, tracker-adapter, grooming, liveness]
dependency_graph:
  requires: [07-01]
  provides: [WindowStore, WindowStoring, AppObservers, AXWindowNotification, WindowTracker-as-adapter, refreshLiveness]
key_files:
  created:
    - AltTab/AltTab/AppObservers.swift (AXObserverRegistering + SystemAXObserverRegistrar moved here)
    - AltTab/AltTab/WindowStore.swift
    - AltTab/AltTabTests/Integration/AppObserversTests.swift
    - AltTab/AltTabTests/Integration/WindowTrackerTests.swift
    - AltTab/AltTabTests/Services/WindowStoreTests.swift
  modified:
    - AltTab/AltTab/WindowTracker.swift (rewritten: adapter, 310 -> ~260 lines, no observer table)
    - AltTab/AltTab/WindowTree.swift (Q6 guard: empty .alive / empty-CG scan ignored)
    - AltTab/AltTab/WindowFacts.swift (cgWindows/liveWindowIDs return nil on failure; focusedWindow(of:))
    - AltTab/AltTab/Protocols.swift (WindowTrackingService.refreshLiveness)
    - AltTab/AltTab/AppDelegate.swift (creates WindowStore, tracker feeds it)
    - tests: WindowFactsTests (StubFacts), WindowTreeReconcileTests (Q6), MockWindowTracker
  deleted:
    - AltTab/AltTabTests/Integration/WindowTrackerLifecycleTests.swift (ported to AppObserversTests + WindowTrackerTests)
    - AltTab/AltTabTests/Integration/WindowTrackingIntegrationTests.swift (covered by WindowTrackerTests on a private center)
decisions:
  - "C4: AppObservers owns the observer lifecycle and its races; context pointer is the AppObservers; pid read locally with AXUIElementGetPid"
  - "Registrar adds all six notifications best effort; success when at least one registers"
  - "Tracker = adapter: workspace/AX notification -> WindowEvent; facts resolved on the serial AX worker, sent on main under the tracking generation"
  - "Liveness runs on a utility queue, not the serial AX worker, so a hung app's scan cannot delay it"
  - "Q6 guard in two places: providers return nil on CG failure (tracker sends nothing); the reducer ignores .alive([]) and scans with an empty CG list"
  - "Interim: the switcher still reads WindowEnumerationService + MRUTracker until 07-03; MRU now moves only on confirmed switches. Do not daily-drive a build of this commit alone."
metrics:
  tests: 251 -> 266 (all green)
  lint: 0 violations
---

# 07-02 Summary: store, observers, tracker adapter, grooming

The store is live and fed from every event in 07-CONTEXT §5. The switcher does not read it yet (07-03).

- `AppObservers` holds what used to make the tracker hard to read: the observer table, in-flight registrations,
  the generation, the worker/main hops and the stale discard. Its tests carry every 06-04/06-05 guarantee
  (retry after grant, IPC off main on the real queue, stop/restart races, own PID never observed).
- `WindowTracker` now only translates notifications into events. Its tests are an event table on a private
  NotificationCenter with a real `WindowStore` and scripted facts, plus I12 (stale results dropped).
- Grooming has no timers: full scans on start, grant, Space change, wake and app launch; per-app rescan after a
  destroyed element; `refreshLiveness()` (CG IDs only) for switcher open.
- Q6 tests: `testOtherSpaceWindow_survivesLivenessAndFullScan`, `testEmptyLiveness_changesNothing`,
  `testScanWithEmptyCGList_isIgnored`, `testRefreshLiveness_failedCGCall_changesNothing`,
  `testFailedCGScan_neverWipesTheStore`.
