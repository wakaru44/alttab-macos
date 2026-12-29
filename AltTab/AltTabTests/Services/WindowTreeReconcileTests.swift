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

    func testKnownCandidate_onScreenButNotInAX_isKept() {
        apply(TreeFacts.scan([appScan(10, nil)], cg: [TreeFacts.cg(1, pid: 10)]))   // admitted while AX failed
        XCTAssertEqual(tree.recency, [1])
        apply(TreeFacts.scan([appScan(10, [])], cg: [TreeFacts.cg(1, pid: 10, onScreen: true)]))
        XCTAssertEqual(tree.recency, [1], "07-06: 'on screen and not in AX' is not evidence that a window is gone")
    }

    func testCandidate_spaceTransition_isKept() {
        // Candidate 7 seen only by CG on another Space; the user switches to that Space and back.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(7, pid: 10, onScreen: false)]))
        XCTAssertEqual(tree.windows[7]?.membership.element == nil, true)
        // Leaving Space 1 for Space 2 (where 7 lives): during the transition CG says on screen, AX lags.
        apply(TreeFacts.scan([appScan(10, [])], cg: [TreeFacts.cg(1, pid: 10, onScreen: true),
                                                     TreeFacts.cg(7, pid: 10, onScreen: true)]))
        // Back to Space 1: AX lists 1 only, CG reports 7 on screen for a moment.
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(7, pid: 10, onScreen: true)]))
        XCTAssertEqual(Set(tree.recency), [1, 7])
    }

    func testFullScan_appAbsentFromRunningList_keepsWindowsCGStillHas() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        // App 10 missing from the running-apps list (e.g. policy change), but its window is alive in CG.
        apply(TreeFacts.scan([appScan(20, [])], cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(50, pid: 99)]))
        XCTAssertEqual(tree.recency, [1], "absence from the app list is not evidence; CG still has the window")
        XCTAssertNotNil(tree.apps[10])
    }

    func testWindowsOfUnscannedApps_dieWhenCGDropsThem() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)]), appScan(20, [TreeFacts.ax(2, pid: 20)])],
                             cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 20)]))
        apply(TreeFacts.scan([appScan(20, [TreeFacts.ax(2, pid: 20)])], cg: [TreeFacts.cg(2, pid: 20)], full: false))
        XCTAssertEqual(tree.recency, [2], "CG is a global answer: window 1 is gone whatever app was scanned")
    }

    // MARK: 07-06 invariant: no removal without evidence

    /// Random sequences of scans in which AX omits any subset of windows and CG keeps every ID (on or off
    /// screen, AX failing or not): no window is ever removed.
    func testRandomScans_withoutEvidence_neverRemoveAWindow() {
        var rng = SeededGenerator(seed: 0x07_06)
        for round in 0..<200 {
            tree = WindowTree(excludedPID: 1)
            let pids: [pid_t] = [10, 20, 30]
            let ids = (1...12).map { CGWindowID($0) }
            let owner = { (id: CGWindowID) in pids[Int(id) % pids.count] }
            // Start: some windows confirmed by AX, the rest CG-only candidates (off screen, titled).
            let confirmed = Set(ids.filter { _ in Bool.random(using: &rng) })
            tree.apply(.scanned(TreeFacts.scan(pids.map { pid in
                appScan(pid, ids.filter { owner($0) == pid && confirmed.contains($0) }.map { TreeFacts.ax($0, pid: pid) })
            }, cg: ids.map { TreeFacts.cg($0, pid: owner($0), onScreen: confirmed.contains($0), title: "w\($0)") })))
            let start = Set(tree.windows.keys)
            XCTAssertEqual(start, Set(ids), "round \(round): every window admitted")

            for step in 0..<30 {
                let scanned = pids.filter { _ in Bool.random(using: &rng) }
                let apps = scanned.map { pid -> AppScan in
                    if Int.random(in: 0..<5, using: &rng) == 0 { return appScan(pid, nil) }        // AX fails
                    let listed = ids.filter { owner($0) == pid && Bool.random(using: &rng) }
                    return appScan(pid, listed.map { TreeFacts.ax($0, pid: pid) })
                }
                let cg = ids.shuffled(using: &rng).map {
                    TreeFacts.cg($0, pid: owner($0), onScreen: Bool.random(using: &rng), title: "w\($0)")
                }
                tree.apply(.scanned(TreeFacts.scan(apps, cg: cg, full: Bool.random(using: &rng))))
                if Bool.random(using: &rng) { tree.apply(.alive(Set(ids), sampledAt: EvidenceClock.next())) }
                XCTAssertEqual(Set(tree.windows.keys), start, "round \(round) step \(step): a window was removed")
                XCTAssertEqual(tree.violations(), [])
            }
        }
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
        tree.apply(.alive([1, 3], sampledAt: EvidenceClock.next()))
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(3, pid: 10)])],
                             cg: [TreeFacts.cg(3, pid: 10), TreeFacts.cg(1, pid: 10, onScreen: false)]))
        tree.apply(.alive([1, 3], sampledAt: EvidenceClock.next()))
        XCTAssertEqual(Set(tree.recency), [1, 3])
        XCTAssertEqual(tree.placement(of: 1), .elsewhere)
    }

    func testEmptyLiveness_changesNothing() {
        apply(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)]))
        tree.apply(.alive([], sampledAt: EvidenceClock.next()))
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


