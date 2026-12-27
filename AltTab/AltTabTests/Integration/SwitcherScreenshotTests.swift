import XCTest
@testable import AltTab

/// Builds the real `SwitcherPanel` with fake windows (public app icons, thumbnails drawn in code) and checks
/// the layout. When `ALTTAB_SCREENSHOT_DIR` is set (`make screenshots`), it also writes README screenshots there.
/// Plain test runs write nothing. No real window content is ever captured.
final class SwitcherScreenshotTests: XCTestCase {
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

    // MARK: - Fake data

    private struct Fake {
        let bundleID: String
        let name: String
        let title: String
        let placement: Placement
        let hue: CGFloat
        let hasThumbnail: Bool
    }

    private let fakes: [Fake] = [
        Fake(bundleID: "com.apple.Safari", name: "Safari", title: "Trip to Lisbon", placement: .onCurrentSpace, hue: 0.58, hasThumbnail: true),
        Fake(bundleID: "com.apple.dt.Xcode", name: "Xcode", title: "README.md - alttab", placement: .onCurrentSpace, hue: 0.62, hasThumbnail: true),
        Fake(bundleID: "com.apple.Terminal", name: "Terminal", title: "make ci", placement: .onCurrentSpace, hue: 0.0, hasThumbnail: true),
        Fake(bundleID: "com.apple.Notes", name: "Notes", title: "Groceries", placement: .onCurrentSpace, hue: 0.14, hasThumbnail: true),
        Fake(bundleID: "com.apple.mail", name: "Mail", title: "Inbox", placement: .elsewhere, hue: 0.55, hasThumbnail: false),
        Fake(bundleID: "com.apple.iCal", name: "Calendar", title: "December", placement: .elsewhere, hue: 0.02, hasThumbnail: false),
        Fake(bundleID: "com.apple.Music", name: "Music", title: "Recently Added", placement: .minimized, hue: 0.95, hasThumbnail: false),
        Fake(bundleID: "com.apple.finder", name: "Finder", title: "Documents", placement: .onCurrentSpace, hue: 0.58, hasThumbnail: true),
        Fake(bundleID: "com.apple.systempreferences", name: "System Settings", title: "Keyboard", placement: .appHidden, hue: 0.0, hasThumbnail: false),
        Fake(bundleID: "com.apple.Safari", name: "Safari", title: "Swift documentation", placement: .onCurrentSpace, hue: 0.33, hasThumbnail: true)
    ]

    private func makeWindows() -> [WindowInfo] {
        fakes.enumerated().map { index, fake in
            var info = WindowInfo(windowID: CGWindowID(index + 1), ownerPID: pid_t(1000 + index),
                                  ownerName: fake.name, windowTitle: fake.title,
                                  bounds: CGRect(x: 0, y: 0, width: 1200, height: 800), placement: fake.placement)
            info.iconOverride = icon(bundleID: fake.bundleID)
            if fake.hasThumbnail { info.thumbnail = Self.mockup(hue: fake.hue, size: NSSize(width: 328, height: 220)) }
            return info
        }
    }

    private func icon(bundleID: String) -> NSImage {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else {
            return NSImage(named: NSImage.applicationIconName) ?? NSImage()
        }
        return workspace.icon(forFile: url.path)
    }

    /// A simple colourful window: title bar with three dots, a sidebar and a few content bars.
    private static func mockup(hue: CGFloat, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: true) { rect in
            let base = NSColor(hue: hue, saturation: 0.25, brightness: 0.97, alpha: 1)
            let accent = NSColor(hue: hue, saturation: 0.65, brightness: 0.85, alpha: 1)
            base.setFill(); rect.fill()
            NSColor(white: 0.9, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: 26).fill()
            for (i, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: 10 + CGFloat(i) * 18, y: 8, width: 11, height: 11)).fill()
            }
            accent.withAlphaComponent(0.25).setFill()
            NSRect(x: 0, y: 26, width: 80, height: rect.height - 26).fill()
            accent.setFill()
            NSBezierPath(roundedRect: NSRect(x: 100, y: 46, width: 150, height: 14), xRadius: 4, yRadius: 4).fill()
            for row in 0..<6 {
                NSColor(white: 0.55, alpha: 0.5).setFill()
                let width = CGFloat([200, 170, 210, 120, 190, 140][row])
                NSBezierPath(roundedRect: NSRect(x: 100, y: 78 + CGFloat(row) * 22, width: width, height: 8),
                             xRadius: 3, yRadius: 3).fill()
            }
            return true
        }
    }

    // MARK: - Test

    func testFakeSwitcher_layoutInvariants_andOptionalScreenshot() throws {
        let windows = makeWindows()
        let selected = 1
        panel.show(windows: windows, selectedIndex: selected)

        let cells = allSubviews(of: panel.contentView).compactMap { $0 as? ThumbnailView }
        XCTAssertEqual(cells.count, windows.count)
        XCTAssertEqual(cells.filter { $0.isSelected }.count, 1)
        XCTAssertTrue(cells[selected].isSelected)
        XCTAssertFalse(panel.layout.scrolls, "ten windows fit without scrolling")
        XCTAssertGreaterThan(panel.layout.rows, 1, "the shot shows a grid, not one strip")
        let visible = CGRect(origin: .zero, size: panel.layout.visibleSize)
        XCTAssertTrue(cells.allSatisfy { visible.insetBy(dx: -0.5, dy: -0.5).contains($0.frame) }, "no clipped cell")

        guard let dir = ProcessInfo.processInfo.environment["ALTTAB_SCREENSHOT_DIR"], !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let png = try XCTUnwrap(render(panel: panel))
        try png.write(to: url.appendingPathComponent("switcher.png"))
    }

    // MARK: - Rendering

    private func allSubviews(of view: NSView?) -> [NSView] {
        guard let view = view else { return [] }
        return view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    /// Draws the panel's views at 2x over a generated wallpaper. The blur material does not render offscreen,
    /// so a translucent dark panel background stands in for it.
    private func render(panel: SwitcherPanel) -> Data? {
        guard let content = panel.contentView else { return nil }
        let bounds = content.bounds
        guard let rep = content.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        content.cacheDisplay(in: bounds, to: rep)
        let margin: CGFloat = 90
        let size = NSSize(width: bounds.width + margin * 2, height: bounds.height + margin * 2)
        let scale: CGFloat = 2
        guard let out = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = { out.size = size; return NSGraphicsContext(bitmapImageRep: out) }() else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let full = NSRect(origin: .zero, size: size)
        NSGradient(colors: [NSColor(red: 0.16, green: 0.22, blue: 0.42, alpha: 1),
                            NSColor(red: 0.55, green: 0.28, blue: 0.50, alpha: 1),
                            NSColor(red: 0.92, green: 0.52, blue: 0.40, alpha: 1)])?.draw(in: full, angle: 35)
        let panelRect = NSRect(x: margin, y: margin, width: bounds.width, height: bounds.height)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 30
        shadow.shadowOffset = NSSize(width: 0, height: -10)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor(white: 0.12, alpha: 0.78).setFill()
        NSBezierPath(roundedRect: panelRect, xRadius: 16, yRadius: 16).fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: panelRect, xRadius: 16, yRadius: 16).addClip()
        rep.draw(in: panelRect)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()
        return out.representation(using: .png, properties: [:])
    }
}
