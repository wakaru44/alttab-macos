import Cocoa

/// Most-recently-used order of window IDs, index 0 = most recent. Main-thread state: not synchronised.
final class MRUTracker: MRUTracking {

    // Seeded at launch so the first Option+Tab already has a sensible order.
    private var mruOrder: [CGWindowID] = []

    init() {
        seedFromStackingOrder()
    }

    // MARK: - MRUTracking

    /// Moves (or inserts) `windowID` to the front.
    func promoteToFront(windowID: CGWindowID) {
        mruOrder.removeAll { $0 == windowID }
        mruOrder.insert(windowID, at: 0)
    }

    /// The current order, most recent first.
    func orderedIDs() -> [CGWindowID] {
        mruOrder
    }

    /// Drops IDs of windows that no longer exist and appends unknown windows at the back, so every
    /// live window has a position.
    func prune(validIDs: Set<CGWindowID>) {
        mruOrder.removeAll { !validIDs.contains($0) }
        for id in validIDs where !mruOrder.contains(id) {
            mruOrder.append(id)
        }
    }

    // MARK: - Private

    /// CGWindowList returns windows front to back, which is the best available approximation of recency
    /// before any activation has been observed. Applies the same layer and bounds rules as enumeration.
    private func seedFromStackingOrder() {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return }

        mruOrder = infoList.compactMap { info -> CGWindowID? in
            guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = bounds["Width"], let height = bounds["Height"],
                  width > 0, height > 0 else { return nil }
            return id
        }
    }
}
