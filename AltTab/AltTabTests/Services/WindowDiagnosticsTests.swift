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
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alttab-store-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("store.json")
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
    }

    // MARK: 08-10 (Codex review 3, M8): files that can hold titles are private and bounded

    private func mode(_ url: URL) -> Int? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue
    }

    func testDiagnosticsLiveInTheUsersOwnFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for url in [WindowDiagnostics.defaultURL, DebugEventLog.file.url] {
            XCTAssertTrue(url.path.hasPrefix(home + "/Library/Logs/AltTab/"), url.path)
        }
    }

    func testPrivateLogFile_ownerOnly_evenWhenItExistedOpen_andRotatesOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alttab-log-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o755])
        let url = folder.appendingPathComponent("events.log")
        FileManager.default.createFile(atPath: url.path, contents: Data("old\n".utf8),
                                       attributes: [.posixPermissions: 0o644])
        let log = PrivateLogFile(url: url, maxBytes: 12)
        log.append(Data("one\n".utf8))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "old\none\n")
        XCTAssertEqual(mode(url), 0o600)
        XCTAssertEqual(mode(folder), 0o700)

        log.append(Data("rotated\n".utf8))
        XCTAssertEqual(try String(contentsOf: log.previous, encoding: .utf8), "old\none\n")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "rotated\n")
        XCTAssertEqual(mode(url), 0o600)

        let store = PrivateLogFile(url: folder.appendingPathComponent("store.json"))
        store.replace(with: Data("{}".utf8))
        XCTAssertEqual(mode(store.url), 0o600)
    }

    func testPrivateLogFile_neverWritesThroughALink() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alttab-log-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent("target"), link = folder.appendingPathComponent("events.log")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        PrivateLogFile(url: link).append(Data("title".utf8))
        XCTAssertEqual(try Data(contentsOf: target).count, 0)
    }
}
