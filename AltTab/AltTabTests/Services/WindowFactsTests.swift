import XCTest
@testable import AltTab

/// CG row parsing and the AX side of `SystemWindowFacts`.
final class WindowFactsTests: XCTestCase {

    private func row(id: CGWindowID = 7, pid: pid_t = 42, layer: Int = 0, onScreen: Bool? = true,
                     alpha: Double? = 1, name: String? = "Doc") -> [String: Any] {
        var row: [String: Any] = [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: CGRect(x: 1, y: 2, width: 300, height: 200).dictionaryRepresentation
        ]
        if let onScreen = onScreen { row[kCGWindowIsOnscreen as String] = onScreen }
        if let alpha = alpha { row[kCGWindowAlpha as String] = alpha }
        if let name = name { row[kCGWindowName as String] = name }
        return row
    }

    func testParse_fullRow() {
        let fact = SystemWindowFacts.parse(row())
        XCTAssertEqual(fact, CGWindowFact(id: 7, pid: 42, layer: 0, bounds: CGRect(x: 1, y: 2, width: 300, height: 200),
                                          isOnScreen: true, alpha: 1, title: "Doc"))
    }

    func testParse_missingOptionalKeys_useDefaults() {
        let fact = SystemWindowFacts.parse(row(onScreen: nil, alpha: nil, name: nil))
        XCTAssertEqual(fact?.isOnScreen, false, "kCGWindowIsOnscreen is absent for off-screen windows")
        XCTAssertEqual(fact?.alpha, 1)
        XCTAssertEqual(fact?.title, "")
    }

    func testParse_missingRequiredKey_isNil() {
        var broken = row()
        broken.removeValue(forKey: kCGWindowLayer as String)
        XCTAssertNil(SystemWindowFacts.parse(broken))
    }

    func testAXWindows_resolveFacts_andReportFailureAsNil() {
        let accessibility = MockAccessibilityService()
        let windowA = TreeFacts.element(1)
        let windowB = TreeFacts.element(2)
        let unresolvable = TreeFacts.element(3)
        accessibility.stubbedAXWindows[42] = [windowA, windowB, unresolvable]
        accessibility.stubWindowID(11, for: windowA)
        accessibility.stubWindowID(12, for: windowB)
        accessibility.stubWindowTitle("A", for: windowA)
        accessibility.stubMinimized(windowB)
        let facts = SystemWindowFacts(accessibilityService: accessibility)
        let app = AppFact(pid: 42, name: "X", isHidden: false)

        let windows = facts.axWindows(of: app)
        XCTAssertEqual(windows?.map { $0.id }, [11, 12], "elements without an ID are skipped")
        XCTAssertEqual(windows?.first?.title, "A")
        XCTAssertEqual(windows?.last?.isMinimized, true)
        XCTAssertEqual(accessibility.applyTimeoutCount, 1, "the AX timeout is applied before the scan")

        accessibility.failingPIDs = [42]
        XCTAssertNil(facts.axWindows(of: app), "AX failure is not 'no windows'")
    }

    func testNotificationFact_namesTheWindow_notTheChildElement() {
        let accessibility = MockAccessibilityService()
        let window = TreeFacts.element(1), webArea = TreeFacts.element(2), orphan = TreeFacts.element(3)
        for element in [window, webArea, orphan] { accessibility.stubWindowID(11, for: element) }
        accessibility.stubWindowTitle("Page - Browser", for: window)
        accessibility.stubWindowTitle("Page", for: webArea)
        accessibility.children = [(webArea, window), (orphan, nil)]
        let facts = SystemWindowFacts(accessibilityService: accessibility)

        let own = facts.fact(for: window, pid: 42)
        XCTAssertEqual(own?.isWindow, true)
        let child = facts.fact(for: webArea, pid: 42)
        XCTAssertEqual(child?.isWindow, true)
        XCTAssertTrue(child.map { CFEqual($0.element, window) } ?? false, "the window, not its web area")
        XCTAssertEqual(child?.title, "Page - Browser")
        let unknown = facts.fact(for: orphan, pid: 42)
        XCTAssertEqual(unknown?.id, 11, "still evidence that window 11 lives")
        XCTAssertEqual(unknown?.isWindow, false)
    }

    func testScanExtension_partialAndFull() {
        let provider = StubFacts()
        provider.apps = [AppFact(pid: 1, name: "A", isHidden: false), AppFact(pid: 2, name: "B", isHidden: false)]
        provider.cg = [TreeFacts.cg(9, pid: 1)]
        let full = provider.scan()
        XCTAssertEqual(full?.isFull, true)
        XCTAssertEqual(full?.apps.map { $0.app.pid }, [1, 2])
        let partial = provider.scan(pids: [2, 99])
        XCTAssertEqual(partial?.isFull, false)
        XCTAssertEqual(partial?.apps.map { $0.app.pid }, [2], "unknown or quit pids are skipped")
        provider.cg = nil
        XCTAssertNil(provider.scan(), "a failed CG call yields no scan")
        provider.cg = []
        XCTAssertNil(provider.scan(), "an empty CG list is a failed call too")
    }

    // MARK: 07-07 deep discovery (SPI seam)

