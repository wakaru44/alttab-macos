import Cocoa

/// AltTab's window model as seen by its users: events in, ordered windows out (ARCH-DEEPEN C1).
/// Reads and sends are memory-only and thread-safe: the hotkey path reads without IPC.
protocol WindowStoring: AnyObject {
    /// Every switchable window: recency across apps, minimized last.
    func orderedWindows() -> [WindowInfo]
    /// Applies one event. Returns the PID of an app to rescan (a destroyed element), else nil.
    @discardableResult
    func send(_ event: WindowEvent) -> pid_t?
}

/// The one owner of the `WindowTree`. A lock guards it; every critical section is a pure reducer step or a read,
/// never IPC. Tells listeners which windows died so caches (thumbnails) do not need a keep-set of their own.
final class WindowStore: WindowStoring {

    /// Called after a send that removed windows, outside the lock, on the sender's thread.
    var onWindowsRemoved: ((Set<CGWindowID>) -> Void)?

    private var tree: WindowTree
    private let lock = NSLock()

    /// - Parameter excludedPID: never tracked (AltTab itself by default).
    init(excludedPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        tree = WindowTree(excludedPID: excludedPID)
    }

    func orderedWindows() -> [WindowInfo] {
        lock.lock()
        defer { lock.unlock() }
        return tree.orderedWindows()
    }

    @discardableResult
    func send(_ event: WindowEvent) -> pid_t? {
        lock.lock()
        let before = Set(tree.windows.keys)
        let rescan = tree.apply(event)
        let removed = before.subtracting(tree.windows.keys)
        lock.unlock()
        if !removed.isEmpty { onWindowsRemoved?(removed) }
        return rescan
    }

    /// A copy of the tree (tests and diagnostics).
    var snapshot: WindowTree {
        lock.lock()
        defer { lock.unlock() }
        return tree
    }
}
