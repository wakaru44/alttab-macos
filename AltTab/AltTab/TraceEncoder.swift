#if DEBUG
import Cocoa
import ApplicationServices
import CryptoKit

/// Turns live values into trace values on the recorder queue (08-02): element tokens, redacted titles, bundle IDs.
/// Not thread-safe: the recorder owns one and uses it only on its serial queue.
final class TraceEncoder {

    private let bundleID: (pid_t) -> String?
    /// The per-trace title key. Never written: equal titles match within a trace, titles cannot be recovered or
    /// linked across traces.
    private let salt = SymmetricKey(size: .bits256)
    private struct Known {
        let element: AXUIElement
        let token: String
        /// The last line that mentions it.
        var line: Int
    }
    private var tokens: [CFHashCode: [Known]] = [:]
    /// The line being built (the recorder sets it).
    var line = 0
    private var tokenCount = 0
    private var bundles: [pid_t: String] = [:]

    init(bundleID: @escaping (pid_t) -> String?) {
        self.bundleID = bundleID
    }

    // MARK: Identity and redaction

    /// The element's token (`e1`, `e2`, ...): equal elements (`CFEqual`) share one token as long as a retained line
    /// mentions them. Tokens are never reused.
    func token(_ element: AXUIElement) -> String {
        let hash = CFHash(element)
        if let index = tokens[hash]?.firstIndex(where: { CFEqual($0.element, element) }),
           let known = tokens[hash]?[index] {
            tokens[hash]?[index].line = line
            return known.token
        }
        tokenCount += 1
        let token = "e\(tokenCount)"
        tokens[hash, default: []].append(Known(element: element, token: token, line: line))
        return token
    }

    /// Releases every element that no line from `first` on mentions (08-10). Checkpoints name every element in the
    /// store, so those stay; a released element seen again gets a new token.
    func forgetElements(before first: Int) {
        tokens = tokens.compactMapValues { known in
            let kept = known.filter { $0.line >= first }
            return kept.isEmpty ? nil : kept
        }
    }

    /// How many elements it holds (tests).
    var elementCount: Int { tokens.values.reduce(0) { $0 + $1.count } }

    /// Length and a keyed hash; empty stays empty.
    func title(_ text: String) -> TraceTitle {
        guard !text.isEmpty else { return TraceTitle(len: 0, h: "") }
        let code = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: salt)
        return TraceTitle(len: text.count, h: "t:" + code.prefix(3).map { String(format: "%02x", $0) }.joined())
    }

    /// The app as a bundle ID (names are not recorded); `unbundled:<hash>` without one.
    func appName(pid: pid_t, name: String) -> String {
        if let known = bundles[pid] { return known }
        let resolved = bundleID(pid) ?? "unbundled:" + title(name).h.dropFirst(2)
        bundles[pid] = resolved
        return resolved
    }

    // MARK: Values

    func app(_ fact: AppFact) -> TraceApp {
        TraceApp(pid: fact.pid, name: appName(pid: fact.pid, name: fact.name), hidden: fact.isHidden)
    }

    func axWindow(_ fact: AXWindowFact) -> TraceAXWindow {
        TraceAXWindow(id: fact.id, pid: fact.pid, title: title(fact.title), minimized: fact.isMinimized,
                      element: token(fact.element), isWindow: fact.isWindow)
    }

    func cgRow(_ fact: CGWindowFact) -> TraceCGRow {
        TraceCGRow(id: fact.id, pid: fact.pid, layer: fact.layer, bounds: TraceRect(fact.bounds),
                   onScreen: fact.isOnScreen, alpha: fact.alpha, title: title(fact.title))
    }

    func tree(_ tree: WindowTree) -> TraceTree {
        let raw = TraceTree(tree, token: token, title: title)
        let apps = raw.apps.map {
            TraceTree.App(pid: $0.pid, name: appName(pid: $0.pid, name: $0.name), hidden: $0.hidden)
        }
        return TraceTree(excludedPID: raw.excludedPID, apps: apps, windows: raw.windows, recency: raw.recency,
                         terminated: raw.terminated, destroyed: raw.destroyed, spaces: raw.spaces)
    }

    /// Any encodable value as JSON; `.null` if it does not encode.
    static func json<T: Encodable>(_ value: T) -> JSONValue {
        (try? JSONValue(encoding: value)) ?? .null
    }

    static func pidArgs(_ pid: pid_t) -> JSONValue { .object(["pid": .int(Int64(pid))]) }

    // MARK: Lines

    func notification(_ input: TrackerInput, seq: Int, tNs: UInt64) -> TraceNotification {
        func line(_ name: TraceNotification.Name, _ pid: pid_t? = nil) -> TraceNotification {
            TraceNotification(seq: seq, tNs: tNs, name: name, pid: pid)
        }
        switch input {
        case .spaceChanged: return line(.activeSpaceDidChange)
        case .wake: return line(.didWake)
        case .screenParameters: return line(.screenParameters)
        case .activated(let pid): return line(.didActivateApplication, pid)
        case .launched(let pid, let regular):
            return TraceNotification(seq: seq, tNs: tNs, name: .didLaunchApplication, pid: pid, regular: regular)
        case .terminated(let pid): return line(.didTerminateApplication, pid)
        case .hidden(let pid, let hidden): return line(hidden ? .didHideApplication : .didUnhideApplication, pid)
        case .switcherOpened: return line(.switcherOpened)
        case .axNotification(let kind, let element, let pid):
            return TraceNotification(seq: seq, tNs: tNs, name: .axNotification, pid: pid, axName: "\(kind)",
                                     element: token(element))
        }
    }

    func switchStep(_ event: SwitchEvent, seq: Int, tNs: UInt64) -> TraceSwitch {
        switch event {
        case .requested(let window):
            return TraceSwitch(seq: seq, tNs: tNs, phase: "request", window: window.windowID, pid: window.ownerPID,
                               placement: Self.name(window.placement), element: window.axElement.map(token),
                               title: title(window.windowTitle))
        case .reported(let window, let report):
            return TraceSwitch(seq: seq, tNs: tNs, phase: "report", window: window.windowID, pid: window.ownerPID,
                               placement: Self.name(window.placement), outcome: Self.name(report.outcome),
                               landed: report.landedID, landedElement: report.element.map(token))
        }
    }

    // MARK: Names

    static func name(_ placement: Placement) -> String {
        switch placement {
        case .onCurrentSpace: return "onCurrentSpace"
        case .minimized: return "minimized"
        case .appHidden: return "appHidden"
        case .elsewhere: return "elsewhere"
        }
    }

    static func placement(_ name: String) -> Placement {
        switch name {
        case "onCurrentSpace": return .onCurrentSpace
        case "minimized": return .minimized
        case "appHidden": return .appHidden
        default: return .elsewhere
        }
    }

    static func name(_ outcome: SwitchOutcome) -> String {
        switch outcome {
        case .switched: return "switched"
        case .appOnly: return "appOnly"
        case .unverified: return "unverified"
        case .superseded: return "superseded"
        case .failed(let failure): return "failed:\(failure)"
        }
    }

    // One case per event: the switch is the event table (as `WindowTree.apply`).
    // swiftlint:disable:next cyclomatic_complexity
    static func name(_ event: WindowEvent) -> String {
        switch event {
        case .appLaunched: return "appLaunched"
        case .appTerminated: return "appTerminated"
        case .appHidden: return "appHidden"
        case .focused: return "focused"
        case .windowCreated: return "windowCreated"
        case .windowChanged: return "windowChanged"
        case .elementDestroyed: return "elementDestroyed"
        case .scanned: return "scanned"
        case .alive: return "alive"
        case .spaces: return "spaces"
        case .switchConfirmed: return "switchConfirmed"
        case .switchLanded: return "switchLanded"
        }
    }
}

