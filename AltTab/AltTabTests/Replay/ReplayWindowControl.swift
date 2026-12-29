import Cocoa
import ApplicationServices
@testable import AltTab

/// The window-control seam answered from a trace (08-02). Writes (unhide, activate, reopen, unminimize, front,
/// make-key, raise, restore) are answered too and listed in `writes`, so a fixture can assert the switch sequence
/// (founder answer 5) or "no write after supersede" without a hand double.
final class ReplayWindowControl: WindowControlling {

    static let writeFunctions: Set<String> = ["unhide", "activate", "reopen", "unminimize", "frontProcess", "makeKey",
                                              "raise", "restoreFront"]

    private let answers: ReplayAnswers
    private let elements: ReplayElements
    /// Every write our code made, `fn` only, in order.
    private(set) var writes: [String] = []
    /// Writes per switch: a switch starts with `isRunning(pid)` (after its entry ticket check), so writes go to the
    /// newest segment. Overlapping switches (a supersede) report out of order; segments keep writes with their switch.
    private(set) var segments: [(pid: pid_t, writes: [String])] = []
    private var claimed = Set<Int>()

    /// The writes of the oldest unclaimed switch of `pid` (`[]` when it wrote nothing, e.g. superseded at entry).
    func claimWrites(pid: pid_t) -> [String] {
        guard let index = segments.indices.first(where: { !claimed.contains($0) && segments[$0].pid == pid })
        else { return [] }
        claimed.insert(index)
        return segments[index].writes
    }

    init(answers: ReplayAnswers, elements: ReplayElements) {
        self.answers = answers
        self.elements = elements
    }

    private func value<T: Decodable>(_ fn: String, _ args: JSONValue?, as type: T.Type) -> T? {
        if Self.writeFunctions.contains(fn) {
            writes.append(fn)
            if !segments.isEmpty { segments[segments.count - 1].writes.append(fn) }
        }
        return answers.decoded("control", fn, args, as: type)
    }

    private func flag(_ fn: String, _ args: JSONValue?) -> Bool { value(fn, args, as: Bool.self) ?? false }

    private static func pid(_ pid: pid_t) -> JSONValue { .object(["pid": .int(Int64(pid))]) }

    private func element(_ element: AXUIElement) -> JSONValue {
        .object(["element": .string(elements.token(element) ?? "unknown")])
    }

    private static func window(_ id: CGWindowID, _ pid: pid_t) -> JSONValue {
        .object(["window": .int(Int64(id)), "pid": .int(Int64(pid))])
    }

    func isRunning(_ pid: pid_t) -> Bool {
        segments.append((pid, []))
        answers.beginAttempt()
        return flag("isRunning", Self.pid(pid))
    }
    func isAppHidden(_ pid: pid_t) -> Bool { flag("isAppHidden", Self.pid(pid)) }
    @discardableResult func unhide(_ pid: pid_t) -> Bool { flag("unhide", Self.pid(pid)) }
    func activate(_ pid: pid_t) -> Bool { flag("activate", Self.pid(pid)) }
    /// The deferred activation behind `stillWanted` happened (or not) in the recorded session; replay only answers.
    func reopen(_ pid: pid_t, stillWanted: @escaping () -> Bool) -> Bool { flag("reopen", Self.pid(pid)) }

    func acquireElement(for windowID: CGWindowID, pid: pid_t) -> AXUIElement? {
        value("acquireElement", Self.window(windowID, pid), as: String.self).map(elements.element)
    }

    func windowID(of element: AXUIElement) -> CGWindowID? {
        value("windowID", self.element(element), as: UInt32.self)
    }

    func elementPID(_ element: AXUIElement) -> pid_t? {
        value("elementPID", self.element(element), as: Int32.self)
    }

    func isMinimized(_ element: AXUIElement) -> Bool { flag("isMinimized", self.element(element)) }
    func unminimize(_ element: AXUIElement) -> Bool { flag("unminimize", self.element(element)) }

    func frontProcess(_ windowID: CGWindowID, pid: pid_t) -> FocusAttempt {
        guard let result = value("frontProcess", Self.window(windowID, pid), as: JSONValue.self),
              case .object(let fields) = result, case .string(let detail)? = fields["ran"] else { return .unavailable }
        return .ran(detail: detail)
    }

    func makeKey(_ windowID: CGWindowID, pid: pid_t) -> String {
        value("makeKey", Self.window(windowID, pid), as: String.self) ?? ""
    }

    @discardableResult func raise(_ element: AXUIElement) -> Bool { flag("raise", self.element(element)) }

    func observe(_ windowID: CGWindowID, pid: pid_t) -> SwitchObservation {
        value("observe", Self.window(windowID, pid), as: TraceObservation.self)?.observation
            ?? SwitchObservation(frontPID: nil, focusedWindow: nil, mainWindow: nil, onScreen: false, covered: false)
    }

    func inputContext(windowID: CGWindowID) -> String {
        value("inputContext", .object(["window": .int(Int64(windowID))]), as: String.self) ?? ""
    }

    func activeSpace() -> UInt64? { value("activeSpace", nil, as: UInt64.self) }

    func restoreFront(_ pid: pid_t, ofSpace space: UInt64) -> Int32? {
        value("restoreFront", .object(["pid": .int(Int64(pid)), "space": .int(Int64(space))]), as: Int32.self)
    }
}
