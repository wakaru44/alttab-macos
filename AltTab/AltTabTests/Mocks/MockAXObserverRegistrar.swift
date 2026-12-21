import Foundation
@testable import AltTab

final class MockAXObserverRegistrar: AXObserverRegistering {
    /// When false, register() fails (as before the Accessibility grant).
    var succeeds = true
    /// Called on every register(), on the calling thread (ordering/thread tests).
    var onRegister: ((pid_t) -> Void)?
    private(set) var registerAttempts: [pid_t] = []
    private(set) var registerOnMainThread: [Bool] = []
    /// Live (registered, not yet unregistered) observers.
    private var live: [ObjectIdentifier: pid_t] = [:]
    /// PIDs with at least one live observer.
    var registered: [pid_t: Int] {
        live.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
    private(set) var attached: [ObjectIdentifier] = []
    private(set) var detached: [ObjectIdentifier] = []
    private(set) var unregistered: [pid_t] = []
    private(set) var lastContext: UnsafeMutableRawPointer?

    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject? {
        registerAttempts.append(pid)
        registerOnMainThread.append(Thread.isMainThread)
        lastContext = context
        onRegister?(pid)
        guard succeeds else { return nil }
        let token = NSObject()
        live[ObjectIdentifier(token)] = pid
        return token
    }

    func attach(_ observer: AnyObject) {
        attached.append(ObjectIdentifier(observer))
    }

    func detach(_ observer: AnyObject) {
        detached.append(ObjectIdentifier(observer))
    }

    func unregister(_ observer: AnyObject, pid: pid_t) {
        let removed = live.removeValue(forKey: ObjectIdentifier(observer))
        precondition(removed == pid, "unregister got an observer not registered for this pid")
        unregistered.append(pid)
    }
}
