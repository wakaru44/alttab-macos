import XCTest
@testable import AltTab

/// The store seam: events in, ordered windows out, removals reported, safe across threads.
final class WindowStoreTests: XCTestCase {
    private var store: WindowStore!

    override func setUp() {
        super.setUp()
        store = WindowStore(excludedPID: 1)
        store.send(.appLaunched(TreeFacts.app(10, name: "Editor")))
        store.send(.windowCreated(TreeFacts.ax(1, pid: 10)))
        store.send(.windowCreated(TreeFacts.ax(2, pid: 10)))
    }

    func testSend_thenRead() {
        store.send(.focused(TreeFacts.ax(2, pid: 10)))
        XCTAssertEqual(store.orderedWindows().map { $0.windowID }, [2, 1])
        XCTAssertEqual(store.orderedWindows().first?.ownerName, "Editor")
    }

    func testSend_returnsAppToRescan() {
        XCTAssertEqual(store.send(.elementDestroyed(TreeFacts.element(1))), 10)
        XCTAssertNil(store.send(.switchConfirmed(2)))
    }

    func testOnWindowsRemoved_reportsExactlyTheDeadWindows() {
        var reported: [Set<CGWindowID>] = []
        store.onWindowsRemoved = { reported.append($0) }
        store.send(.switchConfirmed(2))
        store.send(.alive([2], sampledAt: EvidenceClock.next()))
        store.send(.appTerminated(10))
        XCTAssertEqual(reported, [[1], [2]], "no call when nothing died")
    }

    func testConcurrentSendsAndReads_keepInvariants() {
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            let id = CGWindowID(100 + index % 20)
            if index % 3 == 0 {
                store.send(.focused(TreeFacts.ax(id, pid: 10)))
            } else if index % 3 == 1 {
                store.send(.alive(Set((1...119).map { CGWindowID($0) }), sampledAt: EvidenceClock.next()))
            } else {
                _ = store.orderedWindows()
            }
        }
        XCTAssertEqual(store.snapshot.violations(), [])
    }
}
