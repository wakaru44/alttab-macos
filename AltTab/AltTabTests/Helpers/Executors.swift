@testable import AltTab

/// Executors for tests.
enum Executors {
    /// Runs work inline.
    static let immediate: WorkExecutor = { $0() }
}

/// Holds work until the test releases it (worker results, main-queue hops).
final class ManualExecutor {
    private(set) var pending: [() -> Void] = []
    lazy var executor: WorkExecutor = { [weak self] work in self?.pending.append(work) }

    func runAll() {
        let work = pending
        pending.removeAll()
        work.forEach { $0() }
    }
}
