import Cocoa
import ApplicationServices
import XCTest
@testable import AltTab

/// One `make canary` run: the expectations for the running macOS and the canary trace.
final class CanaryRun {
    let expectations: CanaryExpectations
    let note: String?
    /// `26.7.3 (25G342)`.
    let running: String
    let trace: CanaryTrace

    init(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = ProcessInfo.processInfo.operatingSystemVersionString
            .components(separatedBy: "Build ").last?.trimmingCharacters(in: CharacterSet(charactersIn: ") ")) ?? "?"
        running = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion) (\(build))"
        // make passes unset variables as empty strings.
        let setting = { (key: String) in environment[key].flatMap { $0.isEmpty ? nil : $0 } }
        (expectations, note) = try CanaryExpectations.load(major: version.majorVersion,
                                                           override: setting("ALTTAB_CANARY_EXPECTATIONS"))
        let directory = setting("ALTTAB_CANARY_LOG_DIR").map { URL(fileURLWithPath: $0) }
            ?? CanaryTrace.defaultDirectory
        trace = try CanaryTrace(directory: directory, header: TraceHeader(
            source: "canary", build: "AltTabTests canary", macos: ProcessInfo.processInfo.operatingSystemVersionString,
            note: note ?? "checked against macos-\(expectations.macos).json"))
        // `make canary` shows lines starting like this.
        if let note = note { print("canary setup: \(note)") }
    }

    /// nil when the assumption holds; the contract message when macOS changed.
    func verdict(_ id: String, observed: [String: JSONValue]) throws -> String? {
        guard let assumption = expectations.assumptions[id] else { throw CanaryError.unknownAssumption(id) }
        let mismatches = CanaryVerdict.mismatches(expect: assumption.expect, observed: observed)
        let detail = JSONValue.object(observed).canonical
        guard !mismatches.isEmpty else {
            trace.record(id, verdict: "pass", detail: detail)
            return nil
        }
        trace.record(id, verdict: "changed", detail: detail)
        return CanaryVerdict.message(id: id, assumption: assumption, mismatches: mismatches,
                                     expectedOn: expectations.macos, running: running, trace: trace.url.path)
    }
}

/// Live checks of AltTab's macOS assumptions A1-A13 (08-04, 08-CONTEXT §4). Own windows only. Opt-in: every test
/// skips unless `make canary` runs it; focus, fullscreen and Space switching also need `DISRUPTIVE=1`.
final class CanaryTests: XCTestCase {