    private func deepProvider() -> StubFacts {
        let provider = StubFacts()
        provider.apps = [AppFact(pid: 1, name: "A", isHidden: false), AppFact(pid: 2, name: "B", isHidden: false)]
        provider.ax = [1: [TreeFacts.ax(10, pid: 1)], 2: []]
        provider.cg = [TreeFacts.cg(10, pid: 1, title: "listed"), TreeFacts.cg(11, pid: 1, onScreen: false, title: "other Space"),
                       TreeFacts.cg(20, pid: 2, onScreen: false, size: 500)]   // untitled helper of B
        provider.discoverable = [1: [TreeFacts.ax(11, pid: 1, title: "other Space")]]
        return provider
    }

    func testDeepScan_discoversUnconfirmedWindowLikeRows_only() {
        let provider = deepProvider()
        let scan = provider.scan(deep: true)
        XCTAssertEqual(provider.discoveryCalls, [1], "B has only an untitled helper row: no discovery")
        XCTAssertEqual(scan?.apps.first?.axWindows?.map { $0.id }, [10, 11], "discovered window merged into AX facts")
    }

    func testShallowScan_neverDiscovers() {
        let provider = deepProvider()
        _ = provider.scan()
        XCTAssertTrue(provider.discoveryCalls.isEmpty)
    }

    func testDeepScan_skipsAppsWhoseRowsAreAllConfirmed() {
        let provider = deepProvider()
        _ = provider.scan(deep: true, confirmed: [11])
        XCTAssertTrue(provider.discoveryCalls.isEmpty, "window 11 already has an element in the store")
    }

    func testDeepScan_appWhoseAXFailed_isNotDiscovered() {
        let provider = deepProvider()
        provider.failing = [1]
        let scan = provider.scan(deep: true)
        XCTAssertTrue(provider.discoveryCalls.isEmpty)
        XCTAssertNil(scan?.apps.first?.axWindows)
    }

    func testDeepDiscoveredWindow_entersTheTreeConfirmed_onAnotherSpace() throws {
        var tree = WindowTree(excludedPID: 99)
        tree.apply(.scanned(try XCTUnwrap(deepProvider().scan(deep: true))))
        XCTAssertNotNil(tree.windows[11]?.membership.element, "confirmed with an element without a visit")
        XCTAssertEqual(tree.windows[11]?.title, "other Space")
        XCTAssertEqual(tree.placement(of: 11), .elsewhere)
    }

    func testSystemDiscovery_withoutSPI_findsNothing() {
        let facts = SystemWindowFacts(accessibilityService: MockAccessibilityService(), discovery: nil)
        XCTAssertTrue(facts.discoverWindows(of: AppFact(pid: 1, name: "A", isHidden: false), excluding: []).isEmpty)
    }

    func testRealProvider_smoke() {
        // Runs against the real window server in the test host: must not crash, never lists the test host.
        let facts = SystemWindowFacts(accessibilityService: MockAccessibilityService())
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(facts.runningApps().contains { $0.pid == own })
        XCTAssertNil(facts.app(pid: own))
        _ = facts.cgSample()
        _ = facts.spaceSnapshot()
        _ = facts.liveWindowIDs()
        XCTAssertNil(facts.focusedWindow(of: own), "the mock AX has no focused window")
    }
}

/// A scripted facts provider.
final class StubFacts: WindowFactsProviding {
    var apps: [AppFact] = []
    /// nil = the CG call fails.
    var cg: [CGWindowFact]? = []
    /// nil = the liveness call fails.
    var live: Set<CGWindowID>?
    var focused: [pid_t: AXWindowFact] = [:]
    var ax: [pid_t: [AXWindowFact]] = [:]
    var failing = Set<pid_t>()
    var elementFacts: [(AXUIElement, AXWindowFact)] = []

    func runningApps() -> [AppFact] { apps }
    func app(pid: pid_t) -> AppFact? { apps.first { $0.pid == pid } }
    /// Window IDs the CG sample returns whose metadata does not parse (07-12).
    var unparsedIDs = Set<CGWindowID>()
    var spaces: SpaceSnapshot?
    func cgSample() -> CGSample? {
        guard let rows = cg else { return nil }
        return CGSample(stamp: EvidenceClock.next(), ids: Set(rows.map { $0.id }).union(unparsedIDs), rows: rows)
    }
    func liveWindowIDs() -> (ids: Set<CGWindowID>, stamp: UInt64)? {
        guard let live = live, !live.isEmpty else { return nil }
        return (live, EvidenceClock.next())
    }
    /// Runs between the CG and the Space sample of a scan.
    var betweenSamples: (() -> Void)?
    func spaceSnapshot() -> SpaceSnapshot? {
        if let event = betweenSamples { betweenSamples = nil; event() }
        return spaces
    }
    func focusedWindow(of pid: pid_t) -> AXWindowFact? { focused[pid] }
    /// Windows deep discovery finds per app (other Spaces); calls are recorded.
    var discoverable: [pid_t: [AXWindowFact]] = [:]
    private(set) var discoveryCalls: [pid_t] = []
    func discoverWindows(of app: AppFact, excluding: Set<CGWindowID>) -> [AXWindowFact] {
        discoveryCalls.append(app.pid)
        return (discoverable[app.pid] ?? []).filter { !excluding.contains($0.id) }
    }
    /// Runs inside the AX sweep of a scan: after its CG and Space samples, before its result is delivered.
    var duringSweep: (() -> Void)?
    func axWindows(of app: AppFact) -> [AXWindowFact]? {
        if let event = duringSweep { duringSweep = nil; event() }
        return failing.contains(app.pid) ? nil : ax[app.pid] ?? []
    }
    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? {
        elementFacts.first { CFEqual($0.0, element) }?.1
    }
}
