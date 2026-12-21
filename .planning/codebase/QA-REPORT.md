# Test Suite Review - Issues & Risks in Existing Tests

## 🚨 Critical Issues

### **1. EnumerationPipelineTests.swift:61 - Meaningless Assertion**
```swift
func testFullPipeline_cycleAndConfirm() {
    for _ in 0..<windowCount {
        viewModel.cycleNext()
    }
    // Line 61: This assertion is ALWAYS true - it's a tautology
    XCTAssertEqual(viewModel.selectedIndex, viewModel.selectedIndex % windowCount)
}
```

**Problem:** `selectedIndex % windowCount` always equals `selectedIndex` when `selectedIndex < windowCount` (which is guaranteed by the modulo in `cycleNext`).

**Fix:**
```swift
// Should verify we wrapped back to index 1 (or 0 if only 1 window)
let expectedIndex = windowCount > 1 ? 1 : 0
XCTAssertEqual(viewModel.selectedIndex, expectedIndex)
```

---

### **2. EnumerationPipelineTests.swift:50-53 - Silent Test Skip**
```swift
func testFullPipeline_cycleAndConfirm() {
    viewModel.activate()

    guard !viewModel.windows.isEmpty else {
        // Test PASSES without testing anything!
        return
    }
    // ... actual test logic
}
```

**Problem:** If system has no windows, test passes silently. This creates false confidence - CI might always pass on a headless machine.

**Fix:**
```swift
// Option 1: Fail if no windows
XCTAssertFalse(viewModel.windows.isEmpty, "Test requires at least one window")

// Option 2: Use mocks instead of real system
let mockEnumerator = MockWindowEnumerator()
mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 3)
```

---

### **3. WindowEnumerationServiceTests.swift:18-27 - Tests Real System, Not Code**
```swift
func testEnumerateWindows_excludesSelf() {
    let windows = service.enumerateWindows()
    XCTAssertTrue(windows.allSatisfy { $0.ownerName != "AltTab" })
}

func testEnumerateWindows_excludesSelfPID() {
    let selfPID = ProcessInfo.processInfo.processIdentifier
    let windows = service.enumerateWindows()
    XCTAssertTrue(windows.allSatisfy { $0.ownerPID != selfPID })
}
```

**Problem:** These tests call the REAL `CGWindowListCopyWindowInfo`. They're testing:
- Whether your test runner has windows open
- Whether macOS excludes AltTab windows
- NOT whether your filtering logic works

**Proof:** Look at the production code (WindowEnumerationService.swift:59):
```swift
windows.removeAll { $0.ownerName == "AltTab" || $0.ownerPID == selfPID }
```

If you commented out this line, **the tests might still pass** if AltTab has no windows open.

**Fix:** Inject mock data that includes AltTab windows, then verify they're filtered:
```swift
func testEnumerateWindows_excludesSelfByName() {
    // Setup mock to return windows including "AltTab"
    mockAccessibility.stubbedAXWindows[999] = [/* mock AltTab window */]

    let windows = service.enumerateWindows()
    XCTAssertFalse(windows.contains(where: { $0.ownerName == "AltTab" }))
}
```

---

### **4. WindowEnumerationServiceTests.swift:31-40 - Non-Deterministic Test**
```swift
func testEnumerateWindows_visibleBeforeMinimized() {
    let windows = service.enumerateWindows()
    if let firstMinimized = windows.firstIndex(where: { $0.isMinimized }),
       let lastVisible = windows.lastIndex(where: { !$0.isMinimized }) {
        XCTAssertTrue(lastVisible < firstMinimized)
    }
    // If no minimized or no visible, sorting is trivially correct
}
```

**Problems:**
1. **Depends on system state** - if user has no minimized windows, test passes without testing sorting logic
2. **Silent success** - comment admits "trivially correct" means "we didn't test anything"
3. **Can't reproduce failures** - if it fails on CI, you can't reproduce locally