    private static var run: CanaryRun?
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        try CanaryGate.requireCanaryRun()
        if Self.run == nil { Self.run = try CanaryRun() }
    }

    override func tearDown() {
        windows.forEach(CanaryWindows.close)
        windows.removeAll()
        super.tearDown()
    }

    private func window() -> (NSWindow, CGWindowID) {
        let made = CanaryWindows.make()
        windows.append(made.0)
        return made
    }

    /// Runs a canary body: its observed values are checked against the expectation; a skip is traced with its reason.
    private func canary(_ id: String, _ body: () throws -> [String: JSONValue]) throws {
        guard let run = Self.run else { return XCTFail("no canary run") }
        do {
            if let message = try run.verdict(id, observed: try body()) { XCTFail(message) }
        } catch let skip as CanarySkip {
            run.trace.record(id, verdict: "skipped", detail: skip.reason)
            throw XCTSkip(skip.reason)
        }
    }

    private static func ms(_ seconds: TimeInterval?) -> JSONValue {
        seconds.map { .int(Int64(($0 * 1000).rounded())) } ?? .null
    }

    // MARK: Without focus changes

    func testA1_axListsOnlyCurrentSpaceWindows() throws {
        try canary("A1") {
            try CanaryGate.requireAX()
            let probe = try CanaryGate.requireSpaces()
            let (_, id) = window()
            guard CanaryWindows.axElement(of: id) != nil else { throw CanarySkip("canary setup: AX does not list our window") }
            guard let spaces = CanaryWindows.otherSpace(for: id, probe: probe) else {
                throw CanarySkip("canary setup: needs >= 2 Spaces on the display of the test window")
            }
            guard CanaryWindows.move(id, toSpace: spaces.other) else { throw CanarySkip("canary setup: move SPI missing") }
            CanaryWindows.spin(until: { probe.spaces(of: id) == [spaces.other] }, timeout: 1)
            defer { _ = CanaryWindows.move(id, toSpace: spaces.current) }
            return ["listedAfterMove": .bool(CanaryWindows.axElement(of: id) != nil),
                    "inCGAfterMove": .bool(CanaryWindows.cgIDs().contains(id)),
                    "movedTo": .int(Int64(spaces.other))]
        }
    }

    func testA2_cgListsMinimizedAndHiddenWindows() throws {
        try canary("A2") {
            let (minimized, minimizedID) = window()
            minimized.miniaturize(nil)
            CanaryWindows.spin(until: { minimized.isMiniaturized }, timeout: 2)
            let minimizedListed = CanaryWindows.cgIDs().contains(minimizedID)
            let (_, hiddenID) = window()
            NSApp.hide(nil)
            CanaryWindows.spin(until: { NSApp.isHidden }, timeout: 2)
            let hiddenListed = CanaryWindows.cgIDs().contains(hiddenID)
            NSApp.unhide(nil)
            return ["minimizedListed": .bool(minimizedListed), "hiddenListed": .bool(hiddenListed)]
        }
    }

    func testA3_destroyedWindowLeavesCGAndIDsAreNotReused() throws {
        try canary("A3") {
            // The window server window lives as long as the NSWindow: close it and let it be deallocated.
            var id: CGWindowID = 0
            autoreleasepool {
                var closing: NSWindow? = CanaryWindows.make().0
                id = CGWindowID(closing?.windowNumber ?? 0)
                closing?.close()
                closing = nil
            }
            let gone = CanaryWindows.spin(until: { !CanaryWindows.cgIDs().contains(id) }, timeout: 5)
            let fresh = (0..<20).map { _ in window().1 }
            return ["goneMs": Self.ms(gone), "idReused": .bool(fresh.contains(id))]
        }
    }

    func testA5_remoteTokenFindsAnOtherSpaceWindow() throws {
        try canary("A5") {
            try CanaryGate.requireAX()
            let probe = try CanaryGate.requireSpaces()
            guard let discovery = RemoteTokenWindowDiscovery.makeIfAvailable() else {
                return ["found": .bool(false), "symbol": .string("missing")]
            }
            // Observed fact (08-04): for our own process remote tokens find nothing; AX to self is answered in-process.
            let ownElements = discovery.windowElements(pid: getpid()).count
            // The assumption is about other apps (08-05, foreman): a separate helper process with one window.
            let helper = try HelperWindowProcess()
            defer { helper.stop() }
            guard let id = helper.windowID, helper.axListsWindow() else {
                throw CanarySkip("canary setup: the helper process showed no window AX can list")
            }
            let search = { () -> (found: Bool, elements: Int) in
                let service = AccessibilityService()
                let elements = discovery.windowElements(pid: helper.pid)
                return (elements.contains { service.windowID(for: $0) == id }, elements.count)
            }
            let onCurrentSpace = search()
            guard let spaces = CanaryWindows.otherSpace(for: id, probe: probe) else {
                throw CanarySkip("canary setup: needs >= 2 Spaces on the display of the helper window")
            }
            helper.stop()
            // A second helper moves its own window to the other Space (only the owner may move a window).
            let away = try HelperWindowProcess(space: spaces.other)
            defer { away.stop() }
            guard let awayID = away.windowID,
                  CanaryWindows.spin(until: { probe.spaces(of: awayID) == [spaces.other] }, timeout: 2) != nil else {
                throw CanarySkip("canary setup: the helper could not put its window on Space \(spaces.other) "
                                 + "(found on the current Space: \(onCurrentSpace.found))")
            }
            let service = AccessibilityService()
            _ = service.axWindowsIfAvailable(for: away.pid) // wakes the app's AX side (it lists only current-Space windows)
            let elements = discovery.windowElements(pid: away.pid)
            return ["found": .bool(elements.contains { service.windowID(for: $0) == awayID }),
                    "foundOnCurrentSpace": .bool(onCurrentSpace.found), "ownProcessElements": .int(Int64(ownElements)),
                    "windowElements": .int(Int64(elements.count))]
        }
    }

    func testA7_spaceLayoutParses() throws {
        try canary("A7") {
            guard let probe = SpacesProbe.makeIfAvailable() else {
                return ["layoutParses": .bool(false), "ownWindowMembershipKnown": .bool(false)]
            }
            let (_, id) = window()
            // The production placement path (snapshot from windows per Space), given a moment to see a new window.
            let known = CanaryWindows.spin(until: { probe.snapshot()?.isVisible(id) != nil }, timeout: 2) != nil
            return ["layoutParses": .bool(!probe.displays().isEmpty),
                    "ownWindowMembershipKnown": .bool(known),
                    "spacesForWindow": .int(Int64(probe.spaces(of: id).count)),
                    "displays": .int(Int64(probe.displays().count))]
        }
    }

    func testA9_namesEmptyWithoutScreenRecording() throws {
        try canary("A9") {
            guard !CGPreflightScreenCaptureAccess() else {
                throw CanarySkip("canary setup: Screen Recording is granted for \(Bundle.main.bundlePath); "
                              + "A9 is testable only without it")
            }
            let others = CanaryWindows.cgRows().rows.filter { $0.pid != getpid() && $0.layer == 0 }
            guard !others.isEmpty else { throw CanarySkip("canary setup: no other app has a window") }
            return ["otherAppNamesEmpty": .bool(others.allSatisfy { $0.title.isEmpty }),
                    "otherRows": .int(Int64(others.count))]
        }
    }

    func testA10_axCallToStoppedProcessIsBounded() throws {
        try canary("A10") {
            try CanaryGate.requireAX()
            // A GUI app that answers AX, so that only being stopped explains a timeout (08-11).
            let helper = try HelperWindowProcess()
            let pid = helper.pid
            defer { kill(pid, SIGKILL) } // SIGTERM would wait for a stopped process
            guard helper.axListsWindow() else {
                throw CanarySkip("canary setup: the helper process showed no window AX can list")
            }
            // The timeout AltTab relies on: set once on the system-wide element, for every element of this process.
            var timeoutSet = AXError.failure
            _ = AccessibilityService(setMessagingTimeout: { element, seconds in
                timeoutSet = AXUIElementSetMessagingTimeout(element, seconds)
                return timeoutSet
            })
            let before = Self.readWindows(of: pid)
            kill(pid, SIGSTOP)
            let stopped = CanaryWindows.spin(until: { Self.isStopped(pid) }, timeout: 2) != nil
            let during = Self.readWindows(of: pid)
            kill(pid, SIGCONT)
            // Late answers to the timed-out read may come first: give the app a moment.
            let answersAgain = CanaryWindows.spin(until: { Self.readWindows(of: pid)?.error == .success }, timeout: 5)
            return ["timeoutSet": .bool(timeoutSet == .success), "answersBefore": .bool(before?.error == .success),
                    "stopped": .bool(stopped), "error": during.map { .int(Int64($0.error.rawValue)) } ?? .null,
                    "stoppedCallMs": Self.ms(during?.seconds), "answersAfter": .bool(answersAgain != nil)]
        }
    }

    /// One `kAXWindows` read off main; nil when it has not returned after `deadline` (the canary then fails and its
    /// cleanup kills the app, instead of hanging).
    private static func readWindows(of pid: pid_t, deadline: TimeInterval = 10) -> (error: AXError, seconds: TimeInterval)? {
        final class Box: @unchecked Sendable { var result: (AXError, TimeInterval)? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var value: CFTypeRef?
            let start = Date()
            let error = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid),
                                                      kAXWindowsAttribute as CFString, &value)
            box.result = (error, Date().timeIntervalSince(start))
            done.signal()
        }
        return done.wait(timeout: .now() + deadline) == .success ? box.result : nil
    }

    private static func isStopped(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&name, 4, &info, &size, nil, 0) == 0 && size > 0 && info.kp_proc.p_stat == SSTOP
    }

    func testA13_aChildElementNamesItsWindow() throws {
        try canary("A13") {
            try CanaryGate.requireAX()
            let helper = try HelperWindowProcess()
            defer { helper.stop() }
            let service = AccessibilityService()
            guard helper.axListsWindow(), let id = helper.windowID,
                  let window = service.axWindows(for: helper.pid).first(where: { service.windowID(for: $0) == id }) else {
                throw CanarySkip("canary setup: the helper process showed no window AX can list")
            }
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &value)
            guard let child = (value as? [AXUIElement])?.first else {
                throw CanarySkip("canary setup: the helper window has no child element")
            }
            let same = { (element: AXUIElement?) in element.map { CFEqual($0, window) } ?? false }
            return ["windowIsItself": .bool(same(service.windowElement(for: window))),
                    "childNamesWindow": .bool(same(service.windowElement(for: child))),
                    "childHasWindowID": .bool(service.windowID(for: child) == id)]
        }
    }

    func testA12_unminimizeThroughAXKeepsTheID() throws {
        try canary("A12") {
            try CanaryGate.requireAX()
            let (minimized, id) = window()
            minimized.miniaturize(nil)
            CanaryWindows.spin(until: { minimized.isMiniaturized }, timeout: 2)
            guard let element = CanaryWindows.axElement(of: id) else {
                throw CanarySkip("canary setup: AX does not list our minimized window")
            }
            _ = CanaryWindows.onMain {
                AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            let restored = CanaryWindows.spin(until: { !minimized.isMiniaturized }, timeout: 3) != nil
            let currentID = CanaryWindows.onMain { AccessibilityService().windowID(for: element) }
            return ["restored": .bool(restored),
                    "sameID": .bool(CGWindowID(minimized.windowNumber) == id && currentID == id)]
        }
    }

    // MARK: Focus, fullscreen and Space changes (DISRUPTIVE=1)

    func testA4_fullscreenKeepsTheAXElementResolvable() throws {
        try canary("A4") {
            try CanaryGate.requireDisruptive("A4 animates a fullscreen transition")
            try CanaryGate.requireAX()
            let (fullscreen, id) = window()
            guard let element = CanaryWindows.axElement(of: id) else {
                throw CanarySkip("canary setup: AX does not list our window")
            }
            fullscreen.toggleFullScreen(nil)
            guard CanaryWindows.spin(until: { fullscreen.styleMask.contains(.fullScreen) }, timeout: 5) != nil else {
                throw CanarySkip("canary setup: the window did not enter fullscreen")
            }
            CanaryWindows.spin(until: { false }, timeout: 1)
            let newID = CGWindowID(fullscreen.windowNumber)
            let resolved = CanaryWindows.onMain { AccessibilityService().windowID(for: element) }
            return ["elementResolves": .bool(resolved == newID), "newID": .bool(newID != id)]
        }
    }

    func testA6_skyLightSymbolsResolveAndFrontReturnsZero() throws {
        try canary("A6") {
            try CanaryGate.requireDisruptive("A6 brings the test host to the front")
            let focus = SkyLightWindowFocus.makeIfAvailable()
            let spaces = SpacesProbe.makeIfAvailable()
            guard let focus = focus else { return ["symbolsResolved": .bool(false)] }
            let (_, id) = window()
            let code = focus.front(windowID: id, pid: getpid())?.components(separatedBy: "=").last.flatMap { Int64($0) }
            let restore = spaces?.activeSpace().flatMap { spaces?.setFrontProcess(getpid(), ofSpace: $0) }
            return ["symbolsResolved": .bool(restore != nil), "setFrontCode": code.map { .int($0) } ?? .null]
        }
    }

    func testA8_spaceChangeNotificationAndOnScreenLag() throws {
        try canary("A8") {
            try CanaryGate.requireDisruptive("A8 switches the current Space (Control-Right, then Control-Left)")
            try CanaryGate.requireAX()
            let (_, id) = window()
            var notifiedAt: Date?
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
                notifiedAt = notifiedAt ?? Date()
            }
            defer { NSWorkspace.shared.notificationCenter.removeObserver(token) }
            Self.postSpaceKey(right: true)
            defer {
                Self.postSpaceKey(right: false)
                CanaryWindows.spin(until: { false }, timeout: 1)
            }
            guard CanaryWindows.spin(until: { notifiedAt != nil }, timeout: 3) != nil, let notified = notifiedAt else {
                throw CanarySkip("canary setup: no Space change (needs a Space to the right and the Control-Right "
                              + "Mission Control shortcut)")
            }
            let offScreen = CanaryWindows.spin(until: {
                CanaryWindows.cgRows().rows.first { $0.id == id }?.isOnScreen == false
            }, timeout: 3)
            let lag = offScreen.map { _ in Date().timeIntervalSince(notified) }
            return ["notified": .bool(true), "onScreenLagMs": Self.ms(lag)]
        }
    }

    func testA11_makeKeyRecordsMakeTheWindowKey() throws {
        try canary("A11") {
            try CanaryGate.requireDisruptive("A11 changes the key window of the test host")
            guard let focus = SkyLightWindowFocus.makeIfAvailable() else { return ["keyWindowChanged": .bool(false)] }
            let (first, _) = window()
            let (second, secondID) = window()
            NSApp.activate(ignoringOtherApps: true)
            first.makeKeyAndOrderFront(nil)
            CanaryWindows.spin(until: { NSApp.keyWindow === first }, timeout: 1)
            let codes = focus.makeKey(windowID: secondID, pid: getpid())
            let changed = CanaryWindows.spin(until: { NSApp.keyWindow === second }, timeout: 1) != nil
            return ["keyWindowChanged": .bool(changed), "codes": .string(codes)]
        }
    }

    /// Control-Arrow (Mission Control: move one Space), posted as a key event.
    private static func postSpaceKey(right: Bool) {
        let key: CGKeyCode = right ? 0x7C : 0x7B
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)
            event?.flags = .maskControl
            event?.post(tap: .cghidEventTap)
        }
    }
}
