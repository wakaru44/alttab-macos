@testable import AltTab

/// Executors for SwitcherViewModel tests.
enum Executors {
    /// Runs work inline: activate() completes synchronously, as before 06-03.
    static let immediate: SwitcherViewModel.Executor = { $0() }
}

/// Holds background work until the test releases it (simulates a slow window collection).
final class ManualExecutor {
    private(set) var pending: [() -> Void] = []
    lazy var executor: SwitcherViewModel.Executor = { [unowned self] work in self.pending.append(work) }

    func runAll() {
        let work = pending
        pending.removeAll()
        work.forEach { $0() }
    }
}
