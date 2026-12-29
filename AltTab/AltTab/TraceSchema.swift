#if DEBUG
import Foundation

// MARK: - Trace schema v1 (08-01, ADR 0005)

// A trace is JSONL: one `TraceLine` per line, each with `"v": 1` and a `"kind"`. The JSON Schema twin is
// `docs/trace/trace-schema-v1.json`. Debug builds only: Release compiles none of it.

/// Why a trace could not be read.
enum TraceError: Error, Equatable {
    case unsupportedVersion(Int)
    case unknownKind(String)
    case badLine(Int, String)
}

/// One line of a trace.
enum TraceLine {
    static let version = 1

    case header(TraceHeader)
    case checkpoint(TraceCheckpoint)
    case call(TraceCall)
    case notif(TraceNotification)
    case mark(TraceMark)
    case event(TraceEventDigest)
    case switchStep(TraceSwitch)

    var kind: String {
        switch self {
        case .header: return "header"
        case .checkpoint: return "checkpoint"
        case .call: return "call"
        case .notif: return "notif"
        case .mark: return "mark"
        case .event: return "event"
        case .switchStep: return "switch"
        }
    }
}

extension TraceLine: Codable {
    private enum CodingKeys: String, CodingKey { case version = "v", kind }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == Self.version else { throw TraceError.unsupportedVersion(version) }
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "header": self = .header(try TraceHeader(from: decoder))
        case "checkpoint": self = .checkpoint(try TraceCheckpoint(from: decoder))
        case "call": self = .call(try TraceCall(from: decoder))
        case "notif": self = .notif(try TraceNotification(from: decoder))
        case "mark": self = .mark(try TraceMark(from: decoder))
        case "event": self = .event(try TraceEventDigest(from: decoder))
        case "switch": self = .switchStep(try TraceSwitch(from: decoder))
        default: throw TraceError.unknownKind(kind)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(kind, forKey: .kind)
        switch self {
        case .header(let line): try line.encode(to: encoder)
        case .checkpoint(let line): try line.encode(to: encoder)
        case .call(let line): try line.encode(to: encoder)
        case .notif(let line): try line.encode(to: encoder)
        case .mark(let line): try line.encode(to: encoder)
        case .event(let line): try line.encode(to: encoder)
        case .switchStep(let line): try line.encode(to: encoder)
        }
    }
}

/// Reads and writes whole traces (JSONL).
enum TraceFile {
    static func decode(_ data: Data) throws -> [TraceLine] {
        guard let text = String(data: data, encoding: .utf8) else { throw TraceError.badLine(0, "not UTF-8") }
        let decoder = JSONDecoder()
        return try text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .compactMap { index, line -> TraceLine? in
                guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                do {
                    return try decoder.decode(TraceLine.self, from: Data(line.utf8))
                } catch let error as TraceError {
                    throw error
                } catch {
                    throw TraceError.badLine(index + 1, "\(error)")
                }
            }
    }

    static func encode(_ lines: [TraceLine]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = Data()
        for line in lines {
            data.append(try encoder.encode(line))
            data.append(0x0A)
        }
        return data
    }
}

// MARK: - Lines

/// Where and how a trace was made. Every field but `source` is optional (reconstructed traces lack most).
struct TraceHeader: Codable, Equatable {
    /// `recorded` (the app's recorder), `reconstructed` (lifted from logs or written from a bug report) or `canary`
    /// (a live canary run, 08-04).
    let source: String
    var git: String?
    var build: String?
    var macos: String?
    var hardware: String?
    var displays: [TraceRect]?
    /// TCC grants at start: `ax`, `screen`.
    var tcc: [String: Bool]?
    /// Each SPI symbol and whether `dlsym` found it.
    var spi: [String: Bool]?
    var note: String?
}

/// One seam call: what our code asked and what macOS answered.
struct TraceCall: Codable, Equatable {
    let seq: Int
    /// Nanoseconds since the trace started (mach continuous time in recorded traces).
    let tNs: UInt64
    /// `facts`, `control`, `observers` or `workspace`.
    let seam: String
    /// The seam function (`fn` in JSON).
    let function: String
    var args: JSONValue?
    var result: JSONValue?
    /// The raw `AXError` / `CGError` / `OSStatus`, never a mapped Bool.
    var err: Int32?
    var durUs: UInt64?
    var thread: String?
    /// Fixtures only (08-08): this answer exists only once our code has made the control call named here, function and
    /// target (`raise:e17`, `makeKey:53732`). It is macOS's reaction to a step the recorded run never took. The
    /// recorder never writes it.
    var after: String?

