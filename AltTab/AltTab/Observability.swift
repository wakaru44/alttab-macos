import CoreGraphics
import Foundation
import os

// MARK: - Logs and signposts (08-06)

/// Unified-log categories (subsystem `com.alttab.app`). Read with Console.app or
/// `log stream --predicate 'subsystem == "com.alttab.app"'`. Event-log lines carry window titles, so they are logged
/// `.private` (redacted unless private data logging is enabled on the Mac).
enum Log {
    static let subsystem = "com.alttab.app"
    static let tracker = Logger(subsystem: subsystem, category: "tracker")
    static let switcher = Logger(subsystem: subsystem, category: "switch")
    static let trace = Logger(subsystem: subsystem, category: "trace")
    static let metrics = Logger(subsystem: subsystem, category: "metrics")
}

/// Where the tracker and the switcher send their diagnostics. nil in Release: nobody reads them, so callers build no
/// message and make none of the system queries that only feed one (08-10).
enum EventLog {
    static var tracker: ((String) -> Void)? {
        #if DEBUG
        return DebugEventLog.tracker
        #else
        return nil
        #endif
    }

    static var switcher: ((String) -> Void)? {
        #if DEBUG
        return DebugEventLog.switcher
        #else
        return nil
        #endif
    }
}

/// Signpost intervals for Instruments (Points of Interest / os_signpost): a tracker scan, a switch, and each switch
/// round. Cheap when no tool is recording; present in Release too.
enum Signposts {
    static let tracker = OSSignposter(subsystem: Log.subsystem, category: "tracker")
    static let switcher = OSSignposter(subsystem: Log.subsystem, category: "switch")

    /// A tracker scan (`facts.scan`), labelled with its reason.
    static func scan<T>(_ reason: String, _ work: () -> T) -> T {
        let state = tracker.beginInterval("scan", id: tracker.makeSignpostID(), "\(reason, privacy: .public)")
        defer { tracker.endInterval("scan", state) }
        return work()
    }

    /// One switch, from start to outcome.
    static func beginSwitch(_ windowID: CGWindowID) -> OSSignpostIntervalState {
        switcher.beginInterval("switch", id: switcher.makeSignpostID(), "window \(windowID, privacy: .public)")
    }

    static func endSwitch(_ state: OSSignpostIntervalState, outcome: String) {
        switcher.endInterval("switch", state, "\(outcome, privacy: .public)")
    }

    /// One round (front, make-key, raise, verify).
    static func beginRound(_ round: Int) -> OSSignpostIntervalState {
        switcher.beginInterval("round", id: switcher.makeSignpostID(), "round \(round, privacy: .public)")
    }

    static func endRound(_ state: OSSignpostIntervalState) {
        switcher.endInterval("round", state)
    }
}
