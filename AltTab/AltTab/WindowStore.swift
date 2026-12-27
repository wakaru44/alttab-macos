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
    /// Called after every send with the event and the tree it produced, outside the lock (Debug trace, 08-02).
    var onApplied: ((WindowEvent, WindowTree) -> Void)?

    private var tree: WindowTree
    private let lock = NSLock()
    private let clock: EvidenceClock

    /// - Parameter excludedPID: never tracked (AltTab itself by default).
    convenience init(excludedPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.init(tree: WindowTree(excludedPID: excludedPID))
    }

    /// - Parameters:
    ///   - tree: the starting tree (empty in the app; a trace checkpoint in replay).
    ///   - clock: stamps each event when it is applied (the shared clock in the app; a virtual one in replay).
    init(tree: WindowTree, clock: EvidenceClock = .shared) {
        self.tree = tree
        self.clock = clock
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
        let rescan = tree.apply(event, at: clock.tick())
        let removed = before.subtracting(tree.windows.keys)
        let after = onApplied == nil ? nil : tree
        lock.unlock()
        if let after = after { onApplied?(event, after) }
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
