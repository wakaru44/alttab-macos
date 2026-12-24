---
phase: 02-testing-infrastructure
plan: 04
subsystem: testing-infrastructure
tags: [integration-tests, coverage, makefile, window-tracking, enumeration-pipeline]
requires: [02-02, 02-03]
provides:
  - integration-tests
  - coverage-reporting
  - end-to-end-verification
affects: []
tech-stack:
  added: []
  patterns:
    - integration-testing
    - cross-service-testing
    - coverage-collection
key-files:
  created:
    - AltTab/AltTabTests/Integration/WindowTrackingIntegrationTests.swift
    - AltTab/AltTabTests/Integration/EnumerationPipelineTests.swift
  modified:
    - AltTab/AltTab.xcodeproj/project.pbxproj
    - Makefile
decisions: []
metrics:
  duration: 5m 3s
  completed: 2026-04-07
---

# Phase 02 Plan 04: Integration Tests and Coverage Reporting Summary

**One-liner:** Integration tests for observer lifecycle (5 tests), enumeration pipeline (3 tests), and Makefile coverage support via -enableCodeCoverage YES

## What Was Delivered

Created integration tests verifying cross-service interactions and enabled code coverage collection:

1. **WindowTrackingIntegrationTests.swift (5 tests)**
   - **Observer lifecycle**: startTracking/stopTracking don't crash, multiple stop calls handled
   - **NSWorkspace notifications**: Handles app activation/termination notifications gracefully
   - **Cross-service wiring**: Tests WindowTracker with mocked AccessibilityProviding and MRUTracking
   - Verifies observer installation for running apps and notification cleanup

2. **EnumerationPipelineTests.swift (3 tests)**
   - **Full pipeline (real system)**: enumerate → sort → present via ViewModel with real CGWindowList
   - **Cycle and confirm**: Tests full window cycling and activation flow
   - **Mocked pipeline**: Tests sort order with fully mocked services (3 windows, selected index validation)
   - Verifies no self-windows in enumeration results

3. **Makefile Coverage Support**
   - Updated `test` target: Added `-enableCodeCoverage YES` flag
   - Added `test-coverage` target: Reports coverage data location
   - Coverage data collected in .xcresult bundles in DerivedData
   - Viewable via: `xcrun xccov view --report <path>.xcresult`

## Task Commits

| Task | Description | Commit | Files |
|------|-------------|--------|-------|
| 1 | Integration tests for observer lifecycle and pipeline | 2273e9a | WindowTrackingIntegrationTests.swift, EnumerationPipelineTests.swift, project.pbxproj |
| 2 | Makefile coverage reporting support | a715327 | Makefile |

## Technical Decisions

### Integration Test Strategy

**Decision:** Test real services with mocked dependencies rather than mocking everything

**Rationale:**
- WindowTracker needs real NSWorkspace.shared for notification observation
- WindowEnumerationService needs real CGWindowListCopyWindowInfo for enumeration
- Integration tests verify actual system behavior, not just mocked interactions
- Mocks used only for dependencies (AccessibilityProviding, MRUTracking, ThumbnailCapturing)

**Implementation:**
```swift
// Real service with mocked dependencies
let mockAccessibility = MockAccessibilityService()
let mockMRU = MockMRUTracker()
let tracker = WindowTracker(
    accessibilityService: mockAccessibility,
    mruTracker: mockMRU
)
tracker.startTracking() // Real NSWorkspace observers installed
```

### Observer Lifecycle Testing

**Decision:** Test lifecycle methods (start/stop) rather than internal callback behavior

**Rationale:**
- `handleFocusedWindowChanged` is fileprivate (not directly testable)
- C callback `windowTrackerAXCallback` requires AXObserver infrastructure
- Testing start/stop lifecycle verifies:
  - No crashes on observer installation/removal
  - Graceful handling of nil notifications
  - Multiple stop calls don't crash
- Sufficient for integration testing without exposing internals

### Coverage Collection Approach

**Decision:** Enable coverage on all test runs via -enableCodeCoverage YES