**Better approach:**
```swift
func testEnumerateWindows_visibleBeforeMinimized() {
    // Create mock windows with known minimized state
    let visible1 = WindowInfoFactory.make(windowID: 1, isMinimized: false)
    let minimized = WindowInfoFactory.make(windowID: 2, isMinimized: true)
    let visible2 = WindowInfoFactory.make(windowID: 3, isMinimized: false)

    mockEnumerator.stubbedWindows = [minimized, visible1, visible2]

    let sorted = service.enumerateWindows()

    // All visible should come before all minimized
    let visibleIndices = sorted.enumerated().filter { !$0.element.isMinimized }.map { $0.offset }
    let minimizedIndices = sorted.enumerated().filter { $0.element.isMinimized }.map { $0.offset }

    XCTAssertTrue(visibleIndices.allSatisfy { v in
        minimizedIndices.allSatisfy { m in v < m }
    })
}
```

---

### **5. WindowTrackingIntegrationTests.swift:46-75 - Test That Admits It Doesn't Test**

```swift
func testHandleFocusedWindowChanged_promotesMRU() {
    // WindowTracker.handleFocusedWindowChanged is fileprivate, so we test
    // the public interface indirectly...
    //
    // Since handleFocusedWindowChanged is fileprivate, we test via NSWorkspace
    // notification simulation instead.

    tracker.startTracking()

    // ... setup code ...

    // For a true unit test of the callback path, we'd need to make
    // handleFocusedWindowChanged internal
}
```

**Problem:** The comment literally says "we can't test this." The test then does some setup but **never verifies the MRU tracker was called**.

**What it actually tests:** That `startTracking()` doesn't crash.

**Risk:** The core integration (`focusChanged` → `MRU.promote`) is completely untested. Production code could have this broken:
```swift
// BUG: Never calls mruTracker.promoteToFront!
fileprivate func handleFocusedWindowChanged(_ element: AXUIElement) {
    guard let windowID = accessibilityService.windowID(for: element) else { return }
    // Missing: mruTracker.promoteToFront(windowID: windowID)
}
```

And the test would still pass.

**Fix:** Make the method `internal` and test it directly, or add an integration test that verifies MRU state changes.

---

### **6. WindowTrackingIntegrationTests.swift:79-90 - Misleading Test Name**

```swift
func testStartTracking_observesWorkspaceNotifications() {
    tracker.startTracking()

    // Verify the tracker survives app launch/terminate notifications
    NotificationCenter.default.post(
        name: NSWorkspace.didTerminateApplicationNotification,
        object: NSWorkspace.shared,
        userInfo: nil  // ⚠️ Real notifications have userInfo
    )
    // No crash = notification handler exists and handles nil gracefully
}
```

**Problems:**
1. **Name says "observes"** but only tests "doesn't crash with nil userInfo"
2. **Doesn't verify observation** - never checks that the handler was called
3. **Wrong notification center** - uses `NotificationCenter.default` but NSWorkspace uses its own `.notificationCenter`

Look at line 85:
```swift
NotificationCenter.default.post(...)
```

But real workspace notifications come from:
```swift
NSWorkspace.shared.notificationCenter
```

**The test is posting to the WRONG notification center!**

**Fix:**
```swift
func testStartTracking_handlesNilUserInfo_doesNotCrash() {  // Honest name
    tracker.startTracking()

    NSWorkspace.shared.notificationCenter.post(  // Correct center
        name: NSWorkspace.didTerminateApplicationNotification,
        object: NSWorkspace.shared,
        userInfo: nil
    )
}
```

---

## ⚠️ Medium Severity Issues

### **7. ThumbnailRepositoryTests.swift:32-40 - Untestable Assertion**

