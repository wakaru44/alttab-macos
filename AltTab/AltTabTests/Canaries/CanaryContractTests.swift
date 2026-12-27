import Foundation
import Testing
@testable import AltTab

/// The canary harness itself, in the default run (08-04): expectation files, verdicts, the failure message contract
/// and the canary trace. The live canaries (`CanaryTests`) run only through `make canary`.
@Suite("Canary contract")
struct CanaryContractTests {

    @Test("The running macOS has an expectation file covering A1-A12")
    func expectationsForTheRunningMacOS() throws {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        let (expectations, note) = try CanaryExpectations.load(major: major)
        #expect(note == nil, "no macos-\(major).json: \(note ?? "")")
        #expect(expectations.macos == major)
        #expect(Set(expectations.assumptions.keys) == Set((1...12).map { "A\($0)" }))
        for (id, assumption) in expectations.assumptions {
            #expect(!assumption.expect.isEmpty && !assumption.depends.isEmpty, "\(id)")
        }
    }

    @Test("An unknown major uses the newest file and says to confirm and copy it")
    func unknownMajor() throws {
        let (expectations, note) = try CanaryExpectations.load(major: 99)
        #expect(expectations.macos < 99)
        #expect(note?.contains("first run on macOS 99") == true)
    }

    @Test("Equality and upper bounds; a missing value is a change")
    func verdicts() {
        let expect: [String: JSONValue] = ["sameID": .bool(true), "max_goneMs": .int(1000)]
        #expect(CanaryVerdict.mismatches(expect: expect, observed: ["sameID": .bool(true), "goneMs": .int(40)]) == [])
        #expect(CanaryVerdict.mismatches(expect: expect, observed: ["sameID": .bool(false), "goneMs": .int(1400)])
                == ["goneMs: expected <= 1000, observed 1400", "sameID: expected true, observed false"])
        #expect(CanaryVerdict.mismatches(expect: ["max_goneMs": .int(1000)], observed: ["goneMs": .null])
                == ["goneMs: expected <= 1000, observed null"])
    }

    @Test("A deliberately wrong expectation produces the contract message and a trace line")
    func contractMessage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("canary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wrong = folder.appendingPathComponent("wrong.json")
        try Data(#"""
        {"macos": 15, "recorded": "test", "assumptions": {"A4": {"title": "fullscreen re-creates window id",
         "depends": "ADR 0002 update, WindowTree rekey (07-12 N1)", "expect": {"newID": true}}}}
        """#.utf8).write(to: wrong)
        let run = try CanaryRun(environment: ["ALTTAB_CANARY_EXPECTATIONS": wrong.path,
                                              "ALTTAB_CANARY_LOG_DIR": folder.path])
        let message = try #require(try run.verdict("A4", observed: ["newID": .bool(false), "elementResolves": .bool(true)]))
        #expect(message.hasPrefix("MACOS CHANGED A4 (fullscreen re-creates window id): newID: expected true on macOS 15.x, "
                                  + "observed newID=false on macOS \(run.running). Depends: ADR 0002 update, WindowTree "
                                  + "rekey (07-12 N1). Trace: "))
        #expect(try run.verdict("A4", observed: ["newID": .bool(true)]) == nil)
        let lines = try TraceFile.decode(Data(contentsOf: run.trace.url))
        guard case .header(let header) = lines.first else { Issue.record("no header"); return }
        #expect(header.source == "canary")
        let marks = lines.compactMap { line -> String? in
            if case .mark(let mark) = line { return mark.text }
            return nil
        }
        #expect(marks.count == 2)
        #expect(marks.first?.hasPrefix("A4 changed") == true)
        #expect(marks.last?.hasPrefix("A4 pass") == true)
        #expect(throws: CanaryError.self) { try run.verdict("A13", observed: [:]) }
    }
}
