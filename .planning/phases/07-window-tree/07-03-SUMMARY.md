---
phase: 07-window-tree
plan: 03
subsystem: switcher, activation, thumbnails
tags: [sync-switcher, switch-outcome, thumbnail-module, legacy-deletion]
dependency_graph:
  requires: [07-02]
  provides: [WindowSwitcher, SwitchOutcome, WindowControlling, SystemWindowControl, placement-based capture]
key_files:
  created:
    - AltTab/AltTab/WindowSwitcher.swift
    - AltTab/AltTabTests/Services/WindowSwitcherTests.swift
    - AltTab/AltTabTests/Mocks/WindowSwitchDoubles.swift (RecordingWindowControl, MockWindowSwitcher, WindowStore.seeded)
  modified:
    - AltTab/AltTab/SwitcherViewModel.swift (231 -> ~140 lines; no load queue)
    - AltTab/AltTab/WindowCapture.swift (cache folded in; forget; current-Space capture only)
    - AltTab/AltTab/AppDelegate.swift, Protocols.swift, AccessibilityService.swift (read-only AX), WindowModel.swift
    - tests: SwitcherViewModelTests (rewritten), SwitcherControllerTests, WindowCaptureTests, WindowCaptureOverlapTests,
      MockAccessibilityService, MockThumbnailCapture, Executors, WindowInfoFactory
  deleted:
    - AltTab/AltTab/MRUTracker.swift, WindowEnumerationService.swift, WindowActivator.swift, ThumbnailRepository.swift
    - protocols MRUTracking, WindowEnumerating, ThumbnailCaching; AX write methods of AccessibilityProviding
    - tests MRUTrackerTests, WindowEnumerationServiceTests, WindowActivatorTests, ThumbnailRepositoryTests,
      SwitcherViewModelSerializationTests, EnumerationPipelineTests; mocks MockMRUTracker, MockWindowEnumerator,
      MockThumbnailCache
decisions:
  - "C2: activate() reads store.orderedWindows() synchronously; onOpen triggers the tracker's CG liveness pass (applies to the next open)"
  - "C3: raise before activate so macOS switches to the window's Space; .switched only when raise and activation succeed; .appOnly when no element or raise refused; store records focus only for .switched"
  - "Phase-1 title / first-window fallbacks dropped: activating the app alone (.appOnly) already fronts its front window"
  - "C5: cache private to WindowCapture; generation check + dead-window set under one lock, so neither a stale capture nor the current one rewrites a window the store reported dead"
  - "Q8: only .onCurrentSpace windows go to ScreenCaptureKit; every placement gets its cached image if any"
metrics:
  tests: 266 -> 224 (all green); ~80 legacy tests deleted with their modules, 40 added
  coverage: 71.17% (1585/2227), minimum 60%
  analyze: succeeded; lint: 0 violations
---

# 07-03 Summary: consumers on the store, legacy path deleted

Criterion 1 holds in code: the only window list is the store, read under a lock with no IPC when the hotkey opens
the switcher. Nothing scans CGWindowList or AX on that path (the liveness pass runs on a utility queue after the
list is shown). The switcher lost its loading state and both queues; quick taps now confirm a list that already
exists (`testQuickTap_switchesToPreviousWindow`, `testTwoQuickTaps_goThereAndBack`).

The switch is one module with an outcome (`WindowSwitcherTests`: current Space, other Space, minimized, hidden,
hidden + minimized, candidate lookup, no element, raise refused, app gone, activation refused, unminimize refused).
Recency stays true when a switch fails (`testConfirm_appOnlyOutcome_doesNotRecordFocus`).

Not verifiable here (needs the founder's session, 07-HUMAN-UAT in 07-04): Space switching on activation, hidden-app
listing via AX, candidate junk rate.
