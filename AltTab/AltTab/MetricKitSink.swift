import Foundation
import MetricKit

/// MetricKit diagnostics (08-06): hang, crash, CPU and disk-write exception reports that macOS delivers about AltTab
/// (usually a day later), written as JSON to `~/Library/Logs/AltTab/metrickit/`, next to the traces. All builds:
/// the reports come from real use, and they hold call stacks, no window data.
final class MetricKitSink: NSObject, MXMetricManagerSubscriber, Sendable {

    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AltTab/metrickit", isDirectory: true)

    let directory: URL

    init(directory: URL = MetricKitSink.defaultDirectory) {
        self.directory = directory
        super.init()
    }

    /// Subscribes to MetricKit; payloads arrive on a MetricKit queue.
    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads { write(payload.jsonRepresentation(), kind: "diagnostic") }
    }

    /// Writes one payload as `<iso date>-<kind>-<n>.json`; returns the file, nil when it could not be written.
    @discardableResult
    func write(_ json: Data, kind: String, date: Date = Date()) -> URL? {
        let stamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var index = 0
            var url = directory.appendingPathComponent("\(stamp)-\(kind).json")
            while FileManager.default.fileExists(atPath: url.path) {
                index += 1
                url = directory.appendingPathComponent("\(stamp)-\(kind)-\(index).json")
            }
            try json.write(to: url, options: .atomic)
            Log.metrics.notice("MetricKit \(kind, privacy: .public) written to \(url.path, privacy: .public)")
            return url
        } catch {
            Log.metrics.error("MetricKit \(kind, privacy: .public) not written: \(error.localizedDescription)")
            return nil
        }
    }
}
