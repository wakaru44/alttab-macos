import XCTest
import Carbon.HIToolbox
@testable import AltTab

/// One test per transition of HotkeyStateMachine (R13).
final class HotkeyStateMachineTests: XCTestCase {

    private var machine: HotkeyStateMachine!

    override func setUp() {
        super.setUp()
        machine = HotkeyStateMachine()
    }

    private let option = HotkeyModifiers(option: true)
    private let optionShift = HotkeyModifiers(option: true, shift: true)

    private func key(_ code: Int, _ mods: HotkeyModifiers) -> HotkeyInput {
        .keyDown(keyCode: code, modifiers: mods)
    }

    private func activate() {
        XCTAssertEqual(machine.handle(key(kVK_Tab, option)).action, .activate)
    }

    // MARK: - idle

    func testInitialState_isIdle() {
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_optionTab_activatesAndSwallows() {
        let out = machine.handle(key(kVK_Tab, option))
        XCTAssertEqual(out, .consume(.activate))
        XCTAssertEqual(machine.state, .active)
    }

    func testIdle_optionShiftTab_activatesReverse() {
        XCTAssertEqual(machine.handle(key(kVK_Tab, optionShift)), .consume(.activateReverse))
        XCTAssertEqual(machine.state, .active)
    }

    func testIdle_commandOptionTab_passesThrough() {
        let out = machine.handle(key(kVK_Tab, HotkeyModifiers(option: true, command: true)))
        XCTAssertEqual(out, .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_controlOptionTab_passesThrough() {
        let out = machine.handle(key(kVK_Tab, HotkeyModifiers(option: true, control: true)))
        XCTAssertEqual(out, .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_tabWithoutOption_passesThrough() {
        XCTAssertEqual(machine.handle(key(kVK_Tab, .none)), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_otherKeyWithOption_passesThrough() {
        XCTAssertEqual(machine.handle(key(kVK_ANSI_A, option)), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_optionPressed_doesNothing() {
        XCTAssertEqual(machine.handle(.flagsChanged(option)), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_optionReleased_doesNothing() {
        XCTAssertEqual(machine.handle(.flagsChanged(.none)), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_tapDisabled_noAction() {
        XCTAssertEqual(machine.handle(.tapDisabled), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testIdle_sessionEnded_staysIdle() {
        XCTAssertEqual(machine.handle(.sessionEnded), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    // MARK: - active

    func testActive_tab_cyclesNext() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_Tab, option)), .consume(.cycleNext))
        XCTAssertEqual(machine.state, .active)
    }

    func testActive_shiftTab_cyclesPrevious() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_Tab, optionShift)), .consume(.cyclePrevious))
        XCTAssertEqual(machine.state, .active)
    }

    func testActive_leftArrow_cyclesPrevious() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_LeftArrow, option)), .consume(.cyclePrevious))
    }

    func testActive_rightArrow_cyclesNext() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_RightArrow, option)), .consume(.cycleNext))
    }

    func testActive_upDownArrows_moveByRow() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_UpArrow, option)), .consume(.moveUp))
        XCTAssertEqual(machine.handle(key(kVK_DownArrow, option)), .consume(.moveDown))
        XCTAssertEqual(machine.state, .active)
    }

    func testIdle_arrows_passThrough() {
        XCTAssertEqual(machine.handle(key(kVK_UpArrow, option)), .passThrough)
    }

    func testActive_escape_cancelsAndGoesIdle() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_Escape, option)), .consume(.cancel))
        XCTAssertEqual(machine.state, .idle)
    }

    func testActive_return_confirmsAndGoesIdle() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_Return, option)), .consume(.confirm))
        XCTAssertEqual(machine.state, .idle)
    }

    func testActive_otherKey_passesThrough() {
        activate()
        XCTAssertEqual(machine.handle(key(kVK_ANSI_A, option)), .passThrough)
        XCTAssertEqual(machine.state, .active)
    }

    func testActive_optionReleased_confirmsWithoutSwallowing() {
        activate()
        let out = machine.handle(.flagsChanged(.none))
        XCTAssertEqual(out, HotkeyOutput(action: .confirm, swallow: false))
        XCTAssertEqual(machine.state, .idle)
    }

    func testActive_shiftChangedWhileOptionHeld_staysActive() {
        activate()
        XCTAssertEqual(machine.handle(.flagsChanged(optionShift)), .passThrough)
        XCTAssertEqual(machine.state, .active)
    }

    func testActive_tapDisabled_cancelsAndGoesIdle() {
        activate()
        XCTAssertEqual(machine.handle(.tapDisabled), HotkeyOutput(action: .cancel, swallow: false))
        XCTAssertEqual(machine.state, .idle)
    }

    func testActive_sessionEnded_goesIdleWithoutAction() {
        activate()
        XCTAssertEqual(machine.handle(.sessionEnded), .passThrough)
        XCTAssertEqual(machine.state, .idle)
    }

    func testSessionEnded_thenOptionRelease_doesNotConfirmTwice() {
        activate()
        _ = machine.handle(.sessionEnded)
        XCTAssertNil(machine.handle(.flagsChanged(.none)).action)
    }

    func testAfterConfirm_optionTabActivatesAgain() {
        activate()
        _ = machine.handle(.flagsChanged(.none))
        XCTAssertEqual(machine.handle(key(kVK_Tab, option)).action, .activate)
    }

    // MARK: - HotkeyManager event mapping

    func testModifiersFromFlags_mapsEachFlag() {
        let flags: CGEventFlags = [.maskAlternate, .maskShift, .maskCommand, .maskControl]
        XCTAssertEqual(HotkeyManager.modifiers(from: flags),
                       HotkeyModifiers(option: true, shift: true, command: true, control: true))
        XCTAssertEqual(HotkeyManager.modifiers(from: []), .none)
    }

    func testInputForKeyDownEvent_carriesKeyCodeAndModifiers() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Tab), keyDown: true))
        event.flags = [.maskAlternate]
        XCTAssertEqual(HotkeyManager.input(for: .keyDown, event: event),
                       .keyDown(keyCode: kVK_Tab, modifiers: HotkeyModifiers(option: true)))
    }

    func testInputForFlagsChangedAndTapDisabled() throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        event.flags = []
        XCTAssertEqual(HotkeyManager.input(for: .flagsChanged, event: event), .flagsChanged(.none))
        XCTAssertEqual(HotkeyManager.input(for: .tapDisabledByTimeout, event: event), .tapDisabled)
        XCTAssertEqual(HotkeyManager.input(for: .tapDisabledByUserInput, event: event), .tapDisabled)
        XCTAssertNil(HotkeyManager.input(for: .mouseMoved, event: event))
    }

    // MARK: - HotkeyManager dispatch

    func testManagerProcess_dispatchesActionsToDelegateOnMain() {
        let manager = HotkeyManager()
        let spy = HotkeyDelegateSpy()
        manager.delegate = spy

        manager.process(key(kVK_Tab, optionShift))
        manager.process(key(kVK_Tab, option))
        manager.process(key(kVK_Tab, optionShift))
        manager.process(key(kVK_UpArrow, option))
        manager.process(key(kVK_DownArrow, option))
        manager.process(key(kVK_Escape, option))
        manager.process(key(kVK_Tab, option))
        manager.process(.flagsChanged(.none))

        let drained = expectation(description: "main drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 2)

        XCTAssertEqual(spy.calls, ["activateReverse", "next", "previous", "row -1", "row 1", "cancel", "activate",
                                   "confirm"])
    }

    func testManagerEndSession_preventsConfirmOnOptionRelease() {
        let manager = HotkeyManager()
        manager.process(key(kVK_Tab, option))
        manager.endSession()
        XCTAssertNil(manager.process(.flagsChanged(.none)).action)
    }
}

final class HotkeyDelegateSpy: HotkeyDelegate {
    var calls: [String] = []
    func hotkeyDidActivate() { calls.append("activate") }
    func hotkeyDidActivateReverse() { calls.append("activateReverse") }
    func hotkeyDidCycleNext() { calls.append("next") }
    func hotkeyDidCyclePrevious() { calls.append("previous") }
    func hotkeyDidMoveRow(by rows: Int) { calls.append("row \(rows)") }
    func hotkeyDidConfirm() { calls.append("confirm") }
    func hotkeyDidCancel() { calls.append("cancel") }
}
