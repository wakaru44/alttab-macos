import Cocoa
import ApplicationServices
@testable import AltTab

/// Builders for window-tree facts in tests.
enum TreeFacts {
    /// A distinct, comparable stand-in for a window's AX element (an app element of a fake PID).
    static func element(_ tag: Int32) -> AXUIElement {
        AXUIElementCreateApplication(900_000 + tag)
    }

    static func app(_ pid: pid_t, name: String? = nil, hidden: Bool = false) -> AppFact {
        AppFact(pid: pid, name: name ?? "App\(pid)", isHidden: hidden)
    }

    static func ax(_ id: CGWindowID, pid: pid_t, title: String? = nil, minimized: Bool = false,
                   element: AXUIElement? = nil, isWindow: Bool? = true) -> AXWindowFact {
        AXWindowFact(id: id, pid: pid, title: title ?? "W\(id)", isMinimized: minimized,
                     element: element ?? Self.element(Int32(id)), isWindow: isWindow)
    }

    static func cg(_ id: CGWindowID, pid: pid_t, onScreen: Bool = true, layer: Int = 0,
                   size: CGFloat = 400, alpha: Double = 1, title: String = "") -> CGWindowFact {
        CGWindowFact(id: id, pid: pid, layer: layer, bounds: CGRect(x: 10, y: 20, width: size, height: size),
                     isOnScreen: onScreen, alpha: alpha, title: title)
    }

    static func scan(_ apps: [AppScan], cg: [CGWindowFact], full: Bool = true) -> SystemScan {
        SystemScan(apps: apps, cgWindows: cg, isFull: full)
    }
}
