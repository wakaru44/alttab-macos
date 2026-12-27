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
/// Lets `AccessibilityGate` be tested without the real permission manager.
protocol AccessibilityRequesting: AnyObject {
    /// Prompts if needed and posts `.accessibilityGranted` once access is (or already was) granted.
    func ensureAccessibility()
}

/// Prompts for Accessibility and reports the grant. The three closures and the interval are injectable so
/// tests never show a system dialog or wait on a real timer.
final class PermissionManager: AccessibilityRequesting {

    private let isTrusted: () -> Bool
    private let prompt: () -> Void
    private let center: NotificationCenter
    private let pollInterval: TimeInterval
    private var pollTimer: Timer?

    /// - Parameters:
    ///   - isTrusted: Trust check.
    ///   - prompt: Shows the system Accessibility prompt.
    ///   - center: Where `.accessibilityGranted` is posted.
    ///   - pollInterval: Seconds between trust checks while waiting for the grant.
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

    // Posting immediately when already trusted means a caller that subscribed first never waits for a poll.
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
        let options = [axTrustedCheckOptionPrompt: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    /// Polls until Accessibility is granted, then posts once.
    /// The grant can only be detected by polling: macOS sends no notification for Accessibility trust.
    private func startPolling() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledHandOff(withTimeInterval: pollInterval, repeats: true) { [weak self] timer in
            guard let self = self, self.isTrusted() else { return }
            timer.invalidate()
            self.pollTimer = nil
            self.center.post(name: .accessibilityGranted, object: nil)
        }
    }

    /// Cached result of the Screen Recording permission probe.
    /// Checked once at first access to avoid re-triggering the macOS 15
    /// "Screen & System Audio Recording" prompt on every Option+Tab.
    /// Currently unused: `hasScreenRecordingPermission` has no caller (ARCH-REVIEW Q6).
    /// Main thread only (no caller today); `nonisolated(unsafe)` states that instead of a lock (08-05).
    nonisolated(unsafe) private static var _screenRecordingCached: Bool?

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

/// Posted once Accessibility trust is granted (also immediately when it already was).
extension Notification.Name {
    static let accessibilityGranted = Notification.Name("com.alttab.accessibilityGranted")
}
