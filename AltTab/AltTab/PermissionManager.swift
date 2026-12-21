//
//  PermissionManager.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Manages macOS permission requirements. Prompts for Accessibility access
//  (required for CGEvent taps and AXUIElement window management) and polls
//  until it is granted, then posts `.accessibilityGranted`. If access is
//  already granted when asked, the notification is posted at once, so a
//  caller that subscribed first can never miss the grant.
//  Detects Screen Recording permission by probing CGWindowListCopyWindowInfo for window names.
//
//  Author:  Sergio Farfan <sergio.farfan@gmail.com>
//  Version: 1.1.0
//  Date:    2026-03-17
//  License: MIT
//

import Cocoa
import ApplicationServices

/// What AccessibilityGate needs from the permission manager.
protocol AccessibilityRequesting: AnyObject {
    /// Prompts if needed and posts `.accessibilityGranted` once access is (or already was) granted.
    func ensureAccessibility()
}

final class PermissionManager: AccessibilityRequesting {

    private let isTrusted: () -> Bool
    private let prompt: () -> Void
    private let center: NotificationCenter
    private let pollInterval: TimeInterval
    private var pollTimer: Timer?

    init(isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
         prompt: @escaping () -> Void = PermissionManager.promptForAccessibility,
         center: NotificationCenter = .default,
         pollInterval: TimeInterval = 2.0) {
        self.isTrusted = isTrusted
        self.prompt = prompt
        self.center = center
        self.pollInterval = pollInterval
    }

    deinit {
        pollTimer?.invalidate()
    }

    func ensureAccessibility() {
        if isTrusted() {
            center.post(name: .accessibilityGranted, object: nil)
            return
        }
        prompt()
        startPolling()
    }

    /// Shows the system prompt for Accessibility permission.
    static func promptForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    /// Polls until Accessibility is granted, then posts once.
    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] timer in
            guard let self = self, self.isTrusted() else { return }
            timer.invalidate()
            self.pollTimer = nil
            self.center.post(name: .accessibilityGranted, object: nil)
        }
    }

    /// Cached result of the Screen Recording permission probe.
    /// Checked once at first access to avoid re-triggering the macOS 15
    /// "Screen & System Audio Recording" prompt on every Option+Tab.
    private static var _screenRecordingCached: Bool?

    static var hasScreenRecordingPermission: Bool {
        if let cached = _screenRecordingCached { return cached }
        let result = probeScreenRecordingPermission()
        _screenRecordingCached = result
        return result
    }

    /// Probes Screen Recording permission by checking if CGWindowList returns window names.
    /// This may trigger a one-time system prompt on macOS 15+.
    private static func probeScreenRecordingPermission() -> Bool {
        let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]]
        guard let list = windowList, let first = list.first else { return false }
        return first[kCGWindowName] != nil
    }

}

extension Notification.Name {
    static let accessibilityGranted = Notification.Name("com.alttab.accessibilityGranted")
}
