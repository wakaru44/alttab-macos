import Foundation
@testable import AltTab

/// A virtual clock that drains one serial executor (08-01). Every lane (main, tracker, liveness, switch) runs on it,
/// so real tracker and switcher code replays in one deterministic order: by due time, then by when it was scheduled.
/// Time is nanoseconds since the trace started; it only moves forward.
final class VirtualScheduler: Scheduling {

    private struct Task {
        let due: UInt64
        let order: Int
        let work: () -> Void
    }

    /// Virtual now, nanoseconds since the trace started.
    private(set) var nowNs: UInt64
    private var tasks: [Task] = []
    private var scheduled = 0
    /// Where `now()` starts; fixed, so logs read the same on every run.
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)

    init(startNs: UInt64 = 0) {
        nowNs = startNs
    }

    static func nanoseconds(_ interval: TimeInterval) -> UInt64 {
        UInt64(max(0, (interval * 1e9).rounded()))
    }

    // MARK: Scheduling

    func now() -> Date {
        origin.addingTimeInterval(Double(nowNs) / 1e9)
    }

    /// Called after a sleep moved virtual time: in the app, main keeps running while a switch lane sleeps, so replay
    /// delivers inputs that fall inside the sleep here (a newer switch request superseding a polling one).
    var onSleep: ((UInt64) -> Void)?

    /// A blocking sleep on a real lane; here it moves virtual time (switch polls).
    func sleep(_ interval: TimeInterval) {
        nowNs += Self.nanoseconds(interval)
        onSleep?(nowNs)
    }

    func executor(_ lane: SchedulerLane) -> WorkExecutor {
        { [weak self] work in self?.enqueue(after: 0, work) }
    }

    func after(_ delay: TimeInterval, on lane: SchedulerLane) -> WorkExecutor {
        { [weak self] work in self?.enqueue(after: Self.nanoseconds(delay), work) }
    }

    // MARK: Driving

    /// Moves virtual time forward to `time` (never back): replay serves an answer when macOS gave it.
    func advance(to time: UInt64) {
        nowNs = max(nowNs, time)
    }

    /// The earliest due time of pending work strictly after `time`, if any.
    func nextDue(after time: UInt64) -> UInt64? {
        tasks.lazy.map { $0.due }.filter { $0 > time }.min()
    }

    var isIdle: Bool { tasks.isEmpty }

    /// Runs every task due at or before `time` (work they schedule included), then sets now to `time` unless work
    /// slept past it. Returns false if `maxSteps` ran out (a runaway loop).
    @discardableResult
    func run(until time: UInt64, maxSteps: Int = 100_000) -> Bool {
        var steps = 0
        while let index = nextIndex(), tasks[index].due <= time {
            guard steps < maxSteps else { return false }
            steps += 1
            let task = tasks.remove(at: index)
            nowNs = max(nowNs, task.due)
            task.work()
        }
        nowNs = max(nowNs, time)
        return true
    }

    /// Runs everything pending, however far in the future. Returns false on a runaway loop.
    @discardableResult
    func drain(maxSteps: Int = 100_000) -> Bool {
        var steps = 0
        while let index = nextIndex() {
            guard steps < maxSteps else { return false }
            steps += 1
            let task = tasks.remove(at: index)
            nowNs = max(nowNs, task.due)
            task.work()
        }
        return true
    }

    private func enqueue(after delay: UInt64, _ work: @escaping () -> Void) {
        scheduled += 1
        tasks.append(Task(due: nowNs + delay, order: scheduled, work: work))
    }

    private func nextIndex() -> Int? {
        tasks.indices.min { (tasks[$0].due, tasks[$0].order) < (tasks[$1].due, tasks[$1].order) }
    }
}
