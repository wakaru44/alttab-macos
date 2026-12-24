import XCTest
@testable import AltTab

/// Codex F4: the Accessibility grant cannot be missed between two trust checks.
final class AccessibilityGateTests: XCTestCase {
    private var center: NotificationCenter!
    private var trusted = false
    private var scheduled: [() -> Void] = []
    private var fired = 0

    override func setUp() {
        super.setUp()
        center = NotificationCenter()
        trusted = false
        scheduled = []
        fired = 0
    }

    private func makeGate(requester: AccessibilityRequesting) -> AccessibilityGate {
        AccessibilityGate(isTrusted: { [unowned self] in self.trusted }, requester: requester, center: center,
                          schedule: { [unowned self] _, work in self.scheduled.append(work) },
                          onAvailable: { [unowned self] in self.fired += 1 })
    }

    private func makeManager(prompt: @escaping () -> Void = {}) -> PermissionManager {
        PermissionManager(isTrusted: { [unowned self] in self.trusted }, prompt: prompt, center: center,
                          pollInterval: 0.01)
    }

    private func drainMain() {
        let drained = expectation(description: "main")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    func testAlreadyTrusted_firesImmediatelyOnce() {
        trusted = true
        let gate = makeGate(requester: makeManager())
        gate.start()
        gate.start()
        XCTAssertEqual(fired, 1)
        XCTAssertTrue(scheduled.isEmpty)
    }

    /// The reviewer's race: untrusted at the first check, trusted by the time the manager checks.
    func testGrantBetweenChecks_isNotMissed() {
        var prompted = false
        let manager = makeManager(prompt: { prompted = true })
        let gate = makeGate(requester: manager)
        gate.start()                                  // check 1: untrusted -> recheck scheduled
        XCTAssertEqual(fired, 0)

        trusted = true                                // granted after check 1 ...
        scheduled.removeFirst()()                     // ... the recheck sees it
        drainMain()
        XCTAssertEqual(fired, 1)
        XCTAssertFalse(prompted)
    }

    func testGrantJustBeforeManagerCheck_isNotMissed() {
        // Recheck says untrusted, then the grant lands before ensureAccessibility's own check.
        var prompted = false
        let manager = PermissionManager(isTrusted: { true }, prompt: { prompted = true },
                                        center: center, pollInterval: 60)
        let gate = AccessibilityGate(isTrusted: { false }, requester: manager, center: center,
                                     schedule: { [unowned self] _, work in self.scheduled.append(work) },
                                     onAvailable: { [unowned self] in self.fired += 1 })
        gate.start()
        scheduled.removeFirst()()                     // gate untrusted -> manager.ensureAccessibility()
        drainMain()
        XCTAssertEqual(fired, 1, "manager posts the grant it observed; the gate was already subscribed")
        XCTAssertFalse(prompted)
    }

    func testPromptThenPollGrant_fires() {
        var prompted = false
        let gate = makeGate(requester: makeManager(prompt: { prompted = true }))
        gate.start()
        scheduled.removeFirst()()
        XCTAssertTrue(prompted)
        XCTAssertEqual(fired, 0)

        trusted = true
        let granted = expectation(description: "poll grant")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { granted.fulfill() }
        wait(for: [granted], timeout: 2)
        XCTAssertEqual(fired, 1)
    }

    func testFiresOnce_andRemovesObserver() {
        let gate = makeGate(requester: makeManager())
        gate.start()
        center.post(name: .accessibilityGranted, object: nil)
        drainMain()
        center.post(name: .accessibilityGranted, object: nil)
        drainMain()
        XCTAssertEqual(fired, 1)
        XCTAssertTrue(gate.hasFired)
        scheduled.forEach { $0() }                    // a late recheck does nothing
        XCTAssertEqual(fired, 1)
    }
}

final class PermissionManagerTests: XCTestCase {

    func testEnsureAccessibility_alreadyTrusted_postsGrantWithoutPrompt() {
        let center = NotificationCenter()
        var prompted = false
        var posts = 0
        let token = center.addObserver(forName: .accessibilityGranted, object: nil, queue: nil) { _ in posts += 1 }
        defer { center.removeObserver(token) }

        PermissionManager(isTrusted: { true }, prompt: { prompted = true }, center: center).ensureAccessibility()

        XCTAssertEqual(posts, 1)
        XCTAssertFalse(prompted)
    }

    func testEnsureAccessibility_untrusted_promptsAndPostsOnceWhenGranted() {
        let center = NotificationCenter()
        var trusted = false
        var prompts = 0
        var posts = 0
        let token = center.addObserver(forName: .accessibilityGranted, object: nil, queue: nil) { _ in posts += 1 }
        defer { center.removeObserver(token) }
        let manager = PermissionManager(isTrusted: { trusted }, prompt: { prompts += 1 }, center: center,
                                        pollInterval: 0.01)
        manager.ensureAccessibility()
        manager.ensureAccessibility()                 // no second timer
        XCTAssertEqual(prompts, 2)
        XCTAssertEqual(posts, 0)

        trusted = true
        let waited = expectation(description: "poll")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { waited.fulfill() }
        wait(for: [waited], timeout: 2)
        XCTAssertEqual(posts, 1)
    }
}