/// 07-12 Codex 1, 3, 6: negative evidence is sequenced; placement comes from Space membership; no resurrection.
final class WindowTreeEvidenceTests: XCTestCase {
    private var tree = WindowTree(excludedPID: 1)

    private func apply(_ event: WindowEvent, file: StaticString = #filePath, line: UInt = #line) {
        tree.apply(event)
        XCTAssertEqual(tree.violations(), [], file: file, line: line)
    }

    private func appScan(_ pid: pid_t, _ ax: [AXWindowFact]?) -> AppScan {
        AppScan(app: TreeFacts.app(pid), axWindows: ax)
    }

    // MARK: Codex 1 (blocker): stale negative evidence

    func testDelayedLiveness_olderThanANewWindow_doesNotRemoveIt() {
        apply(.appLaunched(TreeFacts.app(10)))
        let sampled = EvidenceClock.next()                       // liveness sampled now, window 5 not yet there
        apply(.windowCreated(TreeFacts.ax(5, pid: 10)))          // window 5 learned after the sample
        apply(.alive([99], sampledAt: sampled))                  // the older sample arrives late
        XCTAssertEqual(tree.recency, [5], "a sample older than the window's evidence cannot remove it")
        apply(.alive([99], sampledAt: EvidenceClock.next()))     // a newer sample without 5: evidence it is gone
        XCTAssertTrue(tree.windows.isEmpty)
    }

    func testDelayedScan_olderThanANewWindowOfAnotherApp_doesNotRemoveIt() {
        apply(.appLaunched(TreeFacts.app(10)))
        apply(.appLaunched(TreeFacts.app(20)))
        let cgStamp = EvidenceClock.next()                       // partial scan of app 10 samples CG now
        apply(.windowCreated(TreeFacts.ax(7, pid: 20)))          // app 20's new window, learned after that sample
        apply(.scanned(SystemScan(apps: [appScan(10, [])], cgWindows: [TreeFacts.cg(50, pid: 99)], isFull: false,
                                  cgStamp: cgStamp)))
        XCTAssertEqual(tree.recency, [7], "a partial scan's older sample does not judge another app's newer window")
    }

