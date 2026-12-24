---
phase: 02-testing-infrastructure
plan: 01
subsystem: testing-infrastructure
tags: [xctest, mocks, test-helpers, test-foundation]
requires: [01-04]
provides:
  - xctest-target
  - protocol-mocks
  - test-fixtures
affects: [02-02, 02-03, 02-04]
tech-stack:
  added: []
  patterns:
    - mock-objects
    - test-fixtures
    - spy-pattern
key-files:
  created:
    - AltTab/AltTabTests/Info.plist
    - AltTab/AltTabTests/SanityTests.swift
    - AltTab/AltTabTests/Mocks/MockAccessibilityService.swift
    - AltTab/AltTabTests/Mocks/MockWindowEnumerator.swift
    - AltTab/AltTabTests/Mocks/MockThumbnailCache.swift
    - AltTab/AltTabTests/Mocks/MockThumbnailCapture.swift
    - AltTab/AltTabTests/Mocks/MockMRUTracker.swift
    - AltTab/AltTabTests/Mocks/MockWindowTracker.swift
    - AltTab/AltTabTests/Helpers/WindowInfoFactory.swift
  modified:
    - AltTab/AltTab.xcodeproj/project.pbxproj
    - AltTab/AltTab.xcodeproj/xcshareddata/xcschemes/AltTab.xcscheme
decisions: []
metrics:
  duration: 3m 23s
  completed: 2026-04-07
---

# Phase 02 Plan 01: Test Infrastructure Foundation Summary

**One-liner:** XCTest target with 6 protocol mocks (AccessibilityProviding, WindowEnumerating, ThumbnailCaching, ThumbnailCapturing, MRUTracking, WindowTrackingService) and WindowInfo test fixture factory

## What Was Delivered

Created complete test infrastructure foundation enabling all downstream testing:

1. **XCTest Target Configuration**
   - Created AltTabTests unit test bundle target
   - Configured as hosted test (TEST_HOST pointing to AltTab.app)
   - Enabled `@testable import AltTab` for internal access
   - Updated AltTab scheme to include test target
   - Verified `make test` runs successfully

2. **Protocol Mock Implementations**
   - **MockAccessibilityService**: Stub/spy for AXUIElement operations with non-hashable element handling
   - **MockWindowEnumerator**: Simple stub returning configurable WindowInfo list
   - **MockThumbnailCache**: In-memory cache mock with clearAll tracking
   - **MockThumbnailCapture**: Async capture mock with call tracking
   - **MockMRUTracker**: Full MRU logic simulation with spy capabilities
   - **MockWindowTracker**: Lifecycle tracking mock (start/stop)

3. **Test Fixture Factory**
   - **WindowInfoFactory.make()**: Configurable single WindowInfo builder
   - **WindowInfoFactory.makeList()**: Batch WindowInfo generator with sequential IDs

## Task Commits

| Task | Description | Commit | Files |
|------|-------------|--------|-------|
| 1 | Create XCTest target with sanity test | 2d2d29d | project.pbxproj, AltTab.xcscheme, Info.plist, SanityTests.swift |
| 2 | Add mock classes and WindowInfoFactory | 86f7967 | project.pbxproj, 6 mocks, WindowInfoFactory.swift |

## Technical Decisions

### Mock Design Patterns

**Decision:** Use manual mocks instead of mocking framework

**Rationale:**
- Project has zero external dependencies
- Manual mocks are lightweight and explicit
- No framework learning curve
- Full control over stub/spy behavior

**Implementation:**
- Stub pattern: Store return values as public properties
- Spy pattern: Record method calls for assertions
- AXUIElement handling: Use CFEqual for comparison (not Hashable)

### Test Fixture Strategy

**Decision:** Enum-based static factory instead of builder pattern

**Rationale:**
- WindowInfo is immutable struct
- Simple use case doesn't warrant builder complexity
- Static factory methods are idiomatic Swift
- Default parameters provide flexibility

**Implementation:**
```swift
WindowInfoFactory.make(windowID: 1, windowTitle: "Test")
WindowInfoFactory.makeList(count: 3)
```

## Architecture Notes

### Mock Conformance

All mocks conform to protocol abstractions from Protocols.swift:
- **AccessibilityProviding**: 8 methods (AXUIElement operations)
- **WindowEnumerating**: 1 method (window list)
- **ThumbnailCaching**: 3 methods (cache operations)
- **ThumbnailCapturing**: 1 method (async capture)
- **MRUTracking**: 3 methods (MRU ordering)
- **WindowTrackingService**: 2 methods (lifecycle)

### AXUIElement Complexity

AXUIElement is not Hashable, requiring special handling:
- Store as array of tuples: `[(AXUIElement, CGWindowID)]`
- Compare using `CFEqual($0.0, element)` in lookups
- Essential for MockAccessibilityService windowID/title mapping

## Verification Results

**Test Execution:**
```
Test Suite 'All tests' passed
Test Case 'testSanity' passed (0.001 seconds)
** TEST SUCCEEDED **
```

**Compilation:**
- All 6 mocks compile without errors
- WindowInfoFactory compiles without errors
- `make test` runs successfully
- `@testable import AltTab` works correctly

## Deviations from Plan

None - plan executed exactly as written.

## Next Phase Readiness

**Ready for:** 02-02 (ViewModel Tests), 02-03 (Service Tests), 02-04 (Integration Tests)

**Blocks:** None

**Provides:**
- Mock implementations for all 6 protocol abstractions
- WindowInfo fixture factory for test data generation
- Compilable XCTest target with working test runner
- Foundation for 60-80% test coverage goal

**Known Limitations:**
- MockAccessibilityService doesn't simulate AXUIElement lifecycle (sufficient for current needs)
- No mock for WindowActivator (concrete class, not protocol - will address if needed in 02-03)

## Files Changed

**Created (9 files):**
- AltTab/AltTabTests/Info.plist
- AltTab/AltTabTests/SanityTests.swift
- AltTab/AltTabTests/Mocks/MockAccessibilityService.swift
- AltTab/AltTabTests/Mocks/MockWindowEnumerator.swift
- AltTab/AltTabTests/Mocks/MockThumbnailCache.swift
- AltTab/AltTabTests/Mocks/MockThumbnailCapture.swift
- AltTab/AltTabTests/Mocks/MockMRUTracker.swift
- AltTab/AltTabTests/Mocks/MockWindowTracker.swift
- AltTab/AltTabTests/Helpers/WindowInfoFactory.swift

**Modified (2 files):**
- AltTab/AltTab.xcodeproj/project.pbxproj (added test target and file references)
- AltTab/AltTab.xcodeproj/xcshareddata/xcschemes/AltTab.xcscheme (added test target to scheme)

## Self-Check: PASSED

All created files verified to exist:
- AltTab/AltTabTests/Info.plist ✓
- AltTab/AltTabTests/SanityTests.swift ✓
- AltTab/AltTabTests/Mocks/MockAccessibilityService.swift ✓
- AltTab/AltTabTests/Mocks/MockWindowEnumerator.swift ✓
- AltTab/AltTabTests/Mocks/MockThumbnailCache.swift ✓
- AltTab/AltTabTests/Mocks/MockThumbnailCapture.swift ✓
- AltTab/AltTabTests/Mocks/MockMRUTracker.swift ✓
- AltTab/AltTabTests/Mocks/MockWindowTracker.swift ✓
- AltTab/AltTabTests/Helpers/WindowInfoFactory.swift ✓

All commits verified to exist:
- 2d2d29d ✓
- 86f7967 ✓