/// Event-log lines (`DebugEventLog`) rendered from trace lines (founder answer 10). Calls and checkpoints stay
/// machine-only; Space, wake and display inputs are already logged by the tracker as text.
enum TraceEventLog {
    static func render(_ line: TraceLine) -> String? {
        switch line {
        case .notif(let notif):
            switch notif.name {
            case .activeSpaceDidChange, .didWake, .screenParameters: return nil
            case .axNotification:
                return "input ax \(notif.axName ?? "?") pid \(notif.pid ?? 0) \(notif.element ?? "")"
            default:
                return notif.pid.map { "input \(notif.name.rawValue) pid \($0)" } ?? "input \(notif.name.rawValue)"
            }
        case .switchStep(let step):
            if step.phase == "request" {
                return "switch request \(step.window) pid \(step.pid) \(step.placement) \(step.element ?? "no element")"
            }
            let landed = step.landed.map { $0 == step.window ? "" : " landed \($0)" } ?? ""
            return "switch report \(step.window): \(step.outcome ?? "?")\(landed)"
        case .mark(let mark):
            return "MARK \(mark.trigger ?? "note"): \(mark.text)"
        case .header, .checkpoint, .call, .event:
            return nil
        }
    }
}

/// gzip (RFC 1952) around raw DEFLATE from Foundation, plus the reverse for tests and replay of saved traces.
enum Gzip {
    static func compress(_ data: Data) -> Data? {
        guard let deflated = try? (data as NSData).compressed(using: .zlib) as Data else { return nil }
        var out = Data([0x1F, 0x8B, 0x08, 0, 0, 0, 0, 0, 0, 0x03])
        out += deflated
        out += littleEndian(crc32(data))
        out += littleEndian(UInt32(truncatingIfNeeded: data.count))
        return out
    }

    /// Single-member gzip without optional header fields (what `compress` writes).
    static func decompress(_ data: Data) -> Data? {
        guard data.count > 18, data[data.startIndex] == 0x1F, data[data.startIndex + 1] == 0x8B,
              data[data.startIndex + 3] == 0 else { return nil }
        let body = data.subdata(in: (data.startIndex + 10)..<(data.endIndex - 8))
        return try? (body as NSData).decompressed(using: .zlib) as Data
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }

    private static func littleEndian(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8(value >> 24)])
    }
}

extension TraceHeader {
    /// The header of a trace recorded on this machine now.
    static func current(spi: [String: Bool]) -> TraceHeader {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        var model = [CChar](repeating: 0, count: 256)
        var size = model.count
        let hardware = sysctlbyname("hw.model", &model, &size, nil, 0) == 0
            ? String(bytes: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, encoding: .utf8) : nil
        return TraceHeader(source: "recorded", build: "\(version) (\(build)) Debug",
                           macos: ProcessInfo.processInfo.operatingSystemVersionString, hardware: hardware,
                           displays: NSScreen.screens.map { TraceRect($0.frame) },
                           tcc: ["ax": AXIsProcessTrusted(), "screen": CGPreflightScreenCaptureAccess()], spi: spi)
    }
}
#endif
