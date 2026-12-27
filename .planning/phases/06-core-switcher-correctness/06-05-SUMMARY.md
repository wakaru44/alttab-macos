---
phase: 06-core-switcher-correctness
plan: 05
subsystem: viewmodel, thumbnails, permissions, window-tracking, build
tags: [codex-review, serialization, generations, cancellation, ax-worker, test-host, makefile]
dependency_graph:
  requires: [06-04]
  provides: [committed-switch-queue, capture-generations, capture-cancellation, shared-capture-limiter,
             accessibility-gate, tracker-ax-worker, test-host-guard, serial-makefile]
key_files:
  created:
    - AltTab/AltTab/AccessibilityGate.swift
    - AltTab/AltTab/AppEnvironment.swift
    - AltTab/AltTabTests/ViewModels/SwitcherViewModelSerializationTests.swift
    - AltTab/AltTabTests/Services/WindowCaptureOverlapTests.swift
    - AltTab/AltTabTests/Services/AccessibilityGateTests.swift (+ PermissionManagerTests)
    - AltTab/AltTabTests/SanityAppEnvironmentTests.swift
    - AltTab/AltTabTests/Mocks/GatedSnapshotter.swift
  modified:
    - AltTab/AltTab/SwitcherViewModel.swift, WindowCapture.swift, WindowSnapshotter.swift, ThumbnailRepository.swift
    - AltTab/AltTab/PermissionManager.swift, AppDelegate.swift, main.swift, Protocols.swift, WindowTracker.swift
    - Makefile
    - tests: WindowTrackerLifecycleTests, ThumbnailRepositoryTests, mocks (AX service, registrar, capture, cache, enumerator), Executors
decisions:
  - "F1 (foreman decision): loads whose Option release already arrived are queued and switched in press order; the newest session waits for them and is ordered by the MRU they updated; only uncommitted loads are superseded; Esc on a waiting session keeps earlier committed switches"
  - "F2: the cache owns a generation; beginGeneration(keeping:) evicts + bumps atomically, store(_:generation:) writes only for the current generation under the same lock; stale captures neither write nor deliver"
  - "F3: WindowCapture keeps and cancels its task (new capture, VM cancel/activate via cancelCapture()); boundedConcurrentMap stops scheduling when cancelled; ScreenCaptureSnapshotter shares one AsyncLimiter(4) across all calls"
  - "F4: AccessibilityGate subscribes before any trust check, fires once, removes its token; PermissionManager posts the grant when already trusted and never starts two timers"
  - "F5: WindowTracker AX IPC (register/unregister, focused window, window ID) on a serial worker; table, run-loop attach/detach and MRU on main with a tracking generation; AX timeout applied on the worker before each registration batch; own PID never observed"
  - "F6: the VM hops to main before checking/mutating on a capture completion; the protocol documents any-thread delivery"
  - "F7: spy NotificationCenter + weak tracker test"
  - "F8: .NOTPARALLEL and one log per xcodebuild target (xcodebuild-<target>.log)"
  - "Hygiene: main.swift installs AppDelegate only when AppEnvironment.isUnitTestHost() is false"
metrics:
  tests: 157 -> 200 (all green, 4 runs)
  coverage: 69.25% -> 68.32% (1346/1970); AppDelegate no longer runs in tests
  make_ci: exit 0; make -j4 ci: exit 0
---

# 06-05 Summary: Codex review fixes

All eight findings were confirmed and fixed. None was rejected.

Evidence that the tests detect the bugs:
- F1 and F6 tests were written first and failed on 1467df8: 7 of the 8 new serialization tests failed. The 8th, `testUncommittedLoad_isStillSupersededByNewActivate`, is a regression guard and passes before and after.
- The other findings could not be run red that way, because their tests use new seams.
- For those, one mutation build re-injected the old behaviour (no task cancel or generation, no limiter or cancellation checks, silent already-trusted return, inline registration without the timeout, deinit without stop, AppDelegate always installed). 16 new tests failed, every finding was hit, and the code was restored byte-for-byte.
