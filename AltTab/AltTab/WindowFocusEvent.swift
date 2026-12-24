// Technique credit: alt-tab-macos (https://github.com/lwouis/alt-tab-macos, GPL-3.0) by Louis Pontoise
// and contributors. Independent implementation of the approach; see README "Credits".
import CoreGraphics

/// The event records that make a window key through `SLPSPostEventRecordTo` (07-10): a synthetic left-mouse
/// down followed by its matching up, aimed at a point outside any content.
///
/// Layout per alt-tab-macos `WindowFocusEventSpecs.md` (local copy in
/// `.planning/foreman/work/codex-switch/upstream/`), implemented here from that spec:
/// - 0x04: declared record length 0xF8; the buffer is 0x100 zero-filled bytes because WindowServer on
///   macOS 14.7.4+ can read past the declared length;
/// - 0x08: event type, 1 = left mouse down, 2 = left mouse up (both edges are always sent, in that order: an
///   unmatched down leaves clients such as SDL with a pending focus click);
/// - 0x10 and 0x20: global and window-relative location, both a finite off-content point (a NaN can be sanitized
///   into content, a point near the frame can hit a resize region, a zero global location means the screen origin);
/// - 0x3A: required flag 0x10;
/// - 0x3C: the target CGWindowID (UInt32, little-endian);
/// - 0xC4: button mask (CGEvent field 108), sampled once and kept on both edges while the button is held (a zero mask
///   on the up ends a file drag in the receiving app).
/// The two records are identical except for the event type.
enum WindowFocusEvent {

    static let bufferSize = 0x100
    static let declaredLength: UInt8 = 0xF8
    static let offContentPoint = CGPoint(x: 300_000, y: 300_000)

    enum Edge: UInt8 {
        case mouseDown = 0x01
        case mouseUp = 0x02
    }

    /// The down and up records, in sending order.
    static func records(windowID: CGWindowID, leftButtonDown: Bool) -> [[UInt8]] {
        var record = [UInt8](repeating: 0, count: bufferSize)
        record[0x04] = declaredLength
        record[0x3A] = 0x10
        record[0xC4] = leftButtonDown ? 1 : 0
        write(offContentPoint, into: &record, at: 0x10)
        write(offContentPoint, into: &record, at: 0x20)
        write(windowID.littleEndian, into: &record, at: 0x3C)
        return [Edge.mouseDown, Edge.mouseUp].map { edge in
            var copy = record
            copy[0x08] = edge.rawValue
            return copy
        }
    }

    /// Builds both records (left button sampled once) and hands each to `send`, which must consume the pointer
    /// synchronously. Returns `send`'s results in order.
    static func post<Result>(windowID: CGWindowID, leftButtonDown: Bool,
                             send: (UnsafeMutablePointer<UInt8>) -> Result) -> [Result] {
        records(windowID: windowID, leftButtonDown: leftButtonDown).map { record in
            var bytes = record
            return bytes.withUnsafeMutableBufferPointer { buffer in
                // Force unwrap safe: the buffer has bufferSize (> 0) elements.
                send(buffer.baseAddress!) // swiftlint:disable:this force_unwrapping
            }
        }
    }

    private static func write<T>(_ value: T, into record: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { raw in
            for (index, byte) in raw.enumerated() { record[offset + index] = byte }
        }
    }
}
