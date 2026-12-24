import CoreGraphics
import Foundation

/// Bookkeeping of switch requests (07-11), thread-safe: the newest request supersedes older ones (generation),
/// except that a request for the window already in flight joins it as a retry: its completion waits for the same
/// outcome and it asks the running switch for one more round (a "nudge").
final class SwitchRequests {

    private let lock = NSLock()
    private var generation = 0
    private var inFlight: (windowID: CGWindowID, ticket: Int)?
    private var pending: [Int: [(SwitchOutcome) -> Void]] = [:]
    private var nudges: [Int: Int] = [:]

    /// The newest ticket.
    var current: Int { lock.withLock { generation } }

    func isCurrent(_ ticket: Int) -> Bool { current == ticket }

    /// Joins the in-flight request for `windowID`; returns its ticket, or nil when none is in flight for it.
    func join(_ windowID: CGWindowID, completion: @escaping (SwitchOutcome) -> Void) -> Int? {
        lock.withLock {
            guard let request = inFlight, request.windowID == windowID else { return nil }
            pending[request.ticket, default: []].append(completion)
            nudges[request.ticket, default: 0] += 1
            return request.ticket
        }
    }

    /// Starts a new request (superseding any other) and returns its ticket.
    func begin(_ windowID: CGWindowID, completion: @escaping (SwitchOutcome) -> Void) -> Int {
        lock.withLock {
            generation += 1
            inFlight = (windowID, generation)
            pending[generation] = [completion]
            return generation
        }
    }

    /// Ends a request; returns every completion waiting for its outcome.
    func finish(_ ticket: Int) -> [(SwitchOutcome) -> Void] {
        lock.withLock {
            if inFlight?.ticket == ticket { inFlight = nil }
            nudges[ticket] = nil
            return pending.removeValue(forKey: ticket) ?? []
        }
    }

    /// Takes one pending re-press of `ticket`, if any.
    func consumeNudge(_ ticket: Int) -> Bool {
        lock.withLock {
            guard let count = nudges[ticket], count > 0 else { return false }
            nudges[ticket] = count - 1
            return true
        }
    }
}
