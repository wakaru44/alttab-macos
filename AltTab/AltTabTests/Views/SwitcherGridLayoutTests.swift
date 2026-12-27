import XCTest
@testable import AltTab

/// Layout math of the switcher grid (07-07): N windows → rows, columns, cell size, scrolling.
final class SwitcherGridLayoutTests: XCTestCase {
    // A 1920x1080 screen's visible area at 85 %, minus 2 x 20 padding.
    private let screen = CGSize(width: 1920 * 0.85 - 40, height: 1050 * 0.85 - 40)

    func testFewWindows_oneRowAtFullSize() {
        let layout = SwitcherGridLayout.make(count: 3, available: screen)
        XCTAssertEqual(layout.columns, 3)
        XCTAssertEqual(layout.rows, 1)
        XCTAssertEqual(layout.cellSize, SwitcherGridLayout.fullCell)
        XCTAssertEqual(layout.contentSize, CGSize(width: 3 * 180 + 2 * 12, height: 160))
        XCTAssertFalse(layout.scrolls)
    }

    func testTwentyWindows_wrapIntoRowsAndAllFit() {
        // The founder's store held 20 windows; a single row showed about 8.
        let layout = SwitcherGridLayout.make(count: 20, available: screen)
        XCTAssertEqual(layout.columns, 8)
        XCTAssertEqual(layout.rows, 3)
        XCTAssertEqual(layout.cellSize, SwitcherGridLayout.fullCell)
        XCTAssertLessThanOrEqual(layout.contentSize.height, screen.height)
        XCTAssertLessThanOrEqual(layout.contentSize.width, screen.width)
        XCTAssertFalse(layout.scrolls)
    }

    func testManyWindows_cellsShrinkToFit() {
        let layout = SwitcherGridLayout.make(count: 60, available: screen)
        XCTAssertLessThan(layout.cellSize.width, SwitcherGridLayout.fullCell.width)
        XCTAssertGreaterThanOrEqual(layout.cellSize.width, SwitcherGridLayout.fullCell.width * SwitcherGridLayout.minimumScale - 1)
        XCTAssertEqual(layout.columns * layout.rows >= 60, true)
        XCTAssertLessThanOrEqual(layout.contentSize.height, screen.height)
        XCTAssertFalse(layout.scrolls)
    }

    func testTooManyWindows_minimumSizeAndScroll() {
        let layout = SwitcherGridLayout.make(count: 400, available: screen)
        XCTAssertEqual(layout.cellSize.width, (180 * SwitcherGridLayout.minimumScale).rounded(.down))
        XCTAssertTrue(layout.scrolls)
        XCTAssertGreaterThan(layout.contentSize.height, screen.height)
        XCTAssertEqual(layout.visibleSize.height, screen.height, "the panel shows the available height and scrolls")
    }

    func testRowMajorPositionsAndFrames() {
        let layout = SwitcherGridLayout.make(count: 20, available: screen)
        XCTAssertEqual(layout.position(of: 0).row, 0)
        XCTAssertEqual(layout.position(of: 8).row, 1)
        XCTAssertEqual(layout.position(of: 8).column, 0)
        XCTAssertEqual(layout.position(of: 9).column, 1)
        XCTAssertEqual(layout.frame(of: 9), CGRect(x: 192, y: 172, width: 180, height: 160))
    }

    func testNarrowScreen_oneColumnAtLeast() {
        let layout = SwitcherGridLayout.make(count: 3, available: CGSize(width: 50, height: 2000))
        XCTAssertEqual(layout.columns, 1)
        XCTAssertEqual(layout.rows, 3)
    }

    func testNoWindows_emptyLayout() {
        let layout = SwitcherGridLayout.make(count: 0, available: screen)
        XCTAssertEqual(layout.rows, 0)
        XCTAssertEqual(layout.contentSize, .zero)
    }

    func testActiveScreen_isTheOneWithTheMouse() {
        guard let first = NSScreen.screens.first else { return }
        let inside = NSPoint(x: first.frame.midX, y: first.frame.midY)
        XCTAssertEqual(SwitcherPanel.activeScreen(mouse: inside), first)
        XCTAssertNotNil(SwitcherPanel.activeScreen(mouse: NSPoint(x: -99_999, y: -99_999)), "falls back to a screen")
    }
}
