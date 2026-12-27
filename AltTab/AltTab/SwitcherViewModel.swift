import Cocoa

/// Switcher state and actions. Opening is a synchronous, memory-only read of the window store (no IPC), so there
/// is no loading state: a quick Option+Tab release confirms a list that already exists (ARCH-DEEPEN C2).
/// The only asynchronous part left is thumbnails, guarded by the session token.
final class SwitcherViewModel {

    // MARK: - Dependencies

    private let store: WindowStoring
    private let thumbnailCapture: ThumbnailCapturing
    private let switcher: WindowSwitching
    /// Called on every open: the tracker's CG liveness pass, off the tap path.
    private let onOpen: () -> Void
    private let main: WorkExecutor

    // MARK: - State

    /// Windows shown while the switcher is active; replaced when fresh thumbnails arrive. Empty when idle.
    private(set) var windows: [WindowInfo] = []
    /// Highlighted index into `windows`.
    private(set) var selectedIndex: Int = 0
    /// True while the panel should be visible.
    private(set) var isActive: Bool = false

    /// Incremented on every activate(); thumbnails from an older session are dropped.
    private(set) var sessionID = 0

    /// Called when window list or selection changes. View should refresh.
    /// Single observer: `SwitcherController` renders from it. Always invoked on the main thread.
    var onUpdate: (() -> Void)?

    // MARK: - Init

    /// - Parameters:
    ///   - store: The window model; read on open, told about confirmed switches.
    ///   - thumbnailCapture: Supplies cached and fresh thumbnails.
    ///   - switcher: Performs the switch on confirm and reports the outcome.
    ///   - onOpen: Runs on every open (liveness refresh).
    ///   - main: Where thumbnail completions are applied (the main queue).
    init(store: WindowStoring,
         thumbnailCapture: ThumbnailCapturing,
         switcher: WindowSwitching,
         onOpen: @escaping () -> Void = {},
         main: @escaping WorkExecutor = { DispatchQueue.main.async(execute: $0) }) {
        self.store = store
        self.thumbnailCapture = thumbnailCapture
        self.switcher = switcher
        self.onOpen = onOpen
        self.main = main
    }

    // MARK: - Actions

    /// Opens the switcher on the store's current order. Forward selects the previous window (index 1);
    /// `reverse` (Option+Shift+Tab) selects the last one.
    func activate(reverse: Bool = false) {
        sessionID &+= 1
        let session = sessionID
        thumbnailCapture.cancelCapture()
        windows = store.orderedWindows()
        onOpen()
        guard !windows.isEmpty else {
            isActive = false
            return
        }
        selectedIndex = reverse ? windows.count - 1 : min(1, windows.count - 1)
        isActive = true
        onUpdate?()

        thumbnailCapture.captureThumbnails(for: windows) { [weak self] updated in
            // Hop to main before touching state: the protocol does not promise main delivery.
            self?.main { [weak self] in
                guard let self = self, self.isActive, self.sessionID == session else { return }
                self.windows = updated
                self.onUpdate?()
            }
        }
    }

    /// Highlights the next window (wraps).
    func cycleNext() {
        guard !windows.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % windows.count
        onUpdate?()
    }

    /// Highlights the previous window (wraps).
    func cyclePrevious() {
        guard !windows.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + windows.count) % windows.count
        onUpdate?()
    }

    /// Moves the highlight by `offset` cells in row-major order (a grid row up or down) without wrapping:
    /// a move that would leave the grid does nothing.
    func moveSelection(by offset: Int) {
        let target = selectedIndex + offset
        guard !windows.isEmpty, offset != 0, target >= 0, target < windows.count else { return }
        selectedIndex = target
        onUpdate?()
    }

    /// Switches to the highlighted window. The store records the focus only if that exact window came forward.
    func confirm() {
        guard isActive, !windows.isEmpty, selectedIndex < windows.count else {
            cancel()
            return
        }
        let window = windows[selectedIndex]
        // Like upstream, the panel goes away once the target has been fronted, not before (onFronted).
        thumbnailCapture.cancelCapture()
        isActive = false
        windows = []
        selectedIndex = 0
        // Recency records the switch only once the window was verified on screen (07-09).
        let store = self.store
        // The landed window comes back in store terms: a re-created window is rekeyed, not twinned (07-12 item 9).
        switcher.switchTo(window, onFronted: { [weak self] in self?.onUpdate?() }, completion: { report in
            guard report.outcome == .switched else { return }
            store.send(.switchLanded(requested: window.windowID, landed: report.landedID ?? window.windowID,
                                     element: report.element))
        })
    }

    /// Ends the current session.
    func cancel() {
        thumbnailCapture.cancelCapture()
        isActive = false
        windows = []
        selectedIndex = 0
        onUpdate?()
    }

    /// Selects `index` and confirms it in one step (mouse click on a thumbnail).
    func confirmSelection(at index: Int) {
        guard isActive, index >= 0, index < windows.count else { return }
        selectedIndex = index
        confirm()
    }

    /// Moves the highlight to `index` without confirming. No production caller; kept for tests and future hover.
    func selectWindow(at index: Int) {
        guard index >= 0, index < windows.count else { return }
        selectedIndex = index
        onUpdate?()
    }
}
