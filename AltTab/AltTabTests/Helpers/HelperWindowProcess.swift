import Cocoa
@testable import AltTab

/// A separate process with one AppKit window (08-05): `osascript` running a JXA script that opens an NSWindow and
/// runs the app loop. AltTab never needs its own windows, so discovery and canary checks probe this process from the
/// test host, the way AltTab reads other apps (cross-process AX, not AppKit's in-process path).
final class HelperWindowProcess {

    /// The window title the helper uses (tests find the window by owner PID, never by title).
    static let title = "AltTab helper window"

    private static let script = """
    ObjC.import('Cocoa');
    var app = $.NSApplication.sharedApplication;
    app.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
    var window = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer(
        $.NSMakeRect(240, 240, 420, 280), $.NSWindowStyleMaskTitled | $.NSWindowStyleMaskClosable,
        $.NSBackingStoreBuffered, false);
    window.setTitle('\(title)');
    window.orderFrontRegardless;
    var space = ObjC.unwrap($.NSProcessInfo.processInfo.environment.objectForKey('ALTTAB_HELPER_SPACE'));
    if (space) {
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.3));
        ObjC.bindFunction('dlopen', ['void *', ['char *', 'int']]);
        $.dlopen('/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight', 1);
        ObjC.bindFunction('SLSMainConnectionID', ['int', []]);
        ObjC.bindFunction('SLSMoveWindowsToManagedSpace', ['void', ['int', 'id', 'long long']]);
        $.SLSMoveWindowsToManagedSpace($.SLSMainConnectionID(), $([window.windowNumber]), parseInt(space));
    }
    app.run;
    """

    let process = Process()
    private(set) var windowID: CGWindowID?

    var pid: pid_t { process.processIdentifier }

    /// Starts the helper and waits (up to `timeout`) until CG lists its window. `space`: the helper moves its own
    /// window there right after showing it (SPI; only the owning process may move a window).
    init(space: UInt64? = nil, timeout: TimeInterval = 5) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", Self.script]
        if let space = space {
            process.environment = ProcessInfo.processInfo.environment.merging(["ALTTAB_HELPER_SPACE": String(space)]) { $1 }
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, windowID == nil {
            windowID = Self.layerZeroWindow(of: process.processIdentifier)
            if windowID == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        }
    }

    deinit {
        stop()
    }

    func stop() {
        if process.isRunning { process.terminate() }
    }

    /// Whether plain AX (`kAXWindows`) lists the helper's window, waiting up to `timeout`. A just-launched app answers
    /// remote-token lookups only once its AX side is up: without this first plain AX read, discovery found 0
    /// elements; with it, 10 of 10 runs found the window (08-05).
    func axListsWindow(timeout: TimeInterval = 3) -> Bool {
        guard let id = windowID else { return false }
        let service = AccessibilityService()
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if (service.axWindowsIfAvailable(for: pid) ?? []).contains(where: { service.windowID(for: $0) == id }) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        return false
    }

    /// The helper's normal (layer 0) window in CGWindowList, if any.
    static func layerZeroWindow(of pid: pid_t) -> CGWindowID? {
        let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return SystemWindowFacts.sample(rows, stamp: 0).rows.first { $0.pid == pid && $0.layer == 0 }?.id
    }
}
