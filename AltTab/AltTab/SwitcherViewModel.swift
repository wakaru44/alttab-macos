import Cocoa

/// Switcher state and actions. Window collection (CGWindowList + AX, slow when an app
/// hangs) runs on a background executor; MRU ordering, state changes and view updates
/// run on main. Keys pressed while the list loads are recorded and replayed.
final class SwitcherViewModel {

    /// Injected so tests run "background" and "main" work inline or by hand.
    typealias Executor = WorkExecutor

    // MARK: - Dependencies (all protocol-typed)

    private let windowEnumerator: WindowEnumerating
    private let thumbnailCapture: ThumbnailCapturing
    // Concrete type (ARCH-REVIEW A1, open): tests drive it through a mock `AccessibilityProviding`.
    private let windowActivator: WindowActivator
    private let mruTracker: MRUTracking
    private let background: Executor
    private let main: Executor

    // MARK: - State

    /// Windows shown while the switcher is active; replaced when fresh thumbnails arrive. Empty when idle.
    private(set) var windows: [WindowInfo] = []
    /// Highlighted index into `windows`.
    private(set) var selectedIndex: Int = 0
    /// True while the panel should be visible.
    private(set) var isActive: Bool = false

    /// Incremented on every activate(); async results from an older session are dropped.
    /// Why a token: collection and capture finish later, possibly after the user cancelled and reopened.
    /// Every async continuation captures its session and is ignored unless it is still current.
    private(set) var sessionID = 0

    /// A session whose window list is being collected, with the input received meanwhile.
    /// Why a queue of committed loads: a quick Option+Tab release confirms before the list exists. That
    /// switch is a promise to the user, so it must survive the next activate() instead of being superseded.
    private struct Load {
        let session: Int
        let reverse: Bool
        var cycles = 0
        var confirmed = false
        var collected: [WindowInfo]?
    }

    /// Committed switches (Option released before their list arrived), oldest first. Never dropped.
    /// Order matters: switches are applied in press order, so two quick taps go A to B to A, not A to B twice.
    private var committed: [Load] = []
    /// The newest session while its list is pending or waiting behind committed switches.
    /// Only the newest session can be "loading"; older uncommitted ones are simply forgotten.
    private var loading: Load?

    /// True between activate() and the moment the newest session is shown or switched.
    /// Exposed for tests and the controller; input while loading is recorded in `loading`, not applied.
    var isLoading: Bool { loading != nil }

    /// Called when window list or selection changes. View should refresh.
    /// Single observer: `SwitcherController` renders from it. Always invoked on the main thread.
    var onUpdate: (() -> Void)?

    // MARK: - Init

    /// - Parameters:
    ///   - windowEnumerator: Collects and orders windows.
    ///   - thumbnailCapture: Supplies cached and fresh thumbnails.
    ///   - windowActivator: Performs the switch on confirm.
    ///   - mruTracker: Promoted after a switch.
    ///   - background: Runs window collection (default: a user-interactive global queue).
    ///   - main: Runs state changes (default: the main queue).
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
    ///
    /// Ordering rule (committed switches are never dropped): a load whose Option release
    /// already arrived is queued; it switches as soon as its list arrives, in press order.
    /// Later sessions wait for every earlier committed switch, then are ordered by the
    /// MRU those switches updated. An uncommitted load is simply superseded.
    func activate(reverse: Bool = false) {
        if let previous = loading, previous.confirmed {
            committed.append(previous)
        }
        sessionID &+= 1
        let session = sessionID
        isActive = false
        windows = []
        loading = Load(session: session, reverse: reverse)
        thumbnailCapture.cancelCapture()

        let enumerator = windowEnumerator
        background { [weak self] in
            let collected = enumerator.collectWindows()
            self?.main { self?.didCollect(collected, session: session) }
        }
    }

    /// Stores a collected list for its session (committed or newest) and drains; stale sessions are ignored.
    private func didCollect(_ collected: [WindowInfo], session: Int) {
        if let index = committed.firstIndex(where: { $0.session == session }) {
            committed[index].collected = collected
        } else if loading?.session == session {
            loading?.collected = collected
        } else {
            return  // superseded, uncommitted session
        }
        drain()
    }

    /// Applies committed switches in order, then shows (or switches) the newest session.
    /// Draining is single-threaded on main. Committed switches go first so the newest session is ordered
    /// by the MRU they updated (otherwise the panel would open on a stale order).
    private func drain() {
        while let first = committed.first, let collected = first.collected {
            committed.removeFirst()
            commit(first, collected: collected)
        }
        guard committed.isEmpty, let current = loading, let collected = current.collected else { return }
        loading = nil

        windows = windowEnumerator.orderedByMRU(collected)
        guard !windows.isEmpty else { return }
        selectedIndex = Self.startIndex(for: current, count: windows.count)
        isActive = true

        if current.confirmed {
            // Option was released before the list arrived: switch without showing the panel.
            confirm()
            return
        }
        onUpdate?()

        let session = current.session
        thumbnailCapture.captureThumbnails(for: windows) { [weak self] updated in
            // Hop to main before touching state: the protocol does not promise main delivery.
            self?.main { [weak self] in
                guard let self = self, self.isActive, self.sessionID == session else { return }
                self.windows = updated
                self.onUpdate?()
            }
        }
    }

    /// Switches to the selection of a committed load without showing it.
    /// Orders again at commit time (not at collect time) so earlier commits' MRU updates are respected.
    private func commit(_ load: Load, collected: [WindowInfo]) {
        let ordered = windowEnumerator.orderedByMRU(collected)
        guard !ordered.isEmpty else { return }
        let window = ordered[Self.startIndex(for: load, count: ordered.count)]
        windowActivator.activate(window: window)
        mruTracker.promoteToFront(windowID: window.windowID)
    }

    // Forward opens on index 1 (the previous window, since 0 is the current one); reverse opens on the last.
    private static func startIndex(for load: Load, count: Int) -> Int {
        let start = load.reverse ? count - 1 : min(1, count - 1)
        return wrap(start + load.cycles, count: count)
    }

    private static func wrap(_ index: Int, count: Int) -> Int {
        ((index % count) + count) % count
    }

    /// Highlights the next window (wraps). While loading, only counts the press for replay.
    func cycleNext() {
        if loading != nil { loading?.cycles += 1; return }
        guard !windows.isEmpty else { return }
        selectedIndex = (selectedIndex + 1) % windows.count
        onUpdate?()
    }

    /// Highlights the previous window (wraps). While loading, only counts the press for replay.
    func cyclePrevious() {
        if loading != nil { loading?.cycles -= 1; return }
        guard !windows.isEmpty else { return }
        selectedIndex = (selectedIndex - 1 + windows.count) % windows.count
        onUpdate?()
    }

    /// Switches to the highlighted window. While loading, marks the load committed instead
    /// (Option released before the list arrived) and switches as soon as it does.
    func confirm() {
        if loading != nil { loading?.confirmed = true; drain(); return }
        guard isActive, !windows.isEmpty, selectedIndex < windows.count else {
            cancel()
            return
        }
        let window = windows[selectedIndex]
        cancel()
        windowActivator.activate(window: window)
        mruTracker.promoteToFront(windowID: window.windowID)
    }

    /// Ends the current session. Committed switches still queued are kept.
    func cancel() {
        loading = nil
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
