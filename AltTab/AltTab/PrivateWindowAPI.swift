// Technique credit: alt-tab-macos (https://github.com/lwouis/alt-tab-macos, GPL-3.0) by Louis Pontoise
// and contributors. Independent implementation of the approach; see README "Credits".
import Cocoa
import ApplicationServices

// Private SPI, all in this file (ADR 0002, accepted after founder UAT of 07-06 showed the gaps).
// Every symbol is resolved at runtime with dlsym: when a macOS release removes or renames one, the factory
// returns nil and callers keep the public behaviour. Techniques as used by alt-tab-macos and Hammerspoon.
// None is linked directly, so a missing symbol can never stop the app from loading (08-10).

/// `RTLD_DEFAULT`: search every image loaded in the process.
private nonisolated(unsafe) let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)

// MARK: - The CGWindowID of an AX element

/// `_AXUIElementGetWindow` maps an AX element to its window's CGWindowID; there is no public API for it. It joins AX
/// windows (minimized, titles, raise) with CGWindowList windows. nil: this macOS does not have the symbol.
enum WindowIDLookup {
    typealias Resolver = @Sendable (AXUIElement) -> CGWindowID?
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    static let system = makeIfAvailable()

    static func makeIfAvailable(symbol name: String = "_AXUIElementGetWindow") -> Resolver? {
        guard let symbol = dlsym(rtldDefault, name) else { return nil }
        let getWindow = unsafeBitCast(symbol, to: GetWindow.self)
        return { element in
            var id: CGWindowID = 0
            return getWindow(element, &id) == .success && id != 0 ? id : nil
        }
    }
}

// MARK: - AX elements of windows on other Spaces

/// Finds an app's windows that `kAXWindowsAttribute` does not return (other Spaces, fullscreen Spaces), by
/// building AX elements from remote tokens (`_AXUIElementCreateWithRemoteToken`) for element IDs 0, 1, 2, ...
/// and keeping those whose subrole is a standard window or dialog. Bounded by an ID limit and a time budget per
/// app. IPC with the target app: call on the tracker worker only.
final class RemoteTokenWindowDiscovery {

    private typealias CreateWithRemoteToken = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private let create: CreateWithRemoteToken
    /// Highest element ID tried per app.
    let maxElementID: UInt64
    /// Time budget per app, seconds.
    let budget: TimeInterval

    private init(create: @escaping CreateWithRemoteToken, maxElementID: UInt64, budget: TimeInterval) {
        self.create = create
        self.maxElementID = maxElementID
        self.budget = budget
    }

    /// nil when the SPI is not available on this macOS.
    static func makeIfAvailable(maxElementID: UInt64 = 1000,
                                budget: TimeInterval = 0.1) -> RemoteTokenWindowDiscovery? {
        guard let symbol = dlsym(rtldDefault, "_AXUIElementCreateWithRemoteToken") else { return nil }
        return RemoteTokenWindowDiscovery(create: unsafeBitCast(symbol, to: CreateWithRemoteToken.self),
                                          maxElementID: maxElementID, budget: budget)
    }

    /// The remote token layout: pid (4 bytes), 0 (4), "coco" marker 0x636f636f (4), element ID (8). 20 bytes.
    static func token(pid: pid_t, elementID: UInt64) -> Data {
        var data = Data()
        withUnsafeBytes(of: pid.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: Int32(0x636f_636f).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: elementID.littleEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// Window elements of the app, including those on other Spaces.
    func windowElements(pid: pid_t) -> [AXUIElement] {
        let deadline = Date().addingTimeInterval(budget)
        var found: [AXUIElement] = []
        for elementID in 0..<maxElementID {
            if Date() > deadline { break }
            let token = Self.token(pid: pid, elementID: elementID) as CFData
            guard let element = create(token)?.takeRetainedValue(), Self.isWindow(element) else { continue }
            found.append(element)
        }
        return found
    }

    private static func isWindow(_ element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) == .success,
              let subrole = value as? String else { return false }
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }
}

// MARK: - Focus one exact window, across Spaces and fullscreen

/// Brings one window to the front by its CGWindowID through SkyLight: `_SLPSSetFrontProcessWithOptions` fronts
/// the process with that window (switching Space, including fullscreen Spaces), and the `WindowFocusEvent`
/// down/up records sent through `SLPSPostEventRecordTo` make it the key window.
final class SkyLightWindowFocus {

    private typealias GetProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontProcessWithOptions =
        @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32
    private typealias PostEventRecordTo = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>,
                                                          UnsafeMutablePointer<UInt8>) -> Int32

    /// `kCPSUserGenerated`: the front-process change counts as user initiated.
    private static let userGenerated: UInt32 = 0x200

    private let getProcess: GetProcessForPID
    private let setFront: SetFrontProcessWithOptions
    private let postEvent: PostEventRecordTo

