import Cocoa
import ApplicationServices

// MARK: - Domain types

/// How AltTab knows a window is a real window.
enum Membership {
    /// Listed by its app through AX at least once. The element stays valid when the window moves to another
    /// Space (where AX no longer lists it) and is what activation raises.
    case confirmed(AXUIElement)
    /// Only seen in CGWindowList (e.g. on another Space since before AltTab started); admitted by the candidate
    /// filter. Becomes confirmed when AX lists it.
    case candidate

    var element: AXUIElement? {
        if case .confirmed(let element) = self { return element }
        return nil
    }
}

/// Where a window is, as stored per window. App hiding is an app fact, not stored here (see `Placement`).
enum WindowState: Equatable {
    /// Visible on the current Space.
    case onCurrentSpace
    /// In the Dock.
    case minimized
    /// Not on screen and not minimized: another Space, a fullscreen Space, or an app that is hidden.
    case elsewhere
}

/// Where a window is, as consumers see it: the window's state combined with its app's hidden flag.
/// Presentation and activation switch on this; no combination of flags can contradict it.
enum Placement: Equatable {
    case onCurrentSpace
    case minimized
    /// The app is hidden (Cmd-H). Wins over the window state: activation must unhide first.
    case appHidden
    /// Another Space or a fullscreen Space.
    case elsewhere
}

/// One running regular app. Its windows are the `WindowNode`s whose `pid` is this app's: the only app → window
/// edge, so the tree cannot disagree with itself.
struct AppNode {
    let pid: pid_t
    var name: String
    var isHidden: Bool
}

/// One switchable window.
struct WindowNode {
    /// Identity: the CGWindowID, shared by CGWindowList, ScreenCaptureKit and AX, stable across Spaces.
    let id: CGWindowID
    /// The owning app; the single tree edge.
    let pid: pid_t
    var title: String
    var membership: Membership
    var state: WindowState
    /// Last known frame; `.zero` until CG reported one.
    var bounds: CGRect
    /// Stamp of the newest positive evidence (AX fact, CG presence). Absence only counts from newer samples (07-12).
    var lastSeen: UInt64 = 0
}

/// Something that happened, as data. `WindowTree.apply(_:)` is the reducer; 07-CONTEXT §5 is its table.
enum WindowEvent {
    case appLaunched(AppFact)
    case appTerminated(pid_t)
    case appHidden(pid_t, Bool)
    /// The app's focused window changed, or the app was activated (its focused window).
    case focused(AXWindowFact)
    case windowCreated(AXWindowFact)
    /// Minimized, deminimized or retitled.
    case windowChanged(AXWindowFact)
    /// An AX element was destroyed; matched against cached elements with `CFEqual` (no IPC).
    case elementDestroyed(AXUIElement)
    /// A reconciliation scan (some or all apps). A scan with an empty CG list is ignored (failed CG call).
    case scanned(SystemScan)
    /// Liveness pass: the IDs CGWindowList still has, and when they were sampled. A window not in it is dead if its
    /// newest positive evidence is older than the sample (07-12). Empty = failed, ignored.
    case alive(Set<CGWindowID>, sampledAt: UInt64)
    /// Space visibility and membership: placement for every known window (07-12).
    case spaces(SpaceSnapshot)
    /// The user switched to this window through AltTab.
    case switchConfirmed(CGWindowID)
    /// A verified switch: the window that landed, in store terms (07-12 item 9). When the landed ID differs from the
    /// requested one (re-created window), the node is rekeyed, then fronted. `startedFrom`: the element the switch was
    /// given; `element`: the one it landed with.
    case switchLanded(requested: CGWindowID, landed: CGWindowID, startedFrom: AXUIElement?, element: AXUIElement?)
}

// MARK: - Invariants

extension WindowTree {
    /// Broken invariants (I1-I2 of 07-CONTEXT §10); empty when the tree is consistent.
    func violations() -> [String] {
        var found: [String] = []
        if recency.count != Set(recency).count { found.append("I1: duplicate id in recency") }
        if Set(recency) != Set(windows.keys) { found.append("I1: recency and windows differ") }
        for (id, node) in windows where apps[node.pid] == nil { found.append("I1: window \(id) has no app") }
        if apps[excludedPID] != nil { found.append("I2: excluded pid tracked") }
        return found
    }
}

// MARK: - Admission

extension WindowTree {
    /// CG-only windows smaller than this (either side) are not taken for real windows (07-CONTEXT §4).
    static let minimumCandidateSide: CGFloat = 100

    /// Why a CG row AltTab has never seen in AX is not taken for a real window, or nil when it is admitted
    /// (07-CONTEXT §4). `namesAvailable`: the scan carries window names (Screen Recording granted), so an untitled
    /// row is an app's helper surface (e.g. the 500×500 off-screen windows many apps keep), not a user window.
    static func candidateRejection(_ row: CGWindowFact, axAnswered: Bool, namesAvailable: Bool) -> String? {
        if row.layer != 0 { return "layer \(row.layer)" }
        if row.bounds.width < minimumCandidateSide || row.bounds.height < minimumCandidateSide { return "small" }
        if row.alpha <= 0 { return "transparent" }
        if axAnswered && row.isOnScreen { return "on screen but not an AX window" }
        if namesAvailable && row.title.isEmpty { return "untitled while names are available" }
        return nil
    }

    /// Whether CG returned window names at all (it strips them without Screen Recording).
    static func namesAvailable(in rows: [CGWindowFact]) -> Bool {
        rows.contains { !$0.title.isEmpty }
    }
}
