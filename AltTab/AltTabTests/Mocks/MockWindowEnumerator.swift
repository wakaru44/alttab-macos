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

    func orderedByMRU(_ windows: [WindowInfo]) -> [WindowInfo] {
        orderedOnMainThread.append(Thread.isMainThread)
        return windows
    }
}
