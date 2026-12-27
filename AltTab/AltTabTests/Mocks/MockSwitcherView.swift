import Cocoa
@testable import AltTab

final class MockSwitcherView: SwitcherViewing {
    var onSelect: ((Int) -> Void)?
    var showCalls: [(windows: [WindowInfo], selectedIndex: Int)] = []
    var dismissCount = 0
    var columnCount = 1

    func show(windows: [WindowInfo], selectedIndex: Int) {
        showCalls.append((windows, selectedIndex))
    }

    func dismiss() {
        dismissCount += 1
    }

    /// Simulates a click on the thumbnail at `index`.
    func click(_ index: Int) {
        onSelect?(index)
    }
}
