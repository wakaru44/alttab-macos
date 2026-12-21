import XCTest
@testable import AltTab

/// Reconciliation (grooming) of the window tree against system scans: invariants I7 and I8 of 07-CONTEXT §10,
/// and the listing rules of criterion 3 (other Spaces, hidden apps, minimized, fullscreen).
final class WindowTreeReconcileTests: XCTestCase {
    private var tree: WindowTree!

    override func setUp() {
        super.setUp()
        tree = WindowTree(excludedPID: 1)
    }

    private func apply(_ scan: SystemScan, file: StaticString = #filePath, line: UInt = #line) {
        tree.apply(.scanned(scan))
        XCTAssertEqual(tree.violations(), [], file: file, line: line)
    }

    private func appScan(_ pid: pid_t, _ ax: [AXWindowFact]?, hidden: Bool = false) -> AppScan {
        AppScan(app: TreeFacts.app(pid, hidden: hidden), axWindows: ax)
    }

    // MARK: Seeding

    func testFirstScan_seedsRecencyFromCGZOrder() {
        // CG lists front to back: 3, 1, 2. AX lists in its own order.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10), TreeFacts.ax(2, pid: 10)]),
                              appScan(20, [TreeFacts.ax(3, pid: 20)])],
                             cg: [TreeFacts.cg(3, pid: 20), TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 10)]))
        XCTAssertEqual(tree.recency, [3, 1, 2])
    }

    func testScan_takesBoundsAndOnScreenFromCG_titleFromAX() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10, title: "AX title")])],
                             cg: [TreeFacts.cg(1, pid: 10, onScreen: false, size: 500, title: "CG name")]))
        XCTAssertEqual(tree.windows[1]?.title, "AX title")
        XCTAssertEqual(tree.windows[1]?.bounds.width, 500)
        XCTAssertEqual(tree.windows[1]?.state, .elsewhere)
    }

    func testScan_emptyAXTitle_fallsBackToCGName() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10, title: "")])],
                             cg: [TreeFacts.cg(1, pid: 10, title: "CG name")]))
        XCTAssertEqual(tree.windows[1]?.title, "CG name")
    }

    // MARK: I7 membership and liveness

    func testKnownWindow_notInAX_aliveOffScreen_isKept() {
        // Seen in AX on Space 1, then the user moved to Space 2: AX no longer lists it, CG still has it off screen.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10), TreeFacts.ax(2, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 10)]))
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(2, pid: 10)])],
                             cg: [TreeFacts.cg(2, pid: 10), TreeFacts.cg(1, pid: 10, onScreen: false)]))
        XCTAssertEqual(Set(tree.recency), [1, 2], "a window on another Space stays listed")
        XCTAssertNotNil(tree.windows[1]?.membership.element, "and keeps its AX element for activation")
    }

    func testKnownWindow_goneFromAXAndCG_isRemoved() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10), TreeFacts.ax(2, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 10)]))
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(2, pid: 10)])], cg: [TreeFacts.cg(2, pid: 10)]))
        XCTAssertEqual(tree.recency, [2], "a closed window is groomed out")
    }

    func testKnownCandidate_onScreenButNotInAX_isRemoved() {
        apply(TreeFacts.scan([appScan(10, nil)], cg: [TreeFacts.cg(1, pid: 10)]))   // admitted while AX failed
        XCTAssertEqual(tree.recency, [1])
        apply(TreeFacts.scan([appScan(10, [])], cg: [TreeFacts.cg(1, pid: 10, onScreen: true)]))
        XCTAssertTrue(tree.windows.isEmpty, "never confirmed, on the current Space and not an AX window: not a window")
    }

    // MARK: 07-05 founder UAT H1: other-Space windows vanished after a Space switch

    func testSpaceSwitch_windowsOfTheSpaceJustLeft_stayListed() {
        // Space 1: T1 (TextEdit) and S1 (Safari) confirmed by AX, on screen.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)]), appScan(20, [TreeFacts.ax(2, pid: 20)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 20)]))
        // Switch to Space 2 (T2 of TextEdit there). The activeSpaceDidChange scan sees AX already on Space 2,
        // while CG still reports T1 and S1 on screen (transition not settled).
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(3, pid: 10)]), appScan(20, [])],
                             cg: [TreeFacts.cg(3, pid: 10), TreeFacts.cg(1, pid: 10, onScreen: true),
                                  TreeFacts.cg(2, pid: 20, onScreen: true)]))
        XCTAssertEqual(Set(tree.recency), [1, 2, 3], "confirmed windows die only when CG no longer has them")
        // Transition settled: T1 and S1 are off screen now.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(3, pid: 10)]), appScan(20, [])],
                             cg: [TreeFacts.cg(3, pid: 10), TreeFacts.cg(1, pid: 10, onScreen: false),
                                  TreeFacts.cg(2, pid: 20, onScreen: false)]))
        XCTAssertEqual(Set(tree.recency), [1, 2, 3])
        XCTAssertEqual(tree.placement(of: 1), .elsewhere)
        XCTAssertEqual(tree.placement(of: 2), .elsewhere)
    }

    func testConfirmedWindow_closed_isRemovedWhenCGDropsIt() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        apply(TreeFacts.scan([appScan(10, [])], cg: [TreeFacts.cg(50, pid: 99)]))
        XCTAssertTrue(tree.windows.isEmpty)
    }

    // MARK: 07-05 noise: untitled helper surfaces

    func testUntitledCandidate_isRejected_whenNamesAreAvailable() {
        // Screen Recording granted: CG names real windows. Many apps also keep an untitled 500x500 off-screen
        // surface; it is not a user window.
        apply(TreeFacts.scan([appScan(10, [])], cg: [
            TreeFacts.cg(1, pid: 10, onScreen: false, size: 500, title: ""),
            TreeFacts.cg(2, pid: 10, onScreen: false, title: "Project Manager")
        ]))
        XCTAssertEqual(tree.recency, [2])
    }

    func testUntitledCandidate_isAdmitted_withoutScreenRecording() {
        // No names anywhere (Screen Recording not granted): a title says nothing, keep the size rule only.
        apply(TreeFacts.scan([appScan(10, [])], cg: [TreeFacts.cg(1, pid: 10, onScreen: false)]))
        XCTAssertEqual(tree.recency, [1])
    }

    func testUntitledConfirmedWindow_isNotFilteredByTitle() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10, title: "")])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(9, pid: 20, title: "named")]))
        XCTAssertEqual(tree.recency, [1], "the title rule is for CG-only candidates")
    }

    func testCandidateRejection_reasons() {
        let reject = { (row: CGWindowFact) in
            WindowTree.candidateRejection(row, axAnswered: true, namesAvailable: true)
        }
        XCTAssertEqual(reject(TreeFacts.cg(1, pid: 10, onScreen: false, layer: 3, title: "x")), "layer 3")
        XCTAssertEqual(reject(TreeFacts.cg(1, pid: 10, onScreen: false, size: 50, title: "x")), "small")
        XCTAssertEqual(reject(TreeFacts.cg(1, pid: 10, onScreen: false, alpha: 0, title: "x")), "transparent")
        XCTAssertEqual(reject(TreeFacts.cg(1, pid: 10, onScreen: true, title: "x")), "on screen but not an AX window")
        XCTAssertEqual(reject(TreeFacts.cg(1, pid: 10, onScreen: false)), "untitled while names are available")
        XCTAssertNil(reject(TreeFacts.cg(1, pid: 10, onScreen: false, title: "x")))
    }

    func testAXListedWindow_isKeptEvenWithoutCGRow() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10, minimized: true)])],
                             cg: [TreeFacts.cg(50, pid: 99)]))
        XCTAssertEqual(tree.recency, [1], "AX listing proves the window exists")
    }

    func testAXListedPanel_onNonZeroLayer_isNotListed() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10), TreeFacts.ax(2, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 10, layer: 3)]))
        XCTAssertEqual(tree.recency, [1])
    }

    // MARK: Criterion 3: other Spaces, hidden, minimized, fullscreen

    func testCGOnlyWindow_onAnotherSpace_isAddedAsCandidate() {
        // Window 7 lives on another Space since before AltTab started: AX never listed it.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(7, pid: 10, onScreen: false)]))
        XCTAssertEqual(Set(tree.recency), [1, 7])
        XCTAssertNil(tree.windows[7]?.membership.element, "CG-only: a candidate")
        XCTAssertEqual(tree.placement(of: 7), .elsewhere)
    }

    func testFullscreenWindow_onItsOwnSpace_isListed() {
        let screen = TreeFacts.cg(8, pid: 10, onScreen: false, size: 1440)
        apply(TreeFacts.scan([appScan(10, [])], cg: [screen]))
        XCTAssertEqual(tree.recency, [8])
    }

    func testHiddenApp_windowsAreListed_whenAXDoesNotListThem() {
        apply(TreeFacts.scan([appScan(10, [], hidden: true)],
                             cg: [TreeFacts.cg(1, pid: 10, onScreen: false), TreeFacts.cg(2, pid: 10, onScreen: false)]))
        XCTAssertEqual(Set(tree.recency), [1, 2])
        XCTAssertTrue(tree.orderedWindows().allSatisfy { $0.placement == .appHidden })
    }

    func testMinimizedWindow_listedAfterVisible() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10, minimized: true), TreeFacts.ax(2, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10, onScreen: false), TreeFacts.cg(2, pid: 10)]))
        XCTAssertEqual(tree.orderedWindows().map { $0.windowID }, [2, 1])
    }

    func testCandidateFilter_rejectsJunk() {
        apply(TreeFacts.scan([appScan(10, [])], cg: [
            TreeFacts.cg(1, pid: 10, onScreen: false, layer: 25),       // status/overlay layer
            TreeFacts.cg(2, pid: 10, onScreen: false, size: 40),        // tiny helper
            TreeFacts.cg(3, pid: 10, onScreen: false, alpha: 0),        // transparent
            TreeFacts.cg(4, pid: 10, onScreen: true),                   // on screen yet not an AX window
            TreeFacts.cg(5, pid: 10, onScreen: false)                   // real candidate
        ]))
        XCTAssertEqual(tree.recency, [5])
    }

    func testCGRowsOfUnscannedApps_areIgnored() {
        apply(TreeFacts.scan([appScan(10, [])], cg: [TreeFacts.cg(5, pid: 99, onScreen: false)]))
        XCTAssertTrue(tree.windows.isEmpty, "only scanned (regular, running) apps contribute windows")
    }

    // MARK: AX failure (hung app)

    func testAXFailure_keepsKnownAliveWindows_andAdmitsOnScreenCandidates() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        apply(TreeFacts.scan([appScan(10, nil)],
                             cg: [TreeFacts.cg(1, pid: 10, onScreen: true), TreeFacts.cg(2, pid: 10, onScreen: true)]))
        XCTAssertEqual(Set(tree.recency), [1, 2], "AX could not vote: CG liveness decides")
        XCTAssertNotNil(tree.windows[1]?.membership.element, "known attributes survive a failed AX answer")
    }

    func testAXFailure_deadWindowStillRemoved() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        apply(TreeFacts.scan([appScan(10, nil)], cg: [TreeFacts.cg(50, pid: 99)]))
        XCTAssertTrue(tree.windows.isEmpty)
    }

    // MARK: Q6 guard: a failed CG answer never wipes the store

    func testScanWithEmptyCGList_isIgnored() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 10, onScreen: false)]))
        let before = tree.recency
        apply(TreeFacts.scan([appScan(10, [])], cg: []))
        XCTAssertEqual(tree.recency, before)
    }

    func testOtherSpaceWindow_survivesLivenessAndFullScan() {
        // Window 1 confirmed on Space 1; the user is now on Space 2 where AX lists only window 3.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        tree.apply(.alive([1, 3]))
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(3, pid: 10)])],
                             cg: [TreeFacts.cg(3, pid: 10), TreeFacts.cg(1, pid: 10, onScreen: false)]))
        tree.apply(.alive([1, 3]))
        XCTAssertEqual(Set(tree.recency), [1, 3])
        XCTAssertEqual(tree.placement(of: 1), .elsewhere)
    }

    func testEmptyLiveness_changesNothing() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        tree.apply(.alive([]))
        XCTAssertEqual(tree.recency, [1])
    }

    // MARK: Apps

    func testFullScan_removesAppsNoLongerRunning() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)]), appScan(20, [TreeFacts.ax(2, pid: 20)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 20)]))
        apply(TreeFacts.scan([appScan(20, [TreeFacts.ax(2, pid: 20)])], cg: [TreeFacts.cg(2, pid: 20)]))
        XCTAssertNil(tree.apps[10])
        XCTAssertEqual(tree.recency, [2])
    }

    func testPartialScan_leavesOtherAppsAlone() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)]), appScan(20, [TreeFacts.ax(2, pid: 20)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 20)]))
        apply(TreeFacts.scan([appScan(20, [TreeFacts.ax(2, pid: 20), TreeFacts.ax(3, pid: 20)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 20), TreeFacts.cg(3, pid: 20)],
                             full: false))
        XCTAssertEqual(Set(tree.recency), [1, 2, 3])
    }

    func testScan_updatesHiddenFlag() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)], hidden: true)], cg: [TreeFacts.cg(1, pid: 10)]))
        XCTAssertEqual(tree.apps[10]?.isHidden, true)
    }

    // MARK: I8 idempotent, order preserving

    func testReconcile_isIdempotent() {
        let scan = TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10), TreeFacts.ax(2, pid: 10)])],
                                  cg: [TreeFacts.cg(2, pid: 10), TreeFacts.cg(1, pid: 10), TreeFacts.cg(9, pid: 10, onScreen: false)])
        apply(scan)
        let first = (tree.recency, tree.children(of: 10))
        apply(scan)
        XCTAssertEqual(tree.recency, first.0)
        XCTAssertEqual(tree.children(of: 10), first.1)
    }

    func testReconcile_preservesRecencyOfSurvivors() {
        apply(TreeFacts.scan([appScan(10, [1, 2, 3].map { TreeFacts.ax($0, pid: 10) })],
                             cg: [1, 2, 3].map { TreeFacts.cg($0, pid: 10) }))
        tree.apply(.switchConfirmed(3))
        tree.apply(.switchConfirmed(1))   // recency: 1, 3, 2
        // CG z-order disagrees with recency (2 in front); reconciliation must not reorder survivors.
        apply(TreeFacts.scan([appScan(10, [1, 2, 3, 4].map { TreeFacts.ax($0, pid: 10) })],
                             cg: [4, 2, 3, 1].map { TreeFacts.cg($0, pid: 10) }))
        XCTAssertEqual(tree.recency, [1, 3, 2, 4], "survivors keep their order, the new window goes last")
    }

    func testReconcile_aWindowFocusedBeforeScanKeepsFront() {
        tree.apply(.appLaunched(TreeFacts.app(10)))
        tree.apply(.windowCreated(TreeFacts.ax(5, pid: 10)))
        tree.apply(.switchConfirmed(5))
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(4, pid: 10), TreeFacts.ax(5, pid: 10)])],
                             cg: [TreeFacts.cg(4, pid: 10), TreeFacts.cg(5, pid: 10)]))
        XCTAssertEqual(tree.recency, [5, 4])
    }
}
