//
//  SwitcherController.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  Binds the switcher view to SwitcherViewModel in both directions and turns
//  hotkey events into ViewModel actions. Keyboard: HotkeyManager → controller
//  → ViewModel → view. Mouse: view click → controller → ViewModel, then the
//  hotkey session is ended so the later Option release does not confirm twice.
//

import Cocoa

/// What the controller needs from the switcher overlay (SwitcherPanel in the app, a mock in tests).
protocol SwitcherViewing: AnyObject {
    /// Called with the index of a clicked thumbnail.
    var onSelect: ((Int) -> Void)? { get set }
    func show(windows: [WindowInfo], selectedIndex: Int)
    func dismiss()
    /// Cells per row of the current layout (1 when nothing is shown); up/down move by this many.
    var columnCount: Int { get }
}

/// Glue between the keyboard, the view and the ViewModel. Keeps `SwitcherViewModel` free of AppKit and
/// `SwitcherPanel` free of switching logic. Created by `AppDelegate`.
final class SwitcherController: HotkeyDelegate {

    private let viewModel: SwitcherViewModel
    private let view: SwitcherViewing
    // Why: a click confirms the switch, but Option is still held. Resetting the hotkey machine makes the
    // later Option release a no-op instead of a second confirm.
    private let endHotkeySession: () -> Void

    /// - Parameter endHotkeySession: resets the hotkey state machine to idle after a click confirmed.
    init(viewModel: SwitcherViewModel, view: SwitcherViewing, endHotkeySession: @escaping () -> Void) {
        self.viewModel = viewModel
        self.view = view
        self.endHotkeySession = endHotkeySession

        viewModel.onUpdate = { [weak self] in self?.render() }
        view.onSelect = { [weak self] index in self?.didClick(index: index) }
    }

    // Called on every ViewModel change: show while active, hide otherwise.
    private func render() {
        if viewModel.isActive {
            view.show(windows: viewModel.windows, selectedIndex: viewModel.selectedIndex)
        } else {
            view.dismiss()
        }
    }

    // Order matters: end the hotkey session before confirming so no Option release can race the switch.
    private func didClick(index: Int) {
        guard viewModel.isActive else { return }
        endHotkeySession()
        viewModel.confirmSelection(at: index)
    }

    // MARK: - HotkeyDelegate

    func hotkeyDidActivate() { viewModel.activate() }
    func hotkeyDidActivateReverse() { viewModel.activate(reverse: true) }
    func hotkeyDidCycleNext() { viewModel.cycleNext() }
    func hotkeyDidCyclePrevious() { viewModel.cyclePrevious() }
    func hotkeyDidMoveRow(by rows: Int) { viewModel.moveSelection(by: rows * view.columnCount) }
    func hotkeyDidConfirm() { viewModel.confirm() }
    func hotkeyDidCancel() { viewModel.cancel() }
}
