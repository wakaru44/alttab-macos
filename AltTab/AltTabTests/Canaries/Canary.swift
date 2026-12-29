import Foundation
@testable import AltTab

/// What AltTab believes about one macOS version (08-04): `CanaryExpectations/macos-<major>.json`.
struct CanaryExpectations: Decodable {
    struct Assumption: Decodable {
        let title: String
        let depends: String
        /// Asserted values. Keys starting with `max_` or `min_` are bounds; every other key must be equal.
        let expect: [String: JSONValue]
    }

    let macos: Int
    let recorded: String
    let assumptions: [String: Assumption]

    /// The file for `major`, else the newest one with a note to confirm and copy it (an upgrade). An explicit
    /// `override` path wins (a deliberately wrong file proves the failure message). `folder`: the shipped files by default.
    static func load(major: Int, override: String? = nil, folder: URL? = nil) throws -> (CanaryExpectations, String?) {
        if let override = override {
            return (try decode(URL(fileURLWithPath: override)), "expectations overridden: \(override)")
        }
        let folder = try folder ?? shippedFolder()
        let byMajor = try files(in: folder)
        if let exact = byMajor[major] { return (try decode(exact), nil) }
        guard let newest = byMajor.keys.max(), let url = byMajor[newest] else {
            throw CanaryError.noExpectations(folder.path)
        }
        return (try decode(url), "first run on macOS \(major): checked against macos-\(newest).json; confirm the "
                + "results and copy it to macos-\(major).json")
    }

    /// `macos-<major>.json` files by major.
    static func files(in folder: URL) throws -> [Int: URL] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("macos-") && $0.pathExtension == "json" }
        return Dictionary(uniqueKeysWithValues: files.compactMap { url -> (Int, URL)? in
            Int(url.deletingPathExtension().lastPathComponent.dropFirst("macos-".count)).map { ($0, url) }
        })
    }

    static func shippedFolder() throws -> URL {
        let bundle = Bundle(for: CanaryBundleToken.self)
        guard let url = bundle.url(forResource: "CanaryExpectations", withExtension: nil) else {
            throw CanaryError.noExpectations(bundle.bundlePath)
        }
        return url
    }

    private static func decode(_ url: URL) throws -> CanaryExpectations {
        try JSONDecoder().decode(CanaryExpectations.self, from: Data(contentsOf: url))
    }
}

final class CanaryBundleToken {}

enum CanaryError: Error, CustomStringConvertible {
    case noExpectations(String)
    case unknownAssumption(String)

    var description: String {
        switch self {
        case .noExpectations(let path): return "no CanaryExpectations/macos-*.json under \(path)"
        case .unknownAssumption(let id): return "no expectation for \(id)"
        }
    }
}

/// Comparing observed values with an assumption, and the failure message contract (08-CONTEXT §4).
enum CanaryVerdict {
    /// `key: expected X, observed Y` for each value that differs; empty when the assumption holds.
    static func mismatches(expect: [String: JSONValue], observed: [String: JSONValue]) -> [String] {
        expect.keys.sorted().compactMap { key in
            let isMax = key.hasPrefix("max_"), isBound = isMax || key.hasPrefix("min_")
            let actual = observed[isBound ? String(key.dropFirst(4)) : key]
            if isBound {
                if let bound = number(expect[key]), let value = number(actual), isMax ? value <= bound : value >= bound {
                    return nil
                }
                return "\(key.dropFirst(4)): expected \(isMax ? "<=" : ">=") \(text(expect[key])), observed \(text(actual))"
            }
            return actual == expect[key] ? nil : "\(key): expected \(text(expect[key])), observed \(text(actual))"
        }
    }

    /// `MACOS CHANGED A4 (title): expected …, observed … on macOS <running>. Depends: …. Trace: <path>.`
    static func message(id: String, assumption: CanaryExpectations.Assumption, mismatches: [String],
                        expectedOn major: Int, running: String, trace: String) -> String {
        let expected = mismatches.map { $0.components(separatedBy: ", observed ")[0] }.joined(separator: "; ")
        let observed = mismatches.map { line -> String in
            let parts = line.components(separatedBy: ", observed ")
            let key = line.components(separatedBy: ":")[0]
            return "\(key)=\(parts.count > 1 ? parts[1] : "?")"
        }.joined(separator: ", ")
        return "MACOS CHANGED \(id) (\(assumption.title)): \(expected) on macOS \(major).x, observed \(observed) "
            + "on macOS \(running). Depends: \(assumption.depends). Trace: \(trace)."
    }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case .int(let int)?: return Double(int)
        case .double(let double)?: return double
        default: return nil
        }
    }

    static func text(_ value: JSONValue?) -> String {
        guard let value = value else { return "nothing" }
        switch value {
        case .string(let text): return text
        default: return value.canonical
        }
    }
}

/// The canary trace (same schema as recorder traces): a header, then one `mark` per canary with its verdict and
/// observed values (IDs and timings only). Written to `~/Library/Logs/AltTab/canary/` so a change is recorded,
/// not just asserted.
final class CanaryTrace {
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AltTab/canary", isDirectory: true)

    let url: URL
    private var seq = 0
    private let start = DispatchTime.now().uptimeNanoseconds

    init(directory: URL = CanaryTrace.defaultDirectory, header: TraceHeader) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        url = directory.appendingPathComponent("\(stamp)-canary.jsonl")
        try TraceFile.encode([.header(header)]).write(to: url)
    }

    /// `A3 pass {"goneMs":12,…}`, `A4 changed …`, `A8 skipped: <setup>`.
    func record(_ id: String, verdict: String, detail: String) {
        seq += 1
        let mark = TraceMark(seq: seq, tNs: DispatchTime.now().uptimeNanoseconds - start,
                             text: "\(id) \(verdict) \(detail)", trigger: "canary")
        guard let data = try? TraceFile.encode([.mark(mark)]), let handle = try? FileHandle(forWritingTo: url) else {
            return
        }
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    }
}
