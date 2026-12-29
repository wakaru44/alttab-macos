#if DEBUG
import Cocoa
import ApplicationServices

// MARK: - Checkpoint (08-01)

/// The whole store at one moment: replay starts from here. Elements are tokens (`"e17"`): the recorder's identity
/// table writes them, replay maps each token to one distinct fake element.
struct TraceCheckpoint: Codable {
    let seq: Int
    let tNs: UInt64
    /// The `EvidenceClock` value at the checkpoint (the last stamp handed out).
    let clock: UInt64
    /// How replay brings the tracker up here. v1: `start` (the trace begins with `startTracking` and its scan).
    let tracker: String
    let tree: TraceTree
    /// Tracker work and switches started before this line and not finished (08-12): a replay from here misses their
    /// inputs, so an idle checkpoint (0) is the better start. nil in older traces: unknown.
    var inFlight: Int?

    var isIdle: Bool { (inFlight ?? 0) == 0 }

    private enum CodingKeys: String, CodingKey { case seq, tNs = "t_ns", clock, tracker, tree, inFlight }
}

/// `WindowTree` as data.
struct TraceTree: Codable {
    struct App: Codable, Equatable {
        let pid: Int32
        /// The bundle ID (names are not recorded; `unbundled:<hash>` without one).
        let name: String
        let hidden: Bool
    }

    struct Window: Codable, Equatable {
        let id: UInt32
        let pid: Int32
        let title: TraceTitle
        /// The element token; nil = a CG-only candidate.
        let element: String?
        /// `onCurrentSpace`, `minimized` or `elsewhere`.
        let state: String
        let bounds: TraceRect
        let lastSeen: UInt64
    }

    let excludedPID: Int32
    let apps: [App]
    let windows: [Window]
    let recency: [UInt32]
    let terminated: [String: UInt64]
    let destroyed: [String: UInt64]
    let spaces: TraceSpaces?
}

extension TraceTree {
    /// The tree as data; `token` names each element, `title` redacts each title.
    init(_ tree: WindowTree, token: (AXUIElement) -> String, title: (String) -> TraceTitle) {
        excludedPID = tree.excludedPID
        apps = tree.apps.values.sorted { $0.pid < $1.pid }.map { App(pid: $0.pid, name: $0.name, hidden: $0.isHidden) }
        windows = tree.windows.values.sorted { $0.id < $1.id }.map { node in
            Window(id: node.id, pid: node.pid, title: title(node.title), element: node.membership.element.map(token),
                   state: Self.name(node.state), bounds: TraceRect(node.bounds), lastSeen: node.lastSeen)
        }
        recency = tree.recency
        terminated = Dictionary(uniqueKeysWithValues: tree.terminated.map { (String($0.key), $0.value) })
        destroyed = Dictionary(uniqueKeysWithValues: tree.destroyed.map { (String($0.key), $0.value) })
        spaces = tree.spaces.map(TraceSpaces.init)
    }

    /// The tree back; `element` resolves each token. Unknown states read as `elsewhere`.
    func windowTree(element: (String) -> AXUIElement) -> WindowTree {
        let appNodes = Dictionary(uniqueKeysWithValues: apps.map {
            ($0.pid, AppNode(pid: $0.pid, name: $0.name, isHidden: $0.hidden))
        })
        let windowNodes = Dictionary(uniqueKeysWithValues: windows.map { window -> (CGWindowID, WindowNode) in
            let membership: Membership = window.element.map { .confirmed(element($0)) } ?? .candidate
            return (window.id, WindowNode(id: window.id, pid: window.pid, title: window.title.text,
                                          membership: membership, state: Self.state(window.state),
                                          bounds: window.bounds.rect, lastSeen: window.lastSeen))
        })
        return WindowTree(excludedPID: excludedPID, apps: appNodes, windows: windowNodes, recency: recency,
                          terminated: Self.keyed(terminated), destroyed: Self.keyed(destroyed),
                          spaces: spaces?.snapshot(stamp: 0))
    }

    static func name(_ state: WindowState) -> String {
        switch state {
        case .onCurrentSpace: return "onCurrentSpace"
        case .minimized: return "minimized"
        case .elsewhere: return "elsewhere"
        }
    }

    static func state(_ name: String) -> WindowState {
        switch name {
        case "onCurrentSpace": return .onCurrentSpace
        case "minimized": return .minimized
        default: return .elsewhere
        }
    }

    private static func keyed<K: FixedWidthInteger>(_ values: [String: UInt64]) -> [K: UInt64] {
        Dictionary(uniqueKeysWithValues: values.compactMap { key, value in K(key).map { ($0, value) } })
    }
}

// MARK: - Fact values (call arguments and results)

/// `AppFact` as data.
struct TraceApp: Codable, Equatable {
    let pid: Int32
    let name: String
    let hidden: Bool
}

/// `AXWindowFact` as data; `element` is the element's token.
struct TraceAXWindow: Codable, Equatable {
    let id: UInt32
    let pid: Int32
    let title: TraceTitle
    let minimized: Bool
    let element: String
    /// `AXWindowFact.isWindow`; absent in traces older than 08-09.
    var isWindow: Bool?
}

/// `CGWindowFact` as data.
struct TraceCGRow: Codable, Equatable {
    let id: UInt32
    let pid: Int32
    let layer: Int
    let bounds: TraceRect
    let onScreen: Bool
    let alpha: Double
    let title: TraceTitle

    var fact: CGWindowFact {
        CGWindowFact(id: id, pid: pid, layer: layer, bounds: bounds.rect, isOnScreen: onScreen, alpha: alpha,
                     title: title.text)
    }
}

/// `CGSample` as data: every ID the window server returned and the rows that parsed.
struct TraceCGSample: Codable, Equatable {
    let ids: [UInt32]
    let rows: [TraceCGRow]
}

/// `SpaceSnapshot` as data (window IDs as string keys: JSON objects have no integer keys).
struct TraceSpaces: Codable, Equatable {
    let visible: [UInt64]
    let membership: [String: [UInt64]]

    init(_ snapshot: SpaceSnapshot) {
        visible = snapshot.visible.sorted()
        membership = Dictionary(uniqueKeysWithValues: snapshot.membership.map { (String($0.key), $0.value) })
    }

    /// - Parameter stamp: on the replay's clock; 0 for a checkpoint (any later snapshot is newer).
    func snapshot(stamp: UInt64) -> SpaceSnapshot {
        let byWindow = membership.compactMap { key, value in CGWindowID(key).map { ($0, value) } }
        return SpaceSnapshot(visible: Set(visible), membership: Dictionary(uniqueKeysWithValues: byWindow),
                             stamp: stamp)
    }
}
#endif
