import Foundation
@testable import AltTab

final class MockWindowEnumerator: WindowEnumerating {
    var stubbedWindows: [WindowInfo] = []
    /// Number of collectWindows() calls (one per activation).
    var enumerateWindowsCallCount = 0
    var collectedOnMainThread: [Bool] = []
    var orderedOnMainThread: [Bool] = []

    func collectWindows() -> [WindowInfo] {
        enumerateWindowsCallCount += 1
        collectedOnMainThread.append(Thread.isMainThread)
        return stubbedWindows
    }

    /// When set, orderedByMRU sorts by this tracker's order (like the real service); else identity.
    var mruForOrdering: MRUTracking?

    func orderedByMRU(_ windows: [WindowInfo]) -> [WindowInfo] {
        orderedOnMainThread.append(Thread.isMainThread)
        guard let mru = mruForOrdering else { return windows }
        return WindowEnumerationService.sortedByMRU(windows, mruOrder: mru.orderedIDs())
    }
}