    func testValidIDWithUnparseableMetadata_countsAsAlive() {
        apply(.scanned(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10)])], cg: [TreeFacts.cg(1, pid: 10)])))
        // Window 1's row lost its owner/layer keys: not parsed, but its ID is in the sample.
        let rows: [[String: Any]] = [[kCGWindowNumber as String: CGWindowID(1)],
                                     [kCGWindowNumber as String: CGWindowID(50), kCGWindowOwnerPID as String: pid_t(99),
                                      kCGWindowLayer as String: 0]]
        let sample = SystemWindowFacts.sample(rows, stamp: EvidenceClock.next())
        XCTAssertEqual(sample.ids, [1, 50])
        XCTAssertEqual(sample.rows.map { $0.id }, [50])
        apply(.scanned(SystemScan(apps: [appScan(10, [])], cgWindows: sample.rows, isFull: false, cgIDs: sample.ids,
                                  cgStamp: sample.stamp)))
        XCTAssertEqual(tree.recency, [1])
    }

    // MARK: Codex 6: in-flight results do not resurrect

    func testActivationResultAcquiredBeforeTermination_doesNotReaddTheApp() {
        apply(.appLaunched(TreeFacts.app(10)))
        let staleApp = TreeFacts.app(10)                         // acquired on the worker...
        let staleFocus = TreeFacts.ax(3, pid: 10)
        apply(.appTerminated(10))                                // ...then the app quit before it was applied
        apply(.appLaunched(staleApp))
        apply(.focused(staleFocus))
        XCTAssertNil(tree.apps[10])
        XCTAssertTrue(tree.windows.isEmpty)
    }

    func testScanAcquiredBeforeDestroy_doesNotReinsertTheClosedWindow() {
        apply(.appLaunched(TreeFacts.app(10)))
        let element = TreeFacts.element(3)
        apply(.windowCreated(TreeFacts.ax(3, pid: 10, element: element)))
        let staleScan = TreeFacts.scan([appScan(10, [TreeFacts.ax(3, pid: 10, element: element)])],
                                       cg: [TreeFacts.cg(3, pid: 10, title: "x")], full: false)
        apply(.elementDestroyed(element))
        apply(.scanned(staleScan))
        XCTAssertTrue(tree.windows.isEmpty, "neither the AX fact nor the CG candidate predates the destroy")
    }

    func testFactsNewerThanTheTombstone_areApplied() {
        apply(.appLaunched(TreeFacts.app(10)))
        apply(.appTerminated(10))
        apply(.appLaunched(TreeFacts.app(10)))                   // a genuinely newer fact (acquired after)
        XCTAssertNotNil(tree.apps[10])
    }

    // MARK: Codex 3: placement from Space membership

    func testHiddenSpaceWithStaleOnScreenBit_isElsewhere() {
        // Window 9 lives on Space 1459 (not visible); visible are 6 and 11 (two displays); CG still says on screen.
        let spaces = SpaceSnapshot(visible: [6, 11], membership: [9: [1459], 2: [11]])
        apply(.scanned(SystemScan(apps: [appScan(10, [TreeFacts.ax(9, pid: 10), TreeFacts.ax(2, pid: 10)])],
                                  cgWindows: [TreeFacts.cg(9, pid: 10, onScreen: true), TreeFacts.cg(2, pid: 10)],
                                  isFull: true, spaces: spaces)))
        XCTAssertEqual(tree.placement(of: 9), .elsewhere, "membership beats the stale CG bit")
        XCTAssertEqual(tree.placement(of: 2), .onCurrentSpace, "Space 11 is visible on the second display")
    }

    func testSpacesEvent_updatesEveryKnownWindow_minimizedKeepsPrecedence_unknownKeepsFallback() {
        apply(.scanned(TreeFacts.scan([appScan(10, [TreeFacts.ax(1, pid: 10), TreeFacts.ax(2, pid: 10, minimized: true),
                                                    TreeFacts.ax(3, pid: 10)])],
                                      cg: [TreeFacts.cg(1, pid: 10), TreeFacts.cg(2, pid: 10, onScreen: false),
                                           TreeFacts.cg(3, pid: 10)])))
        apply(.spaces(SpaceSnapshot(visible: [7], membership: [1: [6], 2: [6]])))
        XCTAssertEqual(tree.placement(of: 1), .elsewhere, "moved off the visible Space")
        XCTAssertEqual(tree.placement(of: 2), .minimized)
        XCTAssertEqual(tree.placement(of: 3), .onCurrentSpace, "unknown membership: last placement stays")
    }

    func testNewAXFact_takesPlacementFromTheSnapshot() {
        apply(.appLaunched(TreeFacts.app(10)))
        apply(.spaces(SpaceSnapshot(visible: [7], membership: [4: [6]])))
        apply(.windowCreated(TreeFacts.ax(4, pid: 10)))
        XCTAssertEqual(tree.placement(of: 4), .elsewhere, "not assumed to be on the current Space")
        apply(.windowChanged(TreeFacts.ax(4, pid: 10, minimized: true)))
        apply(.windowChanged(TreeFacts.ax(4, pid: 10)))
        XCTAssertEqual(tree.placement(of: 4), .elsewhere, "deminimized onto its (hidden) Space")
    }

    // MARK: Item 9: rekey through the switch report

    func testSwitchLanded_rekeysAndFronts() {
        let element = TreeFacts.element(3)
        apply(.appLaunched(TreeFacts.app(10)))
        apply(.windowCreated(TreeFacts.ax(3, pid: 10, element: element)))
        apply(.windowCreated(TreeFacts.ax(4, pid: 10)))
        apply(.switchLanded(requested: 3, landed: 8518, startedFrom: element, element: element))
        XCTAssertEqual(tree.recency, [8518, 4], "one node, under the landed ID, in front")
        XCTAssertNotNil(tree.windows[8518]?.membership.element)
    }
}

/// Deterministic generator for the property test (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
