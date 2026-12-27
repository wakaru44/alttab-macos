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

    func testDebugBuild_showsBuildLabelBottomRight() {
        let info = ["AltTabGitCommit": "abc1234+dirty", "AltTabBuildDate": "2026-12-28 10:30"]
        XCTAssertEqual(SwitcherPanel.debugBuildLabel(info: info), "Debug · abc1234+dirty · 2026-12-28 10:30")
        XCTAssertEqual(SwitcherPanel.debugBuildLabel(info: [:]), "Debug · unknown · unknown")
        XCTAssertEqual(SwitcherPanel.formatBuildLabel(commit: "abc1234", date: nil), "Debug · abc1234 · unknown")
        panel.show(windows: (1...3).map { WindowInfoFactory.make(windowID: CGWindowID($0)) }, selectedIndex: 0)
        panel.contentView?.layoutSubtreeIfNeeded()
        let label = allSubviews(of: panel.contentView).compactMap { $0 as? NSTextField }
            .first { $0.accessibilityIdentifier() == "debugBuildLabel" }
        guard let label = label, let content = panel.contentView else { return XCTFail("no build label in Debug") }
        XCTAssertTrue(label.stringValue.hasPrefix("Debug · "))
        let frame = label.convert(label.bounds, to: content)
        XCTAssertGreaterThan(frame.midX, content.bounds.midX, "right half")
        XCTAssertLessThan(frame.minY, content.bounds.height / 4, "bottom (unflipped)")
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

    func testShow_manyWindows_allCellsInsideThePanel_rowMajor() {
        panel.show(windows: WindowInfoFactory.makeList(count: 20), selectedIndex: 0)
        XCTAssertEqual(cells().count, 20)
        XCTAssertGreaterThan(panel.layout.rows, 1, "wraps into rows instead of one clipped strip")
        XCTAssertEqual(panel.columnCount, panel.layout.columns)
        let frames = cells().map { $0.frame }
        XCTAssertEqual(frames[1].minY, frames[0].minY, "row-major: next cell on the same row")
        XCTAssertGreaterThan(frames[panel.columnCount].minY, frames[0].minY, "then the next row")
        // 07-12 (Codex 8): check the real clip, not the layout's own numbers.
        XCTAssertFalse(panel.layout.scrolls, "20 windows fit without scrolling on a normal screen")
        let visible = clipBounds()
        XCTAssertTrue(frames.allSatisfy { visible.insetBy(dx: -0.5, dy: -0.5).contains($0) },
                      "every cell inside the visible clip \(visible): \(frames.filter { !visible.contains($0) })")
    }

    func testOverflowingGrid_scrollsTheSelectedLastRowIntoView() {
        let count = 400
        panel.show(windows: WindowInfoFactory.makeList(count: count), selectedIndex: count - 1)
        XCTAssertTrue(panel.layout.scrolls, "400 windows cannot fit at the minimum size")
        let last = cells()[count - 1].frame
        XCTAssertTrue(clipBounds().insetBy(dx: -0.5, dy: -0.5).contains(last),
                      "the selected last cell \(last) is scrolled into the clip \(clipBounds())")
        XCTAssertFalse(clipBounds().contains(cells()[0].frame), "and the first row is scrolled out")
    }

    /// The scroll view's visible document rect: what the user actually sees.
    private func clipBounds() -> CGRect {
        let scroll = allSubviews(of: panel.contentView).compactMap { $0 as? NSScrollView }.first
        return scroll?.contentView.documentVisibleRect ?? .zero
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

    // MARK: Accessibility audit (08-06, in process: the panel's accessibility tree as VoiceOver reads it)

    func testAccessibility_everyElementIsLabelled_cellsAreButtonsWithWindowAppAndPlacement() {
        let windows = [
            WindowInfoFactory.make(windowID: 1, ownerName: "Mail", windowTitle: "Inbox"),
            WindowInfoFactory.make(windowID: 2, ownerName: "TextEdit", windowTitle: "Notes", placement: .minimized),
            WindowInfoFactory.make(windowID: 3, ownerName: "Google Chrome", windowTitle: "Docs", placement: .elsewhere),
            WindowInfoFactory.make(windowID: 4, ownerName: "Steam", windowTitle: "", placement: .appHidden)
        ]
        panel.show(windows: windows, selectedIndex: 1)
        XCTAssertEqual(panel.accessibilityLabel(), "Window switcher")
        XCTAssertEqual(panel.contentView?.accessibilityRole(), .group)

        // Audit: every element in the tree has something to say.
        let elements = allSubviews(of: panel.contentView).filter { $0.isAccessibilityElement() }
        XCTAssertFalse(elements.isEmpty)
        for element in elements {
            let spoken = element.accessibilityLabel() ?? (element as? NSTextField)?.stringValue ?? ""
            XCTAssertFalse(spoken.isEmpty, "\(type(of: element)) has no accessibility label")
        }

        XCTAssertEqual(cells().map { $0.accessibilityRole() }, Array(repeating: .button, count: 4))
        XCTAssertEqual(cells().map { $0.accessibilityLabel() ?? "" }, [
            "Inbox, Mail", "Notes, TextEdit, minimized", "Docs, Google Chrome, on another Space",
            "Untitled window, Steam, app hidden"
        ])
        // The cell speaks once: its title, app label and images are not separate elements.
        for cell in cells() {
            XCTAssertTrue(cell.subviews.allSatisfy { !$0.isAccessibilityElement() }, "a cell child is announced twice")
        }
    }

    func testAccessibility_selectionIsAnnounced_andPressSwitches() {
        var selected: [Int] = []
        panel.onSelect = { selected.append($0) }
        panel.show(windows: WindowInfoFactory.makeList(count: 3), selectedIndex: 1)
        XCTAssertEqual(cells().map { $0.isAccessibilitySelected() }, [false, true, false])
        panel.updateSelection(index: 2)
        XCTAssertEqual(cells().map { $0.isAccessibilitySelected() }, [false, false, true])

        XCTAssertTrue(cells()[0].accessibilityPerformPress(), "VoiceOver press = click")
        XCTAssertEqual(selected, [0])
    }
}
