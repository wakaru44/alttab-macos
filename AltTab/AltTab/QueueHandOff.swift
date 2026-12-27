import Foundation

// MARK: - The queue boundary (08-05, strict concurrency)
//
// AltTab's threading model is thread confinement on serial queues (07-CONTEXT, 07-12): the tracker's AX queue,
// the liveness queue, the switch queue, the recorder queue and main. Work moves between them as closures through
// `WorkExecutor` and `DispatchQueue`; each closure runs on exactly one queue, and the state it touches belongs to
// that queue (or is behind a lock: `WindowStore`, `EvidenceClock`, `SwitchRequests`). The compiler cannot see
// that confinement, so the hand-off is the one place where a closure is declared Sendable without proof. It is
// the claim `make sanitize` (Thread Sanitizer over the whole suite) checks.

/// A closure handed to exactly one queue. `@unchecked`: see the file comment.
struct QueueHandOff<Work>: @unchecked Sendable {
    let work: Work
}

extension DispatchQueue {
    /// `async` for work confined to this queue once it runs (the hand-off, see above).
    func asyncHandOff(_ work: @escaping () -> Void) {
        let handOff = QueueHandOff(work: work)
        async { handOff.work() }
    }

    /// `asyncAfter` for work confined to this queue once it runs.
    func asyncAfterHandOff(deadline: DispatchTime, _ work: @escaping () -> Void) {
        let handOff = QueueHandOff(work: work)
        asyncAfter(deadline: deadline) { handOff.work() }
    }
}

extension Timer {
    /// A repeating or one-shot timer on the current run loop (main, for every caller); its block is confined there.
    @discardableResult
    static func scheduledHandOff(withTimeInterval interval: TimeInterval, repeats: Bool,
                                 block: @escaping (Timer) -> Void) -> Timer {
        let handOff = QueueHandOff(work: block)
        return scheduledTimer(withTimeInterval: interval, repeats: repeats) { handOff.work($0) }
    }
}

/// `kAXTrustedCheckOptionPrompt` is a C global `var` (not concurrency-safe to reference); its documented value.
let axTrustedCheckOptionPrompt = "AXTrustedCheckOptionPrompt"

extension NotificationCenter {
    /// Observes on the main queue; the block is main-confined (the tracker's notification handlers).
    func addMainObserver(forName name: Notification.Name, object: Any? = nil,
                         using block: @escaping (Notification) -> Void) -> NSObjectProtocol {
        let handOff = QueueHandOff(work: block)
        return addObserver(forName: name, object: object, queue: .main) { handOff.work($0) }
    }
}
