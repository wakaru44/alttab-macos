//
//  AccessibilityGate.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Runs the app's Accessibility-dependent startup exactly once, whenever access
//  becomes available. It subscribes to `.accessibilityGranted` BEFORE any trust
//  check, so a grant that lands between two checks cannot be missed, and it
//  removes its observer after firing.
//

import Foundation

/// One-shot gate for Accessibility-dependent startup.
/// Why it exists: checking trust and subscribing to the grant notification in the wrong order loses a grant
/// that lands in between. Here the subscription always comes first.
final class AccessibilityGate {

    /// Runs a closure after a delay; injectable so tests need no real waiting.
    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    private let isTrusted: () -> Bool
    private let requester: AccessibilityRequesting
    private let center: NotificationCenter
    private let schedule: Scheduler
    private let recheckDelay: TimeInterval
    private let onAvailable: () -> Void

    private var token: NSObjectProtocol?
    /// True once `onAvailable` has run; the gate never fires twice.
    private(set) var hasFired = false

    /// - Parameters:
    ///   - isTrusted: Current Accessibility trust (`AXIsProcessTrusted` in the app).
    ///   - requester: Prompts the user and posts the grant notification.
    ///   - center: Where `.accessibilityGranted` is observed.
    ///   - recheckDelay: Wait before prompting, in seconds.
    ///   - schedule: Delayed execution.
    ///   - onAvailable: The startup to run once Accessibility is available.
    init(isTrusted: @escaping () -> Bool,
         requester: AccessibilityRequesting,
         center: NotificationCenter = .default,
         recheckDelay: TimeInterval = 1.5,
         schedule: @escaping Scheduler = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         },
         onAvailable: @escaping () -> Void) {
        self.isTrusted = isTrusted
        self.requester = requester
        self.center = center
        self.recheckDelay = recheckDelay
        self.schedule = schedule
        self.onAvailable = onAvailable
    }

    deinit {
        if let token = token { center.removeObserver(token) }
    }

    /// Fires now if trusted. Otherwise waits briefly (TCC may still be settling at login),
    /// then asks the requester, which prompts and posts the grant (also if already granted).
    func start() {
        guard token == nil, !hasFired else { return }
        token = center.addObserver(forName: .accessibilityGranted, object: nil, queue: .main) { [weak self] _ in
            self?.fire()
        }
        if isTrusted() {
            fire()
            return
        }
        schedule(recheckDelay) { [weak self] in
            guard let self = self, !self.hasFired else { return }
            if self.isTrusted() {
                self.fire()
            } else {
                self.requester.ensureAccessibility()
            }
        }
    }

    // Removing the observer here keeps a later notification from re-running the startup.
    private func fire() {
        guard !hasFired else { return }
        hasFired = true
        if let token = token {
            center.removeObserver(token)
            self.token = nil
        }
        onAvailable()
    }
}
