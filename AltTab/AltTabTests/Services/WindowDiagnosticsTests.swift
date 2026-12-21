import XCTest
@testable import AltTab

/// The Debug-only store dump (07-05): store contents plus the CG verdict for every regular-app window.
final class WindowDiagnosticsTests: XCTestCase {

    private func tree() -> WindowTree {
        var tree = WindowTree(excludedPID: 1)
        tree.apply(.scanned(TreeFacts.scan(
            [AppScan(app: TreeFacts.app(10, name: "Editor"), axWindows: [TreeFacts.ax(1, pid: 10, title: "Doc")])],
            cg: [TreeFacts.cg(1, pid: 10, title: "Doc"), TreeFacts.cg(7, pid: 10, onScreen: false, title: "Other")])))
        return tree
    }

    func testReport_listsStoreWindowsAndCGVerdicts() throws {
        let rows = [TreeFacts.cg(1, pid: 10, title: "Doc"), TreeFacts.cg(7, pid: 10, onScreen: false, title: "Other"),
                    TreeFacts.cg(9, pid: 10, onScreen: false, size: 500), TreeFacts.cg(5, pid: 99, title: "agent")]
        let report = WindowDiagnostics.makeReport(tree: tree(), cgRows: rows,
                                                  runningApps: [TreeFacts.app(10, name: "Editor")], date: Date())
        let windows = try XCTUnwrap(report["windows"] as? [[String: Any]])
        XCTAssertEqual(windows.map { $0["id"] as? Int }, [1, 7])
        XCTAssertEqual(windows.map { $0["membership"] as? String }, ["confirmed", "candidate"])
        XCTAssertEqual(windows.last?["placement"] as? String, "elsewhere")

        let cg = try XCTUnwrap(report["cgRowsOfRegularApps"] as? [[String: Any]])
        XCTAssertEqual(cg.map { $0["id"] as? Int }, [1, 7, 9], "rows of non-regular apps are left out")
        XCTAssertEqual(cg.last?["candidateRejection"] as? String, "untitled while names are available")
        XCTAssertNil(cg.first?["candidateRejection"])
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: report))
    }

    func testReport_failedCGCall_isReported() {
        let report = WindowDiagnostics.makeReport(tree: tree(), cgRows: nil, runningApps: [], date: Date())
        XCTAssertEqual(report["cg"] as? String, "CGWindowListCopyWindowInfo failed")
    }

    func testDump_writesJSONFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("alttab-store-test-\(UUID()).json")
        let store = WindowStore(excludedPID: 1)
        store.send(.appLaunched(TreeFacts.app(10)))
        store.send(.windowCreated(TreeFacts.ax(1, pid: 10)))
        let facts = StubFacts()
        facts.apps = [TreeFacts.app(10)]
        facts.cg = [TreeFacts.cg(1, pid: 10)]
        WindowDiagnostics.dump(store: store, facts: facts, to: url)
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: url.path) && Date() < deadline { usleep(10_000) }
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        XCTAssertEqual(object?["recency"] as? [Int], [1])
        try? FileManager.default.removeItem(at: url)
    }
}
