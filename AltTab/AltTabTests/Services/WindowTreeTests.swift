import XCTest
@testable import AltTab

/// Event-sequence tests of the window tree (07-CONTEXT §10). Invariants I1-I3 are checked after every step.
final class WindowTreeTests: XCTestCase {
    private var tree: WindowTree!
    private let selfPID: pid_t = 1

    override func setUp() {
        super.setUp()
        tree = WindowTree(excludedPID: selfPID)
    }

    /// Applies one event and asserts the structural invariants still hold.
    private func step(_ event: (inout WindowTree) -> Void, file: StaticString = #filePath, line: UInt = #line) {
        event(&tree)
        XCTAssertEqual(tree.violations(), [], file: file, line: line)
    }

    private var order: [CGWindowID] { tree.recency }

    // MARK: I1/I2 tree and recency hold the same windows

    func testUpsert_addsToTreeAndRecency() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(100, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(101, pid: 10))) }
        XCTAssertEqual(order, [100, 101], "new windows go to the back")
        XCTAssertEqual(tree.children(of: 10), [100, 101])
    }

    func testUpsert_existingWindow_updatesAttributesKeepsPosition() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(100, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(101, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(100, pid: 10, title: "Renamed", minimized: true))) }
        XCTAssertEqual(order, [100, 101])
        XCTAssertEqual(tree.windows[100]?.title, "Renamed")
        XCTAssertEqual(tree.placement(of: 100), .minimized)
    }

    func testUpsert_unknownApp_isIgnored() {
        step { $0.apply(.windowCreated(TreeFacts.ax(100, pid: 10))) }
        XCTAssertTrue(tree.windows.isEmpty)
    }

    func testUpsert_idOwnedByAnotherApp_isIgnored() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.appLaunched(TreeFacts.app(20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(100, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(100, pid: 20, title: "confused"))) }
        XCTAssertEqual(tree.windows[100]?.pid, 10)
        XCTAssertEqual(tree.windows[100]?.title, "W100")
    }

    // MARK: I3 AltTab never tracked

    func testExcludedPID_neverEntersTree() {
        step { $0.apply(.appLaunched(TreeFacts.app(selfPID))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(5, pid: selfPID))) }
        step { $0.apply(.scanned(TreeFacts.scan([AppScan(app: TreeFacts.app(selfPID), axWindows: [TreeFacts.ax(5, pid: selfPID)])],
                                       cg: [TreeFacts.cg(5, pid: selfPID)]))) }
        XCTAssertNil(tree.apps[selfPID])
        XCTAssertTrue(tree.windows.isEmpty)
    }

    // MARK: I4/I5 focus ordering

    func testFocus_movesWindowToFront() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        for id: CGWindowID in [1, 2, 3] { step { $0.apply(.windowCreated(TreeFacts.ax(id, pid: 10))) } }
        step { $0.apply(.switchConfirmed(3)) }
        XCTAssertEqual(order, [3, 1, 2])
    }

    func testFocus_withinOneApp_reordersThatAppsWindows() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.appLaunched(TreeFacts.app(20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 20))) }
        step { $0.apply(.switchConfirmed(2)) }   // window 2 of app 10
        step { $0.apply(.switchConfirmed(1)) }   // Cmd+` to window 1 of the same app
        XCTAssertEqual(order, [1, 2, 3])
        XCTAssertEqual(tree.children(of: 10), [1, 2])
        step { $0.apply(.switchConfirmed(2)) }
        XCTAssertEqual(tree.children(of: 10), [2, 1], "the same-app focus change counts")
    }

    func testFocus_acrossApps_interleaves() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.appLaunched(TreeFacts.app(20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 10))) }
        step { $0.apply(.switchConfirmed(1)) }
        step { $0.apply(.switchConfirmed(2)) }
        step { $0.apply(.switchConfirmed(3)) }
        XCTAssertEqual(order, [3, 2, 1], "per-window recency, not per-app")
    }

    func testFocus_unknownWindow_isIgnored() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.switchConfirmed(99)) }
        XCTAssertEqual(order, [1])
    }

    func testUpsertThenFocus_newWindowGoesToFront() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 10))) }
        step { $0.apply(.switchConfirmed(2)) }
        XCTAssertEqual(order.first, 2)
    }

    // MARK: I6 app removal

    func testRemoveApp_removesAllItsWindows() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.appLaunched(TreeFacts.app(20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 10))) }
        step { $0.apply(.appTerminated(10)) }
        XCTAssertEqual(order, [2])
        XCTAssertNil(tree.apps[10])
    }

    func testRemoveApp_thenLateFact_doesNotResurrect() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.appTerminated(10)) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }   // a worker result that raced the terminate
        step { $0.apply(.switchConfirmed(1)) }
        XCTAssertTrue(tree.windows.isEmpty)
    }

    // MARK: I9 hide / unhide

    func testHideUnhide_keepsWindows() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 10))) }
        step { $0.apply(.appHidden(10, true)) }
        XCTAssertEqual(order, [1, 2])
        XCTAssertEqual(tree.apps[10]?.isHidden, true)
        XCTAssertTrue(tree.orderedWindows().allSatisfy { $0.placement == .appHidden })
        step { $0.apply(.appHidden(10, false)) }
        XCTAssertEqual(order, [1, 2])
        XCTAssertFalse(tree.orderedWindows().contains { $0.placement == .appHidden })
    }

    // MARK: I10 destroyed element

    func testRemoveMatchingElement_removesExactlyThatWindow() {
        let doomed = TreeFacts.element(42)
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 10, element: doomed))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 10))) }
        var removedPID: pid_t?
        step { removedPID = $0.apply(.elementDestroyed(TreeFacts.element(42))) }
        XCTAssertEqual(removedPID, 10)
        XCTAssertEqual(order, [1, 3])
    }

    func testRemoveMatchingElement_unknownElement_removesNothing() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        var removedPID: pid_t?
        step { removedPID = $0.apply(.elementDestroyed(TreeFacts.element(77))) }
        XCTAssertNil(removedPID)
        XCTAssertEqual(order, [1])
    }

    func testAlive_removesWindowsCGNoLongerHas() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 10))) }
        step { $0.apply(.alive([2, 3, 99], sampledAt: EvidenceClock.next())) }
        XCTAssertEqual(order, [2, 3], "the liveness pass on switcher open drops dead IDs, adds nothing")
    }

    func testFocusedEvent_upsertsAndFronts_windowFirstSeenInTheEvent() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.focused(TreeFacts.ax(2, pid: 10))) }
        XCTAssertEqual(order, [2, 1], "I4 holds for a window the tracker had not seen before")
    }

    func testWindowChanged_minimizeAndRestore_updatesPlacement() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowChanged(TreeFacts.ax(1, pid: 10, minimized: true))) }
        XCTAssertEqual(tree.placement(of: 1), .minimized)
        step { $0.apply(.windowChanged(TreeFacts.ax(1, pid: 10))) }
        XCTAssertEqual(tree.placement(of: 1), .onCurrentSpace)
    }

    func testPlacement_hiddenAppWinsButKeepsMinimizedState() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10, minimized: true))) }
        step { $0.apply(.appHidden(10, true)) }
        XCTAssertEqual(tree.placement(of: 1), .appHidden)
        step { $0.apply(.appHidden(10, false)) }
        XCTAssertEqual(tree.placement(of: 1), .minimized, "unhide does not forget the window was minimized")
        XCTAssertNil(tree.placement(of: 99))
    }

    func testElementDestroyed_returnsAppToRescan() {
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        XCTAssertEqual(tree.apply(.elementDestroyed(TreeFacts.element(1))), 10)
        XCTAssertNil(tree.apply(.appHidden(10, true)), "other events ask for no rescan")
    }

    // MARK: 07-08 fullscreen re-creates the window under a new ID

    func testFullscreenTransition_newIDConfirmedWithSameElement_oldIDLeavesOnCGEvidence() {
        let chrome = TreeFacts.element(77)
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.focused(TreeFacts.ax(8421, pid: 10, element: chrome))) }
        // Fullscreen transition: CG has the new ID 8518, the same AX element now resolves to it.
        step { $0.apply(.scanned(TreeFacts.scan([AppScan(app: TreeFacts.app(10),
                                                          axWindows: [TreeFacts.ax(8518, pid: 10, element: chrome)])],
                                                cg: [TreeFacts.cg(8518, pid: 10, size: 2056)]))) }
        XCTAssertNil(tree.windows[8421], "the old ID is gone: CG no longer has it")
        XCTAssertNotNil(tree.windows[8518]?.membership.element, "the new ID is confirmed, not a candidate")
    }

    // MARK: 07-12 item 9 (ARCH-DEEPEN N1): a re-created window is rekeyed, never twinned

    func testSameElementUnderANewID_rekeysTheNode_noTwin() {
        let chrome = TreeFacts.element(88)
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 10, element: chrome))) }
        step { $0.apply(.focused(TreeFacts.ax(8518, pid: 10, element: chrome))) }
        step { $0.apply(.switchConfirmed(3)) }
        XCTAssertEqual(tree.orderedWindows().map { $0.windowID }, [8518], "one node, under the current ID")
    }

    // MARK: stale-element (2026-12-29): a child element never replaces a window's own

    /// Chrome's web area fires a title change; its window ID resolves to the parent window, but raising it does not
    /// bring that window forward. The window keeps its element and title; the fact still counts as evidence.
    func testTitleChangeFromAChildElement_keepsTheWindowElementAndTitle() {
        let window = TreeFacts.element(1), child = TreeFacts.element(2)
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.focused(TreeFacts.ax(51420, pid: 10, title: "Page - Google Chrome", element: window))) }
        let before = tree.windows[51420]?.lastSeen ?? 0
        step { $0.apply(.windowChanged(TreeFacts.ax(51420, pid: 10, title: "Page", element: child))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(51420, pid: 10, title: "", element: child))) }
        let node = tree.windows[51420]
        XCTAssertTrue(node?.membership.element.map { CFEqual($0, window) } ?? false, "the window element stays")
        XCTAssertEqual(node?.title, "Page - Google Chrome")
        XCTAssertGreaterThan(node?.lastSeen ?? 0, before, "still positive evidence that the window lives")
    }

    /// A child answers "not minimized" (no such attribute): that must not unminimize the window.
    func testChildElementFact_doesNotUnminimize_butAMinimizedAnswerCounts() {
        let window = TreeFacts.element(1), other = TreeFacts.element(2)
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(7, pid: 10, minimized: true, element: window))) }
        step { $0.apply(.windowChanged(TreeFacts.ax(7, pid: 10, minimized: false, element: other))) }
        XCTAssertEqual(tree.placement(of: 7), .minimized)
        step { $0.apply(.focused(TreeFacts.ax(7, pid: 10, element: window))) }
        step { $0.apply(.windowChanged(TreeFacts.ax(7, pid: 10, minimized: true, element: other))) }
        XCTAssertEqual(tree.placement(of: 7), .minimized, "only a window can say it is minimized")
    }

    /// Focus answers and scans name window elements: they replace the cached one (a window re-created its AX
    /// object, or discovery gave the first element).
    func testFocusAndScan_replaceTheElement() {
        let old = TreeFacts.element(1), focused = TreeFacts.element(2), listed = TreeFacts.element(3)
        step { $0.apply(.appLaunched(TreeFacts.app(10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(5, pid: 10, element: old))) }
        step { $0.apply(.focused(TreeFacts.ax(5, pid: 10, element: focused))) }
        XCTAssertTrue(tree.windows[5]?.membership.element.map { CFEqual($0, focused) } ?? false)
        step { $0.apply(.scanned(TreeFacts.scan([AppScan(app: TreeFacts.app(10),
                                                          axWindows: [TreeFacts.ax(5, pid: 10, element: listed)])],
                                                cg: [TreeFacts.cg(5, pid: 10)]))) }
        XCTAssertTrue(tree.windows[5]?.membership.element.map { CFEqual($0, listed) } ?? false)
    }

    // MARK: 08-09 (Codex review 3, M1): a child element never confirms or adds a window

    /// A child fact that comes first: `false` (checked, not a window) from any notification, `nil` (never checked, an
    /// old trace) from a title change.
    private var childFirst: [(String, (AXWindowFact) -> WindowEvent, Bool?)] {
        [("title", WindowEvent.windowChanged, false), ("title, unchecked", WindowEvent.windowChanged, nil),
         ("created", WindowEvent.windowCreated, false), ("focused", WindowEvent.focused, false)]
    }

    func testChildElementFirst_onACandidate_refreshesItWithoutConfirming() {
        for (name, event, isWindow) in childFirst {
            setUp()
            step { $0.apply(.scanned(TreeFacts.scan([AppScan(app: TreeFacts.app(10), axWindows: [])],
                                                    cg: [TreeFacts.cg(9, pid: 10, onScreen: false, title: "T")]))) }
            let before = tree.windows[9]?.lastSeen ?? 0
            step { $0.apply(event(TreeFacts.ax(9, pid: 10, title: "child", isWindow: isWindow))) }
            XCTAssertNil(tree.windows[9]?.membership.element, "\(name): still a candidate, so discovery looks for it")
            XCTAssertEqual(tree.windows[9]?.title, "T", name)
            XCTAssertGreaterThan(tree.windows[9]?.lastSeen ?? 0, before, "\(name): evidence that it lives")
        }
    }

    func testChildElementFirst_onAnUnknownWindow_addsNothing_thenTheWindowConfirms() {
        for (name, event, isWindow) in childFirst {
            setUp()
            step { $0.apply(.appLaunched(TreeFacts.app(10))) }
            step { $0.apply(event(TreeFacts.ax(9, pid: 10, element: TreeFacts.element(2), isWindow: isWindow))) }
            XCTAssertNil(tree.windows[9], name)
            let window = TreeFacts.element(1)
            step { $0.apply(.windowCreated(TreeFacts.ax(9, pid: 10, element: window))) }
            XCTAssertTrue(tree.windows[9]?.membership.element.map { CFEqual($0, window) } ?? false, name)
        }
    }

    /// A candidate (CG only, no element) takes the first element a notification brings.
    func testWindowCreated_confirmsACandidate() {
        step { $0.apply(.scanned(TreeFacts.scan([AppScan(app: TreeFacts.app(10), axWindows: [])],
                                                cg: [TreeFacts.cg(9, pid: 10, onScreen: false, title: "T")]))) }
        XCTAssertNil(tree.windows[9]?.membership.element, "admitted as a candidate")
        step { $0.apply(.windowCreated(TreeFacts.ax(9, pid: 10))) }
        XCTAssertNotNil(tree.windows[9]?.membership.element)
    }

    // MARK: I11 presentation

    func testOrderedWindows_recencyWithMinimizedLast() {
        step { $0.apply(.appLaunched(TreeFacts.app(10, name: "Editor"))) }
        step { $0.apply(.appLaunched(TreeFacts.app(20))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(1, pid: 10))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(2, pid: 20, minimized: true))) }
        step { $0.apply(.windowCreated(TreeFacts.ax(3, pid: 10))) }
        step { $0.apply(.switchConfirmed(3)) }
        step { $0.apply(.switchConfirmed(2)) }
        let listed = tree.orderedWindows()
        XCTAssertEqual(listed.map { $0.windowID }, [3, 1, 2])
        XCTAssertEqual(listed.first?.ownerName, "Editor")
        XCTAssertEqual(listed.first?.windowTitle, "W3")
        XCTAssertNotNil(listed.first?.axElement, "the cached element reaches the activator")
    }

    func testAddApp_refreshesNameAndHidden() {
        step { $0.apply(.appLaunched(TreeFacts.app(10, name: "Old"))) }
        step { $0.apply(.appLaunched(TreeFacts.app(10, name: "New", hidden: true))) }
        XCTAssertEqual(tree.apps[10]?.name, "New")
        XCTAssertEqual(tree.apps[10]?.isHidden, true)
    }

    // MARK: violations() detects broken trees

    func testViolations_emptyTreeIsConsistent() {
        XCTAssertEqual(tree.violations(), [])
    }
}
