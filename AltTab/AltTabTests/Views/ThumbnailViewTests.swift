import XCTest
@testable import AltTab

final class ThumbnailViewTests: XCTestCase {

    private func labels(of view: NSView) -> [String] {
        view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private func imageViews(of view: NSView) -> [NSImageView] {
        view.subviews.compactMap { $0 as? NSImageView }
    }

    func testMouseDown_callsOnClicked() throws {
        let view = ThumbnailView(windowInfo: WindowInfoFactory.make(), width: 180, height: 160)
        var clicks = 0
        view.onClicked = { clicks += 1 }
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        view.mouseDown(with: event)
        XCTAssertEqual(clicks, 1)
    }

    func testLabels_showTitleAndAppName() {
        let view = ThumbnailView(windowInfo: WindowInfoFactory.make(ownerName: "Safari", windowTitle: "Docs"),
                                 width: 180, height: 160)
        XCTAssertEqual(labels(of: view), ["Docs", "Safari"])
    }

    func testEmptyTitle_fallsBackToAppName() {
        let view = ThumbnailView(windowInfo: WindowInfoFactory.make(ownerName: "Finder", windowTitle: ""),
                                 width: 180, height: 160)
        XCTAssertEqual(labels(of: view), ["Finder", "Finder"])
    }

    func testWithThumbnail_showsImageAndBadge() {
        let thumb = NSImage(size: NSSize(width: 10, height: 10))
        let view = ThumbnailView(windowInfo: WindowInfoFactory.make(thumbnail: thumb), width: 180, height: 160)
        let images = imageViews(of: view)
        XCTAssertTrue(images.contains { $0.image === thumb })
        XCTAssertEqual(images.filter { !$0.isHidden }.count, 2, "thumbnail + app icon badge")
    }

    func testWithoutThumbnail_minimized_showsDimmedIconWithoutBadge() {
        let view = ThumbnailView(windowInfo: WindowInfoFactory.make(isMinimized: true), width: 180, height: 160)
        let visible = imageViews(of: view).filter { !$0.isHidden }
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(visible.first?.alphaValue ?? 0, 0.7, accuracy: 0.001)
    }

    func testSelectionAndHover_changeBackground() throws {
        let view = ThumbnailView(windowInfo: WindowInfoFactory.make(), width: 180, height: 160)
        let event = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))

        view.mouseEntered(with: event)
        let hovered = view.layer?.backgroundColor
        view.mouseExited(with: event)
        XCTAssertNotEqual(hovered, view.layer?.backgroundColor)

        view.isSelected = true
        let selected = view.layer?.backgroundColor
        view.mouseExited(with: event)   // selected cells keep their highlight
        XCTAssertEqual(selected, view.layer?.backgroundColor)

        view.updateTrackingAreas()
        XCTAssertEqual(view.trackingAreas.count, 1)
    }
}
