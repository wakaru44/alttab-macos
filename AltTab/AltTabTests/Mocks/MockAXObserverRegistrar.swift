import Foundation
@testable import AltTab

final class MockAXObserverRegistrar: AXObserverRegistering {
    /// When false, register() fails (as before the Accessibility grant).
    var succeeds = true
    private(set) var registerAttempts: [pid_t] = []
    private(set) var registered: [pid_t: NSObject] = [:]
    private(set) var unregistered: [pid_t] = []
    private(set) var lastContext: UnsafeMutableRawPointer?

    func register(pid: pid_t, context: UnsafeMutableRawPointer) -> AnyObject? {
        registerAttempts.append(pid)
        lastContext = context
        guard succeeds else { return nil }
        let token = NSObject()
        registered[pid] = token
        return token
    }

    func unregister(_ observer: AnyObject, pid: pid_t) {
        precondition(observer === registered[pid], "unregister got an observer not registered for this pid")
        registered[pid] = nil
        unregistered.append(pid)
    }
}
