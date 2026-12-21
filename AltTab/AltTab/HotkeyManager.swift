//
//  HotkeyManager.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Global hotkey detection via a CGEvent tap installed at the session level.
//  Maps CGEvents to HotkeyInput and feeds them to the pure HotkeyStateMachine
//  (idle ↔ active), which decides the action and whether the event is
//  swallowed. The CGEvent callback is a C function pointer bridged to Swift
//  via Unmanaged<HotkeyManager>. Includes retry logic with
//  exponential backoff for event tap creation, handling the case where the
//  Accessibility subsystem isn't ready at login time.
//
//  Author:  Sergio Farfan <sergio.farfan@gmail.com>
//  Version: 1.1.0
//  Date:    2026-03-17
//  License: MIT
//

import Cocoa

// MARK: - Delegate Protocol

protocol HotkeyDelegate: AnyObject {
    func hotkeyDidActivate()
    func hotkeyDidActivateReverse()
    func hotkeyDidCycleNext()
    func hotkeyDidCyclePrevious()
    func hotkeyDidConfirm()
    func hotkeyDidCancel()
}

// MARK: - HotkeyManager

final class HotkeyManager {

    weak var delegate: HotkeyDelegate?

    private var machine = HotkeyStateMachine()
    private let serialQueue = DispatchQueue(label: "com.alttab.hotkey-state")
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var reEnableTimer: Timer?

    // MARK: - Lifecycle

    /// Maximum number of retries for event tap creation at startup.
    private static let maxTapRetries = 10
    /// Delay between retries, in seconds (doubles each attempt, capped at 4s).
    private static let baseTapRetryInterval: TimeInterval = 0.5
    private var tapRetryCount = 0

    func start() {
        if !installEventTap() {
            scheduleRetry()
        }
        startReEnablePolling()
    }

    /// Retry event tap creation with exponential back-off.
    /// At login the accessibility subsystem may not be ready yet.
    private func scheduleRetry() {
        guard tapRetryCount < Self.maxTapRetries else {
            NSLog("AltTab: Gave up creating event tap after \(Self.maxTapRetries) retries.")
            return
        }
        let delay = min(Self.baseTapRetryInterval * pow(2.0, Double(tapRetryCount)), 4.0)
        tapRetryCount += 1
        NSLog("AltTab: Will retry event tap in %.1fs (attempt %d/%d)", delay, tapRetryCount, Self.maxTapRetries)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.eventTap == nil else { return }
            if self.installEventTap() {
                NSLog("AltTab: Event tap created on retry %d", self.tapRetryCount)
            } else {
                self.scheduleRetry()
            }
        }
    }

    func stop() {
        reEnableTimer?.invalidate()
        reEnableTimer = nil
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
            }
            eventTap = nil
            runLoopSource = nil
        }
    }

    // MARK: - Event Tap

    @discardableResult
    private func installEventTap() -> Bool {
        let mask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue) |
                                (1 << CGEventType.keyDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hotkeyEventCallback,
            userInfo: userInfo
        ) else {
            NSLog("AltTab: Failed to create event tap. Is Accessibility enabled?")
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    /// The system can disable our tap if the callback takes too long. Poll to re-enable.
    /// If the tap was disabled while the switcher was active, we missed the Option release —
    /// force-cancel to prevent the panel from sticking.
    private func startReEnablePolling() {
        reEnableTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }

            // If the tap was never created (e.g. permissions weren't ready at launch),
            // keep trying — accessibility may have been granted in the meantime.
            guard let tap = self.eventTap else {
                if AXIsProcessTrusted() {
                    NSLog("AltTab: Accessibility now trusted, retrying event tap creation.")
                    self.installEventTap()
                }
                return
            }

            if !CGEvent.tapIsEnabled(tap: tap) {
                NSLog("AltTab: Event tap was disabled by system, re-enabling.")
                CGEvent.tapEnable(tap: tap, enable: true)
                // If we were active, we missed the Option release — force cancel
                self.process(.tapDisabled)
            }
        }
    }

    // MARK: - Session control

    /// Ends the current switcher session outside the keyboard (e.g. a click confirmed it),
    /// so the later Option release does not confirm a second time.
    func endSession() {
        serialQueue.sync { _ = machine.handle(.sessionEnded) }
    }

    // MARK: - Event Handling

    fileprivate func handleEvent(_ proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let input = Self.input(for: type, event: event) else {
            return Unmanaged.passUnretained(event)
        }
        if input == .tapDisabled, let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        let output = process(input)
        return output.swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// Feeds one input to the state machine and forwards its action to the delegate on main.
    @discardableResult
    func process(_ input: HotkeyInput) -> HotkeyOutput {
        let output = serialQueue.sync { machine.handle(input) }
        if let action = output.action {
            DispatchQueue.main.async { [weak self] in
                self?.dispatch(action)
            }
        }
        return output
    }

    private func dispatch(_ action: HotkeyAction) {
        guard let delegate = delegate else { return }
        switch action {
        case .activate: delegate.hotkeyDidActivate()
        case .activateReverse: delegate.hotkeyDidActivateReverse()
        case .cycleNext: delegate.hotkeyDidCycleNext()
        case .cyclePrevious: delegate.hotkeyDidCyclePrevious()
        case .confirm: delegate.hotkeyDidConfirm()
        case .cancel: delegate.hotkeyDidCancel()
        }
    }

    /// Maps a CGEvent to a state-machine input; nil for events the machine ignores.
    static func input(for type: CGEventType, event: CGEvent) -> HotkeyInput? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            return .tapDisabled
        case .flagsChanged:
            return .flagsChanged(modifiers(from: event.flags))
        case .keyDown:
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            return .keyDown(keyCode: keyCode, modifiers: modifiers(from: event.flags))
        default:
            return nil
        }
    }

    static func modifiers(from flags: CGEventFlags) -> HotkeyModifiers {
        HotkeyModifiers(
            option: flags.contains(.maskAlternate),
            shift: flags.contains(.maskShift),
            command: flags.contains(.maskCommand),
            control: flags.contains(.maskControl)
        )
    }
}

// MARK: - C Callback Bridge

private func hotkeyEventCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo = userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
    return manager.handleEvent(proxy, type: type, event: event)
}