    private init(getProcess: @escaping GetProcessForPID, setFront: @escaping SetFrontProcessWithOptions,
                 postEvent: @escaping PostEventRecordTo) {
        self.getProcess = getProcess
        self.setFront = setFront
        self.postEvent = postEvent
    }

    /// nil when SkyLight or one of the symbols is not available.
    static func makeIfAvailable() -> SkyLightWindowFocus? {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let getProcess = dlsym(rtldDefault, "GetProcessForPID"),
              let setFront = dlsym(rtldDefault, "_SLPSSetFrontProcessWithOptions"),
              let postEvent = dlsym(rtldDefault, "SLPSPostEventRecordTo") else { return nil }
        return SkyLightWindowFocus(getProcess: unsafeBitCast(getProcess, to: GetProcessForPID.self),
                                   setFront: unsafeBitCast(setFront, to: SetFrontProcessWithOptions.self),
                                   postEvent: unsafeBitCast(postEvent, to: PostEventRecordTo.self))
    }

    /// Step 1 of alt-tab-macos `applyFocus`: PSN, then `_SLPSSetFrontProcessWithOptions(wid, kCPSUserGenerated)`.
    /// The return code does not gate the switch (07-08). Returns the code, or nil when the process has no PSN.
    func front(windowID: CGWindowID, pid: pid_t) -> String? {
        var psn = ProcessSerialNumber()
        guard getProcess(pid, &psn) == noErr else { return nil }
        return "setFront=\(setFront(&psn, windowID, Self.userGenerated))"
    }

    /// Step 2: the `WindowFocusEvent` down/up records, left button sampled once (07-10). Returns the codes.
    func makeKey(windowID: CGWindowID, pid: pid_t) -> String {
        var psn = ProcessSerialNumber()
        guard getProcess(pid, &psn) == noErr else { return "makeKey=no PSN" }
        let leftButton = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let keys = WindowFocusEvent.post(windowID: windowID, leftButtonDown: leftButton) { postEvent(&psn, $0) }
        return "makeKey=\(keys) leftButtonDown=\(leftButton)"
    }
}

// MARK: - Spaces: which Spaces are visible, which Spaces hold a window

/// Reads the Space layout through SkyLight (`CGSCopyManagedDisplaySpaces`, `CGSCopySpacesForWindows`), as
/// alt-tab-macos `Spaces.query` does. Used by the switch to verify that the target's Space became visible and to
/// log Space IDs before and after (07-09). Thread-safe (CGS IPC only).
final class SpacesProbe {

