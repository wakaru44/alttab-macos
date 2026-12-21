import Cocoa

/// Switcher state and actions. Window collection (CGWindowList + AX, slow when an app
/// hangs) runs on a background executor; MRU ordering, state changes and view updates
/// run on main. Keys pressed while the list loads are recorded and replayed.
final class SwitcherViewModel {

    typealias Executor = (@escaping () -> Void) -> Void

    // MARK: - Dependencies (all protocol-typed)

    private let windowEnumerator: WindowEnumerating
    private let thumbnailCapture: ThumbnailCapturing
    private let windowActivator: WindowActivator
    private let mruTracker: MRUTracking
    private let background: Executor
    private let main: Executor

    // MARK: - State

    private(set) var windows: [WindowInfo] = []
    private(set) var selectedIndex: Int = 0
    private(set) var isActive: Bool = false

    /// Incremented on every activate(); async results from an older session are dropped.
    private(set) var sessionID = 0

    /// True between activate() and the arrival of the window list.
    private(set) var isLoading = false
    private var pendingCycles = 0
    private var pendingConfirm = false
    private var pendingReverse = false

    /// Called when window list or selection changes. View should refresh.
    var onUpdate: (() -> Void)?

    // MARK: - Init

    init(windowEnumerator: WindowEnumerating,
         thumbnailCapture: ThumbnailCapturing,
         windowActivator: WindowActivator,
         mruTracker: MRUTracking,
         background: @escaping Executor = { DispatchQueue.global(qos: .userInteractive).async(execute: $0) },
         main: @escaping Executor = { DispatchQueue.main.async(execute: $0) }) {
        self.windowEnumerator = windowEnumerator
        self.thumbnailCapture = thumbnailCapture
        self.windowActivator = windowActivator
        self.mruTracker = mruTracker
        self.background = background
        self.main = main
    }

    // MARK: - Actions

    /// Opens the switcher. Forward selects the previous window (index 1);
    /// `reverse` (Option+Shift+Tab) selects the last one. The window list is collected
    /// off main; the panel appears when it arrives.
    func activate(reverse: Bool = false) {
        sessionID &+= 1
        let session = sessionID
        isActive = false
        windows = []
        isLoading = true
        pendingCycles = 0
        pendingConfirm = false
        pendingReverse = reverse

        let enumerator = windowEnumerator
        background { [weak self] in
            let collected = enumerator.collectWindows()
            self?.main { self?.didLoad(collected, session: session) }
        }
    }

    private func didLoad(_ collected: [WindowInfo], session: Int) {
        guard isLoading, session == sessionID else { return }
        isLoading = false
        windows = windowEnumerator.orderedByMRU(collected)
        guard !windows.isEmpty else { return }

        let start = pendingReverse ? windows.count - 1 : min(1, windows.count - 1)
        selectedIndex = Self.wrap(start + pendingCycles, count: windows.count)
        isActive = true

        if pendingConfirm {
            // Option was released before the list arrived: switch without showing the panel.
            confirm()
            return
        }
        onUpdate?()

        thumbnailCapture.captureThumbnails(for: windows) { [weak self] updated in
            guard let self = self, self.isActive, self.sessionID == session else { return }
            self.windows = updated
            self.main { self.onUpdate?() }
        }
    }

    private static func wrap(_ index: Int, count: Int) -> Int {
        ((index % count) + count) % count
    }

    func cycleNext() {
        if isLoading { pendingCycles += 1; return }
        guard !windows.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % windows.count
        onUpdate?()
    }

    func cyclePrevious() {
        if isLoading { pendingCycles -= 1; return }
        guard !windows.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + windows.count) % windows.count
        onUpdate?()
    }

    func confirm() {
        if isLoading { pendingConfirm = true; return }
        guard isActive, !windows.isEmpty, selectedIndex < windows.count else {
            cancel()
            return
        }
        let window = windows[selectedIndex]
        cancel()
        windowActivator.activate(window: window)
        mruTracker.promoteToFront(windowID: window.windowID)
    }

    func cancel() {
        isLoading = false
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

    func selectWindow(at index: Int) {
        guard index >= 0, index < windows.count else { return }
        selectedIndex = index
        onUpdate?()
    }
}
