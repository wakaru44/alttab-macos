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

/// Receives the switcher actions decided by the hotkey state machine.
/// Always called on the main queue, never from inside the event tap callback.
protocol HotkeyDelegate: AnyObject {
    /// Option+Tab from idle: open the switcher selecting the previous window.
    func hotkeyDidActivate()
    /// Option+Shift+Tab from idle: open the switcher selecting the last window.
    func hotkeyDidActivateReverse()
    /// Move the highlight forward (Tab, right arrow).
    func hotkeyDidCycleNext()
    /// Move the highlight backward (Shift+Tab, left arrow).
    func hotkeyDidCyclePrevious()
    /// Move the highlight one grid row up (up arrow) or down (down arrow).
    func hotkeyDidMoveRow(by rows: Int)
    /// Switch to the highlighted window (Return, or Option released).
    func hotkeyDidConfirm()
    /// Dismiss without switching (Esc, or the event tap was disabled mid-session).
    func hotkeyDidCancel()
}

// MARK: - HotkeyManager

/// Owns the CGEvent tap and translates raw events into `HotkeyStateMachine` inputs.
/// The tap callback stays tiny on purpose: macOS disables a tap whose callback is slow, so all real
/// work (window collection, UI) is handed to the delegate on the main queue.
final class HotkeyManager {

    /// Weak: the controller is owned by `AppDelegate`; a strong reference would create a cycle.
    weak var delegate: HotkeyDelegate?

    // Guarded by `serialQueue`. The queue is belt and braces: today the tap runs on the main run loop and
    // so does every other caller, but `process(_:)` is internal and could be called from elsewhere.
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

    /// Installs the event tap (retrying with back-off if it cannot be created yet) and starts the
    /// 2 s re-enable poll. Call once Accessibility is trusted; without it the tap cannot be created.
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
        DispatchQueue.main.asyncAfterHandOff(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.eventTap == nil else { return }
            if self.installEventTap() {
                NSLog("AltTab: Event tap created on retry %d", self.tapRetryCount)
            } else {
                self.scheduleRetry()
            }
        }
    }

    /// Removes the tap from the run loop. The app never calls it today: the tap lives as long as the process.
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

    /// Creates the session-level tap on the current run loop (main, because `start()` runs on main).
    /// `.headInsertEventTap` with `.defaultTap` sees keys first and may swallow them, which is how the Tab
    /// that opens the switcher is kept from reaching the front app. Returns false if macOS refuses.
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
        reEnableTimer = Timer.scheduledHandOff(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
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
        // After this the machine is idle, so the Option release that follows a click is a no-op.
        serialQueue.sync { _ = machine.handle(.sessionEnded) }
    }

    // MARK: - Event Handling

    /// Runs on the event tap callback. Must return quickly (a slow callback gets the tap disabled).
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
            // Asynchronous on purpose: the tap callback must not wait for UI or AX work in the delegate.
            DispatchQueue.main.asyncHandOff { [weak self] in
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
        case .moveUp: delegate.hotkeyDidMoveRow(by: -1)
        case .moveDown: delegate.hotkeyDidMoveRow(by: 1)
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

    /// Extracts the four modifier states the state machine cares about from CGEvent flags.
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

/// C callback required by `CGEvent.tapCreate`. `userInfo` is the unretained `HotkeyManager` passed in
/// `installEventTap()`; this is safe because the manager outlives the tap (owned by `AppDelegate`).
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