**Rationale:**
- No performance penalty for unit/integration tests (small codebase)
- Coverage always available for analysis
- .xcresult bundles contain full coverage data
- Separate test-coverage target provides report guidance

**Alternative considered:** Only enable coverage on explicit test-coverage target (rejected - no benefit to disabling)

## Architecture Notes

### Integration Test Coverage

**WindowTrackingIntegrationTests (5 tests):**
- Observer lifecycle: start/stop without crash
- Multiple stop calls: cleanup idempotency
- NSWorkspace notifications: graceful nil userInfo handling
- Cross-service integration: AccessibilityProviding → MRUTracking data flow

**EnumerationPipelineTests (3 tests):**
- Real system enumeration: CGWindowList → WindowInfo array
- Full ViewModel pipeline: enumerate → sort → cycle → confirm
- Mocked pipeline: Controlled window list → sorted results → index validation
- Self-exclusion verification: No "AltTab" windows in results

### Test Organization

```
AltTabTests/
├── Integration/
│   ├── WindowTrackingIntegrationTests.swift    (5 tests)
│   └── EnumerationPipelineTests.swift          (3 tests)
├── ViewModels/
│   └── SwitcherViewModelTests.swift            (19 tests)
├── Services/
│   ├── MRUTrackerTests.swift                   (7 tests)
│   ├── WindowEnumerationServiceTests.swift     (7 tests)
│   ├── ThumbnailRepositoryTests.swift          (4 tests)
│   └── WindowActivatorTests.swift              (3 tests)
├── Mocks/                                       (6 mocks)
├── Helpers/                                     (1 factory)
└── SanityTests.swift                            (1 test)
```

**Total test count: 49 tests** (8 integration + 41 unit)

## Verification Results

**Test Execution:**
```
Test Suite 'EnumerationPipelineTests' passed (3 tests)
Test Suite 'WindowTrackingIntegrationTests' passed (5 tests)
Test Suite 'All tests' passed at 2026-04-07 21:05:13.009
** TEST SUCCEEDED **
```

**All Tests Passing:**
- EnumerationPipelineTests: 3/3 ✓
- WindowTrackingIntegrationTests: 5/5 ✓
- SwitcherViewModelTests: 19/19 ✓
- MRUTrackerTests: 7/7 ✓
- WindowEnumerationServiceTests: 7/7 ✓
- ThumbnailRepositoryTests: 4/4 ✓
- WindowActivatorTests: 3/3 ✓
- SanityTests: 1/1 ✓
- **Total: 49/49 tests passing**

**Coverage Collection:**
```
Test session results, code coverage, and logs:
  ~/Library/Developer/Xcode/DerivedData/AltTab-*/Logs/Test/*.xcresult
```

Coverage data successfully collected in .xcresult bundles.

## Deviations from Plan

None - plan executed exactly as written.

## Next Phase Readiness

**Ready for:** Phase 03 (Documentation) or Phase 04 (Quality Assurance)

**Blocks:** None

**Provides:**
- Complete integration test coverage for critical paths
- Observer lifecycle verification
- End-to-end pipeline verification
- Code coverage collection infrastructure
- 49 total tests across unit and integration suites

**Test Coverage Achievement:**
- 8 integration tests (cross-service interactions)
- 41 unit tests (isolated service/viewmodel behavior)
- Coverage data collected via xcodebuild -enableCodeCoverage YES
- Phase 02 complete: TEST-01 through TEST-10 all addressed

## Files Changed

**Created (2 files):**
- AltTab/AltTabTests/Integration/WindowTrackingIntegrationTests.swift
- AltTab/AltTabTests/Integration/EnumerationPipelineTests.swift

**Modified (2 files):**
- AltTab/AltTab.xcodeproj/project.pbxproj (added Integration group and test file references)
- Makefile (added -enableCodeCoverage YES and test-coverage target)

## Self-Check: PASSED

All created files verified to exist:
- AltTab/AltTabTests/Integration/WindowTrackingIntegrationTests.swift ✓
- AltTab/AltTabTests/Integration/EnumerationPipelineTests.swift ✓

All commits verified to exist:
- 2273e9a ✓
- a715327 ✓
