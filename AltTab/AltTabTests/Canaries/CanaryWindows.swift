import Cocoa
import ApplicationServices
import XCTest
@testable import AltTab

/// Own windows and live reads for the canaries (08-04). Nothing here touches another app's windows.
enum CanaryWindows {

    /// A titled, resizable window of the test host, on screen, listed by CG. Close it with `close`.
    static func make(_ title: String = "AltTab canary") -> (NSWindow, CGWindowID) {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 420, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.collectionBehavior = [.fullScreenPrimary]
        window.makeKeyAndOrderFront(nil)
        let id = CGWindowID(window.windowNumber)
        _ = spin(until: { cgIDs().contains(id) }, timeout: 2)
        return (window, id)
    }

    static func close(_ window: NSWindow) {
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
            _ = spin(until: { !window.styleMask.contains(.fullScreen) }, timeout: 3)
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.close()
    }

    /// Every window ID the window server has (`.optionAll`), from the production parser.
    static func cgIDs() -> Set<CGWindowID> {
        cgRows().ids
    }

    static func cgRows() -> CGSample {
        let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return SystemWindowFacts.sample(rows, stamp: 0)
    }

    /// Runs the main run loop until `condition` holds or `timeout` passes; returns the seconds it took, nil on timeout.
    @discardableResult
    static func spin(until condition: () -> Bool, timeout: TimeInterval) -> TimeInterval? {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if condition() { return Date().timeIntervalSince(start) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition() ? Date().timeIntervalSince(start) : nil
    }

    /// AX requests to our own process do not go through IPC: AppKit answers them in-process, on the calling thread
    /// (a `kAXMinimized` write calls `-[NSWindow deminiaturize:]` there). So they run on main (canary run 2026-12-27:
    /// off main, AppKit trapped). This is AppKit's in-process path, not the IPC path AltTab uses for other apps.
    static func onMain<T>(_ work: () -> T) -> T {
        dispatchPrecondition(condition: .onQueue(.main))
        return work()
    }

    /// The AX element of one of our windows, by ID (AX lists minimized windows too); nil when AX does not list it.
    static func axElement(of id: CGWindowID) -> AXUIElement? {
        onMain {
            let service = AccessibilityService()
            return service.axWindowsIfAvailable(for: getpid())?.first { service.windowID(for: $0) == id }
        }
    }

    // MARK: Spaces (SPI, own windows only)

    private typealias MainConnection = @convention(c) () -> UInt32
    private typealias MoveWindows = @convention(c) (UInt32, CFArray, UInt64) -> Void

    /// Moves our window to `space` with `SLSMoveWindowsToManagedSpace` (test-only SPI, 08-CONTEXT D7). False when the
    /// symbols are missing.
    static func move(_ id: CGWindowID, toSpace space: UInt64) -> Bool {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        let handle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let main = dlsym(handle, "CGSMainConnectionID"),
              let moveSymbol = dlsym(handle, "SLSMoveWindowsToManagedSpace") ?? dlsym(handle, "CGSMoveWindowsToManagedSpace")
        else { return false }
        let connection = unsafeBitCast(main, to: MainConnection.self)()
        unsafeBitCast(moveSymbol, to: MoveWindows.self)(connection, [NSNumber(value: id)] as CFArray, space)
        return true
    }

    /// The display holding the window, and another Space on it; nil (with the reason) when there is none.
    static func otherSpace(for id: CGWindowID, probe: SpacesProbe) -> (current: UInt64, other: UInt64)? {
        // A window created a moment ago may not have a Space yet.
        spin(until: { !probe.spaces(of: id).isEmpty }, timeout: 1)
        let current = probe.spaces(of: id).first
        guard let display = probe.displays().first(where: { display in current.map(display.spaces.contains) ?? false }),
              let here = current, let other = display.spaces.first(where: { $0 != here }) else { return nil }
        return (here, other)
    }
}

/// A canary that cannot set up: the reason goes to the canary trace, then the test is skipped with it.
struct CanarySkip: Error {
    let reason: String

    init(_ reason: String) { self.reason = reason }
}

/// Setup gates: a canary that cannot run says what it needs and is skipped, never green (08-CONTEXT §4).
enum CanaryGate {
    static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static func requireCanaryRun() throws {
        guard environment["ALTTAB_CANARY"] == "1" else {
            throw XCTSkip("canary: runs only through `make canary` (live macOS, opt-in)")
        }
    }

    static func requireAX() throws {
        guard AXIsProcessTrusted() else {
            throw CanarySkip("canary setup: AX not trusted for \(Bundle.main.bundlePath)")
        }
    }

    static func requireDisruptive(_ what: String) throws {
        guard environment["ALTTAB_CANARY_DISRUPTIVE"] == "1" else {
            throw CanarySkip("canary setup: \(what); run `make canary DISRUPTIVE=1` while nobody is using the Mac")
        }
    }

    static func requireSpaces() throws -> SpacesProbe {
        guard let probe = SpacesProbe.makeIfAvailable() else {
            throw CanarySkip("canary setup: Space SPI missing (A7 reports it as a change)")
        }
        return probe
    }
}
