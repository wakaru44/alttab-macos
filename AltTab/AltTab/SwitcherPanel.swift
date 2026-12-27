//
//  SwitcherPanel.swift
//  AltTab — Windows-style Window Switcher for macOS
//
//  The overlay UI that displays window thumbnails in a grid (07-07: every window visible on open).
//  Built as an NSPanel with .nonactivatingPanel style mask so it floats
//  above all windows without stealing focus — critical for the Option-release
//  activation flow. Uses NSVisualEffectView with .hudWindow material for
//  the semi-transparent backdrop, and an NSScrollView wrapping a flipped grid view of ThumbnailView cells
//  laid out by `SwitcherGridLayout`.
//
//  Author:  Sergio Farfan <sergio.farfan@gmail.com>
//  Version: 1.1.0
//  Date:    2026-03-17
//  License: MIT
//

import Cocoa

/// The overlay: a borderless, non-activating floating panel with one `ThumbnailView` per window, in a
/// row-major grid sized to show every window (cells shrink to fit; past the minimum size it scrolls).
/// `@preconcurrency`: the controller calls it on main only; Swift checks that at run time (08-05).
final class SwitcherPanel: NSPanel, @preconcurrency SwitcherViewing {

    /// Called with the index of a clicked cell.
    var onSelect: ((Int) -> Void)?

    private let panelPadding: CGFloat = 20
    /// Share of the active screen's visible frame the panel may use.
    static let screenShare: CGFloat = 0.85

    private var scrollView: NSScrollView!
    private var gridView: FlippedView!
    private var thumbnailViews: [ThumbnailView] = []
    private var selectedIndex: Int = 0
    /// Layout of the last `show`; read by the controller for up/down moves.
    private(set) var layout = SwitcherGridLayout.make(count: 0, available: .zero)

    var columnCount: Int { max(layout.columns, 1) }

    override init(
        contentRect: NSRect, styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool
    ) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        // Floating, on every Space (and over fullscreen apps), never hidden when another app activates.
        self.level = .floating
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.ignoresMouseEvents = false

        setupUI()
    }

    convenience init() {
        self.init(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
    }

    private func setupUI() {
        let backdrop = NSVisualEffectView()
        backdrop.material = .hudWindow
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 16
        backdrop.layer?.masksToBounds = true
        contentView = backdrop
        // VoiceOver: the panel is a labelled group of window buttons (08-06).
        setAccessibilityLabel("Window switcher")
        backdrop.setAccessibilityRole(.group)
        backdrop.setAccessibilityLabel("Windows")

        scrollView = NSScrollView()
        scrollView.setAccessibilityLabel("Window grid")
        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: panelPadding),
            scrollView.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -panelPadding),
            scrollView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: panelPadding),
            scrollView.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -panelPadding)
        ])

        gridView = FlippedView()
        scrollView.documentView = gridView
        if let text = Self.debugBuildLabel() { addBuildLabel(text, to: backdrop) }
    }

    /// "Debug · <short hash>[+dirty] · <build date-time>" in Debug builds only (founder answer 3, 08-02); nil in
    /// Release, which shows no label. Hash and date are stamped into the built Info.plist by the "Stamp build info"
    /// build phase.
    static func debugBuildLabel(info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        #if DEBUG
        return formatBuildLabel(commit: info?["AltTabGitCommit"] as? String,
                                date: info?["AltTabBuildDate"] as? String)
        #else
        return nil
        #endif
    }

    /// Pure formatting of the label text; missing values read "unknown".
    static func formatBuildLabel(commit: String?, date: String?) -> String {
        "Debug · \(commit ?? "unknown") · \(date ?? "unknown")"
    }

    /// Small secondary text in the bottom-right corner, inside the padding, under the grid.
    private func addBuildLabel(_ text: String, to backdrop: NSView) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityIdentifier("debugBuildLabel")
        label.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(label)
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -10),
            label.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -4)
        ])
    }

    // MARK: - Public API

    /// Replaces the cells with one per window in a grid, highlights `selectedIndex`, sizes the panel and centres
    /// it on the screen with the mouse pointer (the screen the user is looking at), not `NSScreen.main`.
    /// Rebuilds every cell on every call (ARCH-REVIEW P2): simple, at the cost of work per open.
    func show(windows: [WindowInfo], selectedIndex: Int) {
        self.selectedIndex = selectedIndex
        thumbnailViews.forEach { $0.removeFromSuperview() }
        thumbnailViews.removeAll()

        guard let screen = Self.activeScreen() else { return }
        let area = screen.visibleFrame
        let available = CGSize(width: area.width * Self.screenShare - panelPadding * 2,
                               height: area.height * Self.screenShare - panelPadding * 2)
        layout = SwitcherGridLayout.make(count: windows.count, available: available)

        for (index, windowInfo) in windows.enumerated() {
            let view = ThumbnailView(windowInfo: windowInfo, width: layout.cellSize.width,
                                     height: layout.cellSize.height)
            view.frame = layout.frame(of: index)
            view.isSelected = (index == selectedIndex)
            view.onClicked = { [weak self] in self?.handleClick(index: index) }
            gridView.addSubview(view)
            thumbnailViews.append(view)
        }
        gridView.frame = CGRect(origin: .zero, size: layout.contentSize)
        scrollView.hasVerticalScroller = layout.scrolls

        let scrollerWidth: CGFloat = layout.scrolls
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let size = CGSize(width: layout.visibleSize.width + scrollerWidth + panelPadding * 2,
                          height: layout.visibleSize.height + panelPadding * 2)
        setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                        width: size.width, height: size.height), display: true)

        orderFrontRegardless()
        scrollToSelected()
    }

    /// Moves the highlight without rebuilding. Only the click path uses it today.
    func updateSelection(index: Int) {
        guard index >= 0, index < thumbnailViews.count else { return }
        if selectedIndex < thumbnailViews.count { thumbnailViews[selectedIndex].isSelected = false }
        selectedIndex = index
        thumbnailViews[selectedIndex].isSelected = true
        scrollToSelected()
    }

    /// Hides the panel and drops the cells so their images are released.
    func dismiss() {
        orderOut(nil)
        thumbnailViews.forEach { $0.removeFromSuperview() }
        thumbnailViews.removeAll()
    }

    /// The screen with the mouse pointer; the main screen if none contains it.
    static func activeScreen(mouse: NSPoint = NSEvent.mouseLocation,
                             screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? screens.first
    }

    // MARK: - Private

    private func scrollToSelected() {
        guard selectedIndex < thumbnailViews.count else { return }
        gridView.scrollToVisible(thumbnailViews[selectedIndex].frame)
    }

    /// A click highlights the cell at once, then reports it. The controller does the switching.
    func handleClick(index: Int) {
        updateSelection(index: index)
        onSelect?(index)
    }

    // A key panel can receive clicks; it still does not activate the app, and it never becomes main.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Top-left origin, so row 0 of the grid is at the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