    private typealias MainConnectionID = @convention(c) () -> UInt32
    private typealias CopyManagedDisplaySpaces = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindows = @convention(c) (UInt32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias GetActiveSpace = @convention(c) (UInt32) -> UInt64
    private typealias CopyWindowsWithOptionsAndTags = @convention(c) (UInt32, Int, CFArray, Int,
                                                                      UnsafeMutablePointer<Int>,
                                                                      UnsafeMutablePointer<Int>) -> Unmanaged<CFArray>?
    private typealias SpaceSetFrontPSN = @convention(c) (UInt32, UInt64, ProcessSerialNumber) -> Int32
    private typealias GetProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    /// `CGSSpaceMask.all`: every Space that holds the window.
    private static let allSpacesMask: Int32 = 7

    private let connection: UInt32
    private let copyDisplaySpaces: CopyManagedDisplaySpaces
    private let copySpacesForWindows: CopySpacesForWindows
    private let getActiveSpace: GetActiveSpace?
    private var copyWindowsInSpaces: CopyWindowsWithOptionsAndTags?
    private let spaceSetFrontPSN: SpaceSetFrontPSN?
    private let getProcess: GetProcessForPID?

    private init(connection: UInt32, copyDisplaySpaces: @escaping CopyManagedDisplaySpaces,
                 copySpacesForWindows: @escaping CopySpacesForWindows, getActiveSpace: GetActiveSpace?,
                 spaceSetFrontPSN: SpaceSetFrontPSN?, getProcess: GetProcessForPID?) {
        self.connection = connection
        self.copyDisplaySpaces = copyDisplaySpaces
        self.copySpacesForWindows = copySpacesForWindows
        self.getActiveSpace = getActiveSpace
        self.spaceSetFrontPSN = spaceSetFrontPSN
        self.getProcess = getProcess
        copyWindowsInSpaces = dlsym(rtldDefault, "CGSCopyWindowsWithOptionsAndTags")
            .map { unsafeBitCast($0, to: CopyWindowsWithOptionsAndTags.self) }
    }

    /// nil when a symbol is missing.
    static func makeIfAvailable() -> SpacesProbe? {
        _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let main = dlsym(rtldDefault, "CGSMainConnectionID"),
              let display = dlsym(rtldDefault, "CGSCopyManagedDisplaySpaces"),
              let forWindows = dlsym(rtldDefault, "CGSCopySpacesForWindows") else { return nil }
        let connection = unsafeBitCast(main, to: MainConnectionID.self)()
        return SpacesProbe(connection: connection,
                           copyDisplaySpaces: unsafeBitCast(display, to: CopyManagedDisplaySpaces.self),
                           copySpacesForWindows: unsafeBitCast(forWindows, to: CopySpacesForWindows.self),
                           getActiveSpace: dlsym(rtldDefault, "CGSGetActiveSpace")
                               .map { unsafeBitCast($0, to: GetActiveSpace.self) },
                           spaceSetFrontPSN: dlsym(rtldDefault, "SLSSpaceSetFrontPSN")
                               .map { unsafeBitCast($0, to: SpaceSetFrontPSN.self) },
                           getProcess: dlsym(rtldDefault, "GetProcessForPID")
                               .map { unsafeBitCast($0, to: GetProcessForPID.self) })
    }

    /// One display: its identifier, the Space it shows, and all its Spaces.
    struct DisplaySpaces: Equatable {
        let display: String
        let current: UInt64
        let spaces: [UInt64]
    }

    /// Every display with its current Space and its Spaces (07-11: two displays, the target may be on either).
    func displays() -> [DisplaySpaces] {
        guard let displays = copyDisplaySpaces(connection)?.takeRetainedValue() as? [NSDictionary] else { return [] }
        return Self.displays(in: displays)
    }

    /// Parses `CGSCopyManagedDisplaySpaces` output. Pure (tests).
    static func displays(in raw: [NSDictionary]) -> [DisplaySpaces] {
        raw.compactMap { display in
            guard let current = (display["Current Space"] as? NSDictionary)?["id64"] as? UInt64 else { return nil }
            let spaces = (display["Spaces"] as? [NSDictionary] ?? []).compactMap { $0["id64"] as? UInt64 }
            return DisplaySpaces(display: display["Display Identifier"] as? String ?? "?", current: current,
                                 spaces: spaces)
        }
    }

    /// Window IDs on one Space (upstream `CGSCallScheduler.windowsInSpaces`, options bit 1: include windows of apps
    /// assigned to all Spaces). Empty when unavailable.
    func windows(inSpace space: UInt64) -> [CGWindowID] {
        guard let copy = copyWindowsInSpaces else { return [] }
        var setTags = 0
        var clearTags = 0
        let spaces = [NSNumber(value: space)] as CFArray
        guard let ids = copy(connection, 0, spaces, 1 << 1, &setTags, &clearTags)?.takeRetainedValue()
            as? [NSNumber] else { return [] }
        return ids.map { CGWindowID($0.uint32Value) }
    }

    /// Visible Spaces and per-window membership, sampled together (07-12; upstream `Spaces.query` with the window
    /// map, one query per Space). nil when the layout or the membership could not be read.
    func snapshot() -> SpaceSnapshot? {
        let stamp = EvidenceClock.next()
        let layout = displays()
        guard !layout.isEmpty, copyWindowsInSpaces != nil else { return nil }
        var membership: [CGWindowID: [UInt64]] = [:]
        for space in layout.flatMap({ $0.spaces }) {
            for id in windows(inSpace: space) { membership[id, default: []].append(space) }
        }
        guard !membership.isEmpty else { return nil }
        return SpaceSnapshot(visible: Set(layout.map { $0.current }), membership: membership, stamp: stamp)
    }

    /// The active Space (the one with keyboard focus); nil when the SPI is missing.
    func activeSpace() -> UInt64? {
        getActiveSpace.map { $0(connection) }
    }

    /// Makes `pid` the front process remembered by Space `space` only (upstream `restoreOriginSpaceFront`, #4507).
    /// Returns the CGError, or nil when unavailable.
    func setFrontProcess(_ pid: pid_t, ofSpace space: UInt64) -> Int32? {
        guard let setFront = spaceSetFrontPSN, let getProcess = getProcess else { return nil }
        var psn = ProcessSerialNumber()
        guard getProcess(pid, &psn) == noErr else { return nil }
        return setFront(connection, space, psn)
    }

    /// The Space shown on each display ("Current Space" of every managed display).
    func visibleSpaces() -> [UInt64] {
        guard let displays = copyDisplaySpaces(connection)?.takeRetainedValue() as? [NSDictionary] else { return [] }
        return Self.visibleSpaces(in: displays)
    }

    /// Parses `CGSCopyManagedDisplaySpaces` output. Pure (tests).
    static func visibleSpaces(in displays: [NSDictionary]) -> [UInt64] {
        displays.compactMap { ($0["Current Space"] as? NSDictionary)?["id64"] as? UInt64 }
    }

    /// The Spaces that hold the window; empty when unknown.
    func spaces(of windowID: CGWindowID) -> [UInt64] {
        let ids = [NSNumber(value: windowID)] as CFArray
        guard let spaces = copySpacesForWindows(connection, Self.allSpacesMask, ids)?.takeRetainedValue()
            as? [NSNumber] else { return [] }
        return spaces.map { $0.uint64Value }
    }
}
