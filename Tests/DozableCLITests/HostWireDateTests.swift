import Foundation
import XCTest
@testable import DozableHost

/// The wire's dates are made and read with formatters made ONCE (a new `ISO8601DateFormatter` per date was most of the
/// daemon's CPU): the bytes written are exactly what a formatter made per date wrote, and everything read before is
/// still read.
final class HostWireDateTests: XCTestCase {
    /// What the encoder did before: a new formatter per date.
    private func oldString(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: d)
    }

    /// What the decoder did before.
    private func oldDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    private struct Box: Codable, Equatable { var at: Date }

    private func dates() -> [Date] {
        var g = SystemRandomNumberGenerator()
        var out: [Date] = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_765_670_610.117),
                           Date(timeIntervalSince1970: 1_765_670_610), Date(timeIntervalSince1970: 1_765_670_610.9999),
                           Date(timeIntervalSince1970: -1_000_000.5), Date(timeIntervalSince1970: 4_102_444_800.001), Date()]
        for _ in 0..<2000 { out.append(Date(timeIntervalSince1970: Double.random(in: -2e9...4e9, using: &g))) }
        return out
    }

    func testEncodingIsByteIdenticalToAFormatterPerDate() throws {
        for d in dates() {
            let got = String(decoding: try HostWire.encoder.encode(Box(at: d)), as: UTF8.self)
            XCTAssertEqual(got, #"{"at":"\#(oldString(d))"}"#)
            XCTAssertEqual(HostWire.isoFormatter().string(from: d), oldString(d))
        }
        // The pretty encoder shares the strategy.
        let pretty = String(decoding: try HostWire.prettyEncoder.encode(Box(at: Date(timeIntervalSince1970: 0))), as: UTF8.self)
        XCTAssertTrue(pretty.contains("\"1970-01-01T00:00:00.000Z\""))
    }

    func testRoundTrip() throws {
        for d in dates() {
            let data = try HostWire.encoder.encode(Box(at: d))
            let back = try HostWire.decoder.decode(Box.self, from: data)
            // Milliseconds on the wire: the same string again, and the same instant to the millisecond.
            XCTAssertEqual(try HostWire.encoder.encode(back), data)
            XCTAssertEqual(back.at.timeIntervalSince1970, d.timeIntervalSince1970, accuracy: 0.001)
            // The same instant the old decoder read (to well under a millisecond).
            let old = try XCTUnwrap(oldDate(oldString(d)))
            XCTAssertEqual(back.at.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 0.000_01)
        }
    }

    func testWithAndWithoutFractionsAndEveryFormReadBefore() throws {
        let forms = ["2026-12-14T00:23:30.117Z", "2026-12-14T00:23:30Z", "2026-12-14T00:23:30.1Z", "2026-12-14T00:23:30.123456Z",
                     "2026-12-14T11:23:30+11:00", "2026-12-14T11:23:30.117+11:00", "2026-12-13T19:23:30-05:00", "2026-12-14T00:23:30.117z"]
        for s in forms {
            let old = try XCTUnwrap(oldDate(s), "the old decoder read \(s)")
            let got = try HostWire.decoder.decode(Box.self, from: Data(#"{"at":"\#(s)"}"#.utf8)).at
            XCTAssertEqual(got.timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 0.001, s)
        }
        XCTAssertEqual(HostWire.parseDate("2026-12-14T00:23:30Z")?.timeIntervalSince1970, 1_797_207_810)
        // Still refused: what was refused before.
        for s in ["", "yesterday", "2026-12-14", "2026-12-14 00:23:30Z"] {
            XCTAssertNil(oldDate(s))
            XCTAssertThrowsError(try HostWire.decoder.decode(Box.self, from: Data(#"{"at":"\#(s)"}"#.utf8)), s)
        }
    }

    /// Shared formatters from many threads at once: the same answers as on one.
    func testConcurrentUse() {
        let ds = Array(dates().prefix(400))
        let want = ds.map(oldString)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for (d, w) in zip(ds, want) {
                XCTAssertEqual(HostWire.isoFormatter().string(from: d), w)
                XCTAssertEqual(HostWire.parseDate(w).map(oldString), w)
            }
        }
    }
}
