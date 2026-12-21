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

    func testRealProvider_smoke() {
        // Runs against the real window server in the test host: must not crash, never lists the test host.
        let facts = SystemWindowFacts(accessibilityService: MockAccessibilityService())
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(facts.runningApps().contains { $0.pid == own })
        XCTAssertNil(facts.app(pid: own))
        _ = facts.cgWindows()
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
    func cgWindows() -> [CGWindowFact]? { cg }
    func liveWindowIDs() -> Set<CGWindowID>? { live }
    func focusedWindow(of pid: pid_t) -> AXWindowFact? { focused[pid] }
    func axWindows(of app: AppFact) -> [AXWindowFact]? {
        failing.contains(app.pid) ? nil : ax[app.pid] ?? []
    }
    func fact(for element: AXUIElement, pid: pid_t) -> AXWindowFact? {
        elementFacts.first { CFEqual($0.0, element) }?.1
    }
}
