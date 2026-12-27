---
phase: 06-core-switcher-correctness
plan: 02
subsystem: thumbnails, viewmodel
tags: [session-token, cache-eviction, screencapturekit, concurrency]
dependency_graph:
  requires: [06-01]
  provides: [session-token, fresh-thumbnails, cache-eviction, snapshotter-seam]
  affects: [SwitcherViewModel, WindowCapture, ThumbnailRepository, Protocols]
key_files:
  created:
    - AltTab/AltTab/WindowSnapshotter.swift
    - AltTab/AltTabTests/Services/WindowCaptureTests.swift
    - AltTab/AltTabTests/Services/WindowSnapshotterTests.swift
    - AltTab/AltTabTests/Mocks/MockWindowSnapshotter.swift
  modified:
    - AltTab/AltTab/SwitcherViewModel.swift
    - AltTab/AltTab/WindowCapture.swift
    - AltTab/AltTab/ThumbnailRepository.swift
    - AltTab/AltTab/Protocols.swift
    - AltTab/AltTabTests/Mocks/MockThumbnailCache.swift
    - AltTab/AltTabTests/Mocks/MockThumbnailCapture.swift
    - AltTab/AltTabTests/Services/ThumbnailRepositoryTests.swift
    - AltTab/AltTabTests/ViewModels/SwitcherViewModelTests.swift
    - AltTab/AltTab.xcodeproj/project.pbxproj (4 files added)
decisions:
  - "SwitcherViewModel.sessionID increments per activate(); a capture completion applies only if its session is current and active"
  - "WindowCapture never skips a visible window because it is cached: cache = instant first paint, capture = truth"
  - "ThumbnailCaching.removeAll(except:) evicts closed windows on every open; ThumbnailRepository tracks keys under NSLock because NSCache cannot enumerate"
  - "ScreenCaptureKit lives in ScreenCaptureSnapshotter behind WindowSnapshotting: one SCShareableContent fetch per open, TaskGroup capped at 4, uniqueIndex keeps the first duplicate (Q9)"
  - "Async delivery goes through an injectable `deliver` (main queue by default)"
metrics:
  tests: 114 -> 129 (all green)
---

# 06-02 Summary: session token + fresh thumbnails

## Evidence
- Criterion 2 (older session never changes the current one): `SwitcherViewModelTests.testStaleCompletionFromPreviousSession_isIgnored`, `testCompletionFromCurrentSession_isApplied`, `testEachActivate_startsNewSession`, plus the existing `testActivate_thumbnailCompletionAfterCancel_isIgnored`.
- Criterion 3 (refresh on every open, closed windows evicted): `WindowCaptureTests.testCachedThumbnailDeliveredFirst_thenReplacedByFreshCapture`, `testCachedWindow_isStillRecaptured`, `testClosedWindows_areEvictedFromCache`, `testMinimizedWindows_areNotCaptured`, `testFailedCapture_keepsCachedImage`, `testAsyncDelivery_happensOnMainThread`; `ThumbnailRepositoryTests.testRemoveAllExcept_evictsOthers`.
- P3/Q9: `WindowSnapshotterTests.testBoundedConcurrentMap_neverExceedsLimit_andKeepsOrder`, `testBoundedConcurrentMap_emptyAndZeroLimit`, `testUniqueIndex_duplicateIDs_keepFirstWithoutTrapping`.
- `make test` 129/0 failures; `make lint` 0 violations.

## Not covered by unit tests
- `ScreenCaptureSnapshotter.snapshots` / `capture` call real ScreenCaptureKit (needs Screen Recording). Listed in 06-HUMAN-UAT.md.
