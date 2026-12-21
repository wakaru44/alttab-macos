import XCTest
@testable import AltTab

final class SwitcherPanelTests: XCTestCase {
    private var panel: SwitcherPanel!

    override func setUp() {
        super.setUp()
        panel = SwitcherPanel()
    }

    override func tearDown() {
        panel.dismiss()
        panel = nil
        super.tearDown()
    }

    private func cells() -> [ThumbnailView] {
        allSubviews(of: panel.contentView).compactMap { $0 as? ThumbnailView }
    }

    private func allSubviews(of view: NSView?) -> [NSView] {
        guard let view = view else { return [] }
        return view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    func testPanel_isNonActivatingFloatingOnAllSpaces() {
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
    }

    func testShow_buildsOneCellPerWindowAndSelectsIndex() {
        panel.show(windows: WindowInfoFactory.makeList(count: 3), selectedIndex: 1)
        let views = cells()
        XCTAssertEqual(views.count, 3)
        XCTAssertEqual(views.map { $0.isSelected }, [false, true, false])
        XCTAssertTrue(panel.isVisible)
    }

    func testShowAgain_replacesCells() {
        panel.show(windows: WindowInfoFactory.makeList(count: 3), selectedIndex: 0)
        panel.show(windows: WindowInfoFactory.makeList(count: 2), selectedIndex: 0)
        XCTAssertEqual(cells().count, 2)
    }

    func testDismiss_hidesAndClearsCells() {
        panel.show(windows: WindowInfoFactory.makeList(count: 2), selectedIndex: 0)
        panel.dismiss()
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(cells().isEmpty)
    }

    func testUpdateSelection_movesHighlight() {
        panel.show(windows: WindowInfoFactory.makeList(count: 3), selectedIndex: 0)
        panel.updateSelection(index: 2)
        XCTAssertEqual(cells().map { $0.isSelected }, [false, false, true])
        panel.updateSelection(index: 9)   // out of range: ignored
        XCTAssertEqual(cells().map { $0.isSelected }, [false, false, true])
    }

    func testClickOnCell_reportsItsIndex() {
        var selected: [Int] = []
        panel.onSelect = { selected.append($0) }
        panel.show(windows: WindowInfoFactory.makeList(count: 3), selectedIndex: 0)

        cells()[2].onClicked?()

        XCTAssertEqual(selected, [2])
        XCTAssertEqual(cells().map { $0.isSelected }, [false, false, true])
    }
}