```swift
func testStore_overwritesExisting() {
    let img1 = NSImage(size: NSSize(width: 10, height: 10))
    let img2 = NSImage(size: NSSize(width: 20, height: 20))
    repo.store(thumbnail: img1, for: 1)
    repo.store(thumbnail: img2, for: 1)
    let retrieved = repo.thumbnail(for: 1)
    XCTAssertNotNil(retrieved)
    // NSCache may evict, so just verify we get something back
}
```

**Problem:** The comment admits this doesn't test overwriting - it just tests "something exists." NSCache could:
- Return `img1` (overwrite didn't work)
- Return `img2` (overwrite worked)
- Return `nil` (evicted both)

All three outcomes pass the test.

**Risk:** Overwrite logic could be broken and you wouldn't know.

**Fix:** Either mock NSCache or use a dictionary for testing:
```swift
// In production code, add initializer:
init(cache: NSCache<NSNumber, NSImage> = NSCache()) {
    self.cache = cache
}

// In test:
func testStore_overwritesExisting() {
    let mockCache = NSCache<NSNumber, NSImage>()
    mockCache.countLimit = 100  // Prevent eviction
    let repo = ThumbnailRepository(cache: mockCache)

    let img1 = NSImage(size: NSSize(width: 10, height: 10))
    let img2 = NSImage(size: NSSize(width: 20, height: 20))

    repo.store(thumbnail: img1, for: 1)
    repo.store(thumbnail: img2, for: 1)

    let retrieved = repo.thumbnail(for: 1)
    XCTAssertEqual(retrieved?.size.width, 20)  // Verify it's img2
}
```

---

### **8. SwitcherViewModelTests.swift:66-70 - Async Race Condition Ignored**

```swift
func testActivate_capturesThumbnails() {
    mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
    viewModel.activate()
    XCTAssertEqual(mockCapture.captureCallCount, 1)
}
```

**Problem:** The production code (SwitcherViewModel.swift:42-46) has an async callback:
```swift
thumbnailCapture.captureThumbnails(for: windows) { [weak self] updated in
    guard let self = self, self.isActive else { return }
    self.windows = updated
    DispatchQueue.main.async { self.onUpdate?() }
}
```

**The test doesn't wait for this!** It only verifies the capture was *started*, not that:
- The callback updates `windows`
- The guard clause works correctly
- `onUpdate` is called on main thread

**Risk:** If you break the callback (e.g., forget `self.isActive` check), the test still passes.

**Fix:** Either verify callback behavior or rename test:
```swift
// Option 1: Rename to be honest
func testActivate_startsThumbnailCapture() {
    // Current test is fine if renamed
}

// Option 2: Actually test the callback
func testActivate_thumbnailCallback_updatesWindows() {
    mockEnumerator.stubbedWindows = WindowInfoFactory.makeList(count: 2)
    viewModel.activate()

    let updatedWindows = WindowInfoFactory.makeList(count: 2)
    // Assume MockThumbnailCapture exposes a way to trigger callback
    mockCapture.triggerCallback(with: updatedWindows)

    XCTAssertEqual(viewModel.windows.count, 2)
}
```

---

### **9. WindowActivatorTests.swift:19-50 - Only Tests Mocks, Not Logic**

All three tests follow this pattern:
```swift
func testActivate_callsRaiseWindow() {
    activator.activate(window: window)
    XCTAssertTrue(mockAccessibility.raiseWindowCalled)
}
```

**Problem:** These only verify *that a method was called*, not:
- **Correct order** - should unminimize BEFORE raising
- **Error handling** - what if AXUIElement not found?
- **Correct element** - did it pass the right window?

**Example Risk:** This buggy code would pass all tests:
```swift
func activate(window: WindowInfo) {
    // BUG: Wrong PID!
    let wrongPID: pid_t = 999
    let windows = accessibilityService.axWindows(for: wrongPID)

    // BUG: Just grab first window, wrong one!
    if let axWindow = windows.first {
        accessibilityService.raiseWindow(axWindow)
    }
}
```

**Fix:** Verify the correct element is used:
```swift
func testActivate_raisesCorrectWindow() {
    let window = WindowInfoFactory.make(windowID: 1, ownerPID: validPID)
    let axElement = AXUIElementCreateApplication(validPID)

    mockAccessibility.stubbedAXWindows[validPID] = [axElement]
    mockAccessibility.stubWindowID(1, for: axElement)

    activator.activate(window: window)

    // Verify the CORRECT element was raised
    XCTAssertEqual(mockAccessibility.raiseWindowCalls.count, 1)
    XCTAssertTrue(CFEqual(mockAccessibility.raiseWindowCalls[0], axElement))
}
```

---

### **10. MRUTrackerTests.swift:73-79 - Tests Wrong Behavior**

```swift
func testOrderedIDs_reflectsPromotionOrder() {
    let ids: [CGWindowID] = [99991, 99992, 99993]
    for id in ids { tracker.promoteToFront(windowID: id) }
    // Last promoted should be first
    let ordered = tracker.orderedIDs()
    XCTAssertEqual(ordered.first, 99993)
}
```

**Problem:** This test verifies expected behavior, but **ignores the `init()` side effect**.

Looking at MRUTracker.swift:7-9:
```swift
init() {
    seedFromStackingOrder()  // Populates mruOrder with system windows!
}
```

**The test is non-deterministic** because:
1. `init()` adds system windows to `mruOrder`
2. Test then adds three more windows
3. Final order depends on how many system windows exist

**Proof:** If your system has 100 windows, `ordered.first` might not be `99993` - it might be window ID from your actual system.

**Fix:**
```swift
func testPromoteToFront_lastPromotedIsFirst() {
    // Start with fresh tracker
    let tracker = MRUTracker()

    // Clear any seeded data (or better: inject empty seed)
    tracker.prune(validIDs: [])

    let ids: [CGWindowID] = [99991, 99992, 99993]
    for id in ids { tracker.promoteToFront(windowID: id) }

    XCTAssertEqual(tracker.orderedIDs(), [99993, 99992, 99991])
}
```

---

## 📋 Summary of Issues

| Test File | Issue | Severity | Impact |
|-----------|-------|----------|--------|
| EnumerationPipelineTests:61 | Tautological assertion | 🚨 Critical | Test can never fail |
| EnumerationPipelineTests:50 | Silent skip | 🚨 Critical | False positive in CI |
| WindowEnumerationServiceTests:18-27 | Tests system, not code | 🚨 Critical | Can pass with broken code |
| WindowTrackingIntegrationTests:46 | Admits it doesn't test | 🚨 Critical | Core path untested |
| WindowTrackingIntegrationTests:85 | Wrong notification center | 🚨 Critical | Not testing real path |
| ThumbnailRepositoryTests:38 | Untestable assertion | ⚠️ Medium | Can't catch overwrite bugs |
| SwitcherViewModelTests:66 | Ignores async callback | ⚠️ Medium | Race conditions untested |
| WindowActivatorTests:all | Only tests mocks | ⚠️ Medium | Order/logic untested |
| MRUTrackerTests:73 | Non-deterministic | ⚠️ Medium | Flaky on different machines |

---

## 🔧 Recommended Fixes (Priority Order)

1. **Fix EnumerationPipelineTests:61** - Change to meaningful assertion
2. **Fix WindowTrackingIntegrationTests:85** - Use correct NotificationCenter
3. **Fix EnumerationPipelineTests:50** - Fail or use mocks
4. **Refactor WindowEnumerationServiceTests** - Use mocks instead of real system
5. **Fix/remove WindowTrackingIntegrationTests:46** - Either test it properly or delete it
6. **Fix MRUTrackerTests** - Inject seed data or clear before tests
7. **Enhance WindowActivatorTests** - Verify element identity and order
8. **Enhance ThumbnailRepositoryTests** - Mock NSCache or make deterministic