    private enum CodingKeys: String, CodingKey {
        case seq, tNs = "t_ns", seam, function = "fn", args, result, err, durUs = "dur_us", thread, after
    }
}

/// A workspace, app or AX notification as it arrived.
struct TraceNotification: Codable, Equatable {
    enum Name: String, Codable {
        case activeSpaceDidChange, didWake, screenParameters
        case didActivateApplication, didLaunchApplication, didTerminateApplication
        case didHideApplication, didUnhideApplication
        /// The switcher opened (the liveness pass runs).
        case switcherOpened
        /// An AX notification of an observed app (`ax` in JSON): `axName` names it, `element` is the element's token.
        case axNotification = "ax"
    }

    let seq: Int
    let tNs: UInt64
    let name: Name
    var pid: Int32?
    /// Launches: whether the app is a regular (Dock) app.
    var regular: Bool?
    /// The AX notification (`ax` in JSON), e.g. `windowCreated`.
    var axName: String?
    var element: String?

    private enum CodingKeys: String, CodingKey { case seq, tNs = "t_ns", name, pid, regular, axName = "ax", element }
}

/// A founder note or an auto-save trigger.
struct TraceMark: Codable, Equatable {
    let seq: Int
    let tNs: UInt64
    let text: String
    var trigger: String?

    private enum CodingKeys: String, CodingKey { case seq, tNs = "t_ns", text, trigger }
}

/// A `WindowEvent` sent to the store, and the store right after it.
struct TraceEventDigest: Codable, Equatable {
    let seq: Int
    let tNs: UInt64
    let event: String
    let windows: [UInt32]
    let recency: [UInt32]

    private enum CodingKeys: String, CodingKey { case seq, tNs = "t_ns", event, windows, recency }
}

/// A switch request (the window as the switcher saw it) or its report (the observed outcome).
struct TraceSwitch: Codable, Equatable {
    let seq: Int
    let tNs: UInt64
    /// `request` or `report`.
    let phase: String
    let window: UInt32
    let pid: Int32
    /// `onCurrentSpace`, `minimized`, `appHidden` or `elsewhere` (the cached placement).
    let placement: String
    var element: String?
    var title: TraceTitle?
    /// Reports: `switched`, `appOnly`, `unverified`, `superseded`, `failed:<reason>`.
    var outcome: String?
    var landed: UInt32?
    var landedElement: String?

    private enum CodingKeys: String, CodingKey {
        case seq, tNs = "t_ns", phase, window, pid, placement, element, title, outcome, landed, landedElement
    }
}

// MARK: - Values

/// A frame, `[x, y, width, height]`.
struct TraceRect: Codable, Equatable {
    let rect: CGRect

    init(_ rect: CGRect) { self.rect = rect }

    init(from decoder: Decoder) throws {
        let values = try [Double](from: decoder)
        guard values.count == 4 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "rect needs 4"))
        }
        rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    func encode(to encoder: Encoder) throws {
        try [rect.origin.x, rect.origin.y, rect.width, rect.height].map(Double.init).encode(to: encoder)
    }
}

/// A redacted window title: its length and a keyed hash, so equality within one trace survives and the text does
/// not. Empty stays empty (no Screen Recording: CG strips names).
struct TraceTitle: Codable, Equatable {
    let len: Int
    let h: String // swiftlint:disable:this identifier_name

    /// What replay uses as the title: the hash, or "" for an empty title.
    var text: String { len == 0 ? "" : h }
}

/// Any JSON value (call arguments and results).
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null
        } else if let value = try? container.decode(Bool.self) { self = .bool(value)
        } else if let value = try? container.decode(Int64.self) { self = .int(value)
        } else if let value = try? container.decode(Double.self) { self = .double(value)
        } else if let value = try? container.decode(String.self) { self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) { self = .array(value)
        } else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Any `Encodable` as a JSON value (through `JSONSerialization`: no failed decode attempts per node).
    init<T: Encodable>(encoding value: T) throws {
        let data = try JSONEncoder().encode(value)
        self = JSONValue(any: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    /// A `JSONSerialization` object as a JSON value.
    init(any value: Any) {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.int64Value)
            }
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map(JSONValue.init(any:)))
        case let object as [String: Any]: self = .object(object.mapValues(JSONValue.init(any:)))
        default: self = .null
        }
    }

    /// This value as a `Decodable` type.
    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: JSONEncoder().encode(self))
    }

    /// Canonical text (sorted keys): call matching keys on it.
    var canonical: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}
#endif
