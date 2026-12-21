//
//  HotkeyStateMachine.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Pure state machine behind the Option-Tab hotkey. HotkeyManager turns CGEvents
//  into `HotkeyInput`, feeds them here and applies the returned action and the
//  swallow decision. No CGEvent, queue or delegate in this file, so every
//  transition is unit-testable.
//

import Carbon.HIToolbox

/// Modifier keys held during an event.
struct HotkeyModifiers: Equatable {
    var option = false
    var shift = false
    var command = false
    var control = false

    static let none = HotkeyModifiers()
}

/// Events the state machine understands.
enum HotkeyInput: Equatable {
    /// A modifier key changed.
    case flagsChanged(HotkeyModifiers)
    /// A key went down (virtual key code, as in Carbon's `kVK_*`).
    case keyDown(keyCode: Int, modifiers: HotkeyModifiers)
    /// The system disabled the event tap; any Option release was missed.
    case tapDisabled
    /// The switcher session ended outside the keyboard (e.g. a click confirmed it).
    case sessionEnded
}

/// What the switcher should do in response to an input.
enum HotkeyAction: Equatable {
    case activate
    /// Option+Shift+Tab from idle: open with the last window selected.
    case activateReverse
    case cycleNext
    case cyclePrevious
    /// Up arrow: move the highlight one row up in the grid.
    case moveUp
    /// Down arrow: move the highlight one row down in the grid.
    case moveDown
    case confirm
    case cancel
}

/// Result of one transition: an optional action and whether the event is consumed.
struct HotkeyOutput: Equatable {
    var action: HotkeyAction?
    var swallow: Bool

    /// No action; let the event reach the front app.
    static let passThrough = HotkeyOutput(action: nil, swallow: false)
    /// Swallow the event, optionally with an action.
    static func consume(_ action: HotkeyAction?) -> HotkeyOutput { HotkeyOutput(action: action, swallow: true) }
}

/// Pure Option+Tab hotkey logic: two states, no side effects. `handle(_:)` returns what to do and whether
/// the original event must be swallowed; `HotkeyManager` applies that to the real CGEvent.
struct HotkeyStateMachine {

    /// `idle`: waiting for Option+Tab. `active`: the switcher is open and Option is held.
    enum State: Equatable {
        case idle
        case active
    }

    /// Current state; read-only outside so only `handle(_:)` can move it.
    private(set) var state: State = .idle

    /// Applies one input and returns the resulting action (if any) and whether to swallow the event.
    mutating func handle(_ input: HotkeyInput) -> HotkeyOutput {
        switch input {
        case .tapDisabled:
            // The Option release may have been lost while the tap was off: never leave the panel stuck.
            let wasActive = state == .active
            state = .idle
            return HotkeyOutput(action: wasActive ? .cancel : nil, swallow: false)

        case .sessionEnded:
            state = .idle
            return .passThrough

        case .flagsChanged(let modifiers):
            // flagsChanged is never swallowed: swallowing it would corrupt system modifier state.
            if state == .active && !modifiers.option {
                state = .idle
                return HotkeyOutput(action: .confirm, swallow: false)
            }
            return .passThrough

        case let .keyDown(keyCode, modifiers):
            switch state {
            case .idle: return handleIdleKeyDown(keyCode: keyCode, modifiers: modifiers)
            case .active: return handleActiveKeyDown(keyCode: keyCode, modifiers: modifiers)
            }
        }
    }

    private mutating func handleIdleKeyDown(keyCode: Int, modifiers: HotkeyModifiers) -> HotkeyOutput {
        // Only plain Option(+Shift)+Tab opens the switcher; Cmd/Ctrl combos belong to other apps.
        guard keyCode == kVK_Tab, modifiers.option, !modifiers.command, !modifiers.control else {
            return .passThrough
        }
        state = .active
        return .consume(modifiers.shift ? .activateReverse : .activate)
    }

    private mutating func handleActiveKeyDown(keyCode: Int, modifiers: HotkeyModifiers) -> HotkeyOutput {
        switch keyCode {
        case kVK_Tab:
            return .consume(modifiers.shift ? .cyclePrevious : .cycleNext)
        case kVK_LeftArrow:
            return .consume(.cyclePrevious)
        case kVK_RightArrow:
            return .consume(.cycleNext)
        case kVK_UpArrow:
            return .consume(.moveUp)
        case kVK_DownArrow:
            return .consume(.moveDown)
        case kVK_Escape:
            state = .idle
            return .consume(.cancel)
        case kVK_Return:
            state = .idle
            return .consume(.confirm)
        default:
            return .passThrough
        }
    }
}
