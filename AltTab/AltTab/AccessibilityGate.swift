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

final class AccessibilityGate {

    typealias Scheduler = (TimeInterval, @escaping () -> Void) -> Void

    private let isTrusted: () -> Bool
    private let requester: AccessibilityRequesting
    private let center: NotificationCenter
    private let schedule: Scheduler
    private let recheckDelay: TimeInterval
    private let onAvailable: () -> Void

    private var token: NSObjectProtocol?
    private(set) var hasFired = false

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
