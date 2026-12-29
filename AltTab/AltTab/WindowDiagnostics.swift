#if DEBUG
import Cocoa

/// Debug-only runtime evidence (07-05): on every switcher open, the store and what CGWindowList says, written
/// as JSON to `~/Library/Logs/AltTab/store.json` (overwritten, owner-only: it holds window titles). Lets a real
/// session show why a window is or is not listed.
/// Compiled out of Release builds.
enum WindowDiagnostics {

    static let defaultURL = PrivateLogFile.directory.appendingPathComponent("store.json")

    /// Gathers the CG rows and writes the dump on a utility queue: never on the hotkey path.
    static func dump(store: WindowStore, facts: WindowFactsProviding, to url: URL = defaultURL) {
        // The store reads under its lock; the facts are read-only after init (the tracker reads them from its own
        // queues the same way).
        DispatchQueue.global(qos: .utility).asyncHandOff {
            let report = makeReport(tree: store.snapshot, cgRows: facts.cgSample()?.rows,
                                    runningApps: facts.runningApps(), date: Date())
            guard let data = try? JSONSerialization.data(withJSONObject: report,
                                                         options: [.prettyPrinted, .sortedKeys]) else { return }
            PrivateLogFile(url: url).replace(with: data)
        }
    }

    /// The report: store apps, windows (recency order) and, for every layer-0 CG row of a running regular app,
    /// whether it is in the store and, if not, why a candidate would be rejected. Pure (tests).
    static func makeReport(tree: WindowTree, cgRows: [CGWindowFact]?, runningApps: [AppFact],
                           date: Date) -> [String: Any] {
        let windows: [[String: Any]] = tree.recency.compactMap { id in
            guard let node = tree.windows[id] else { return nil }
            return [
                "id": Int(id), "pid": Int(node.pid), "app": tree.apps[node.pid]?.name ?? "?",
                "title": node.title,
                "membership": node.membership.element == nil ? "candidate" : "confirmed",
                "placement": tree.placement(of: id).map { "\($0)" } ?? "?",
                "bounds": [node.bounds.origin.x, node.bounds.origin.y, node.bounds.width, node.bounds.height]
            ]
        }
        let apps: [[String: Any]] = tree.apps.values.sorted { $0.pid < $1.pid }.map {
            ["pid": Int($0.pid), "name": $0.name, "hidden": $0.isHidden]
        }
        var report: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: date),
            "apps": apps, "windows": windows, "recency": tree.recency.map { Int($0) },
            "runningRegularApps": runningApps.map { ["pid": Int($0.pid), "name": $0.name] }
        ]
        guard let rows = cgRows else {
            report["cg"] = "CGWindowListCopyWindowInfo failed"
            return report
        }
        let regular = Dictionary(runningApps.map { ($0.pid, $0.name) }, uniquingKeysWith: { first, _ in first })
        let namesAvailable = WindowTree.namesAvailable(in: rows)
        report["cgNamesAvailable"] = namesAvailable
        let regularRows = rows.filter { regular[$0.pid] != nil && $0.layer == 0 }
        report["cgRowsOfRegularApps"] = regularRows.map { row -> [String: Any] in
            var entry: [String: Any] = [
                "id": Int(row.id), "pid": Int(row.pid), "app": regular[row.pid] ?? "?", "title": row.title,
                "onScreen": row.isOnScreen, "size": [row.bounds.width, row.bounds.height],
                "inStore": tree.windows[row.id] != nil
            ]
            if tree.windows[row.id] == nil {
                // As judged for an app whose AX answered (the usual case after the grant).
                entry["candidateRejection"] = WindowTree.candidateRejection(row, axAnswered: true,
                                                                             namesAvailable: namesAvailable)
                    ?? "none (would be admitted at the next scan)"
            }
            return entry
        }
        return report
    }
}
#endif
