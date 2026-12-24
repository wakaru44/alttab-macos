import XCTest
import CoreGraphics
@testable import AltTab

/// The make-key event records (07-10). Expectations ported from alt-tab-macos `WindowFocusEventTests`: down then
/// up, both coordinate fields finite and off content, same target window and flags on both edges, declared length
/// with zeroed read padding, edges identical except the type, held button kept on both edges, no ID truncation.
final class WindowFocusEventTests: XCTestCase {

    /// The records as `post` sends them, copied out of the pointers.
    private func records(windowID: CGWindowID = 0x1234_5678, leftButtonDown: Bool = false) -> [[UInt8]] {
        WindowFocusEvent.post(windowID: windowID, leftButtonDown: leftButtonDown) { pointer in
            Array(UnsafeBufferPointer(start: pointer, count: WindowFocusEvent.bufferSize))
        }
    }

    private func read<T>(_ record: [UInt8], at offset: Int, as type: T.Type) -> T {
        record.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: type) }
    }

    func testEveryFocusPostsADownFollowedByAnUp() {
        let events = records()
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.map { read($0, at: 0x08, as: UInt32.self) }, [1, 2])
    }

    func testHeldLeftButtonChangesOnlyTheButtonMaskOnBothEdges() {
        var expected = records()
        for index in expected.indices {
            XCTAssertEqual(read(expected[index], at: 0xC4, as: UInt32.self), 0)
            expected[index][0xC4] = 1
        }
        XCTAssertEqual(records(leftButtonDown: true), expected)
    }

    func testGlobalAndWindowCoordinatesAreFiniteAndOutsideContent() {
        for record in records() {
            for offset in [0x10, 0x20] {
                let point = read(record, at: offset, as: CGPoint.self)
                XCTAssertTrue(point.x.isFinite && point.y.isFinite)
                XCTAssertEqual(point, CGPoint(x: 300_000, y: 300_000))
            }
        }
    }

    func testBothEdgesTargetTheSameWindow() {
        for record in records() {
            XCTAssertEqual(read(record, at: 0x3C, as: UInt32.self), 0x1234_5678)
            XCTAssertEqual(record[0x3A], 0x10)
        }
    }

    func testRecordLengthKeepsTheWindowServerReadPaddingZeroed() {
        for record in records() {
            XCTAssertEqual(record.count, 0x100)
            XCTAssertEqual(read(record, at: 0x04, as: UInt32.self), 0xF8)
            XCTAssertTrue(record[0xF8 ..< 0x100].allSatisfy { $0 == 0 })
        }
    }

    func testReleaseChangesOnlyTheEventType() {
        let events = records()
        var release = events[1]
        release[0x08] = events[0][0x08]
        XCTAssertEqual(release, events[0])
    }

    func testUnsignedWindowIdIsNotTruncated() {
        for record in records(windowID: UInt32.max) {
            XCTAssertEqual(read(record, at: 0x3C, as: UInt32.self), UInt32.max)
        }
    }

    func testNextFocusStartsWithANewMouseDown() {
        let first = records(windowID: 1)
        let second = records(windowID: 2)
        XCTAssertEqual(first.map { $0[0x08] }, [1, 2])
        XCTAssertEqual(second.map { $0[0x08] }, [1, 2])
        XCTAssertEqual(read(second[0], at: 0x3C, as: UInt32.self), 2)
    }

    func testPost_returnsEachSendResultInOrder() {
        var sent = 0
        let results = WindowFocusEvent.post(windowID: 7, leftButtonDown: false) { pointer -> UInt8 in
            sent += 1
            return pointer[0x08]
        }
        XCTAssertEqual(sent, 2)
        XCTAssertEqual(results, [1, 2])
    }
}
