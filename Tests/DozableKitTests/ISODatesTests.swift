import XCTest
@testable import DozableKit

/// 893: the shared formatters write exactly what a fresh one wrote, and accept exactly what it accepted.
final class ISODatesTests: XCTestCase {
    private let dates = [0.0, 1_700_000_000.0, 1_700_000_000.123, 1_767_225_599.999, -86_400.5].map { Date(timeIntervalSince1970: $0) }

    func testPlainOutputIsIdenticalToAFreshFormatter() {
        for d in dates { XCTAssertEqual(ISODates.string(d), ISO8601DateFormatter().string(from: d)) }
        XCTAssertEqual(ISODates.string(Date(timeIntervalSince1970: 1_700_000_000)), "2023-11-14T22:13:20Z")
    }

    func testFractionalOutputIsIdenticalToAFreshFormatter() {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for d in dates { XCTAssertEqual(ISODates.fractionalString(d), f.string(from: d)) }
        XCTAssertEqual(ISODates.fractionalString(Date(timeIntervalSince1970: 1_700_000_000.5)), "2023-11-14T22:13:20.500Z")
    }

    func testRoundTrips() throws {
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(try XCTUnwrap(ISODates.date(ISODates.string(d))), d)
        let e = Date(timeIntervalSince1970: 1_700_000_000.25)
        XCTAssertEqual(try XCTUnwrap(ISODates.fractionalDate(ISODates.fractionalString(e))).timeIntervalSince1970, e.timeIntervalSince1970, accuracy: 0.001)
    }

    func testAcceptsExactlyWhatAFreshFormatterAccepted() {
        let inputs = ["2026-11-20T09:30:00Z", "2026-11-20T09:30:00.123Z", "2026-11-20", "2026-11-20T09:30:00+02:00", "", "nope"]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let day = ISO8601DateFormatter()
        day.formatOptions = [.withFullDate]
        for s in inputs {
            XCTAssertEqual(ISODates.date(s), ISO8601DateFormatter().date(from: s), s)
            XCTAssertEqual(ISODates.fractionalDate(s), fractional.date(from: s), s)
            XCTAssertEqual(ISODates.fullDate(s), day.date(from: s), s)
        }
        XCTAssertNil(ISODates.date("2026-11-20T09:30:00.123Z"))
        XCTAssertNil(ISODates.fractionalDate("2026-11-20T09:30:00Z"))
    }

    func testManyThreadsAtOnce() {
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            let d = Date(timeIntervalSince1970: 1_700_000_000 + Double(i))
            XCTAssertEqual(ISODates.date(ISODates.string(d)), d)
        }
    }
}

final class SharedDateFormatsConfiguredTests: XCTestCase {
    func testConfiguredFormatsMatchAFreshFormatter() throws {
        let d = Date(timeIntervalSince1970: 1_700_000_000.789)
        func fresh(_ format: String, _ locale: String?, _ utc: Bool) -> DateFormatter {
            let f = DateFormatter()
            if let locale { f.locale = Locale(identifier: locale) }
            if utc { f.timeZone = TimeZone(identifier: "UTC") }
            f.dateFormat = format
            return f
        }
        for (format, locale, utc) in [("d MMM yyyy", "en_GB", false), ("yyyyMMdd'T'HHmmss'Z'", "en_US_POSIX", true),
                                      ("yyyy-MM-dd", "en_US_POSIX", false), ("yyyyMMdd-HHmmss.SSS", "en_US_POSIX", false),
                                      ("d MMM", nil, false), ("HH:mm", nil, false)] as [(String, String?, Bool)] {
            XCTAssertEqual(SharedDateFormats.string(d, format: format, locale: locale, utc: utc), fresh(format, locale, utc).string(from: d), format)
        }
        XCTAssertEqual(SharedDateFormats.string(d, format: "yyyyMMdd'T'HHmmss'Z'", locale: "en_US_POSIX", utc: true), "20231114T221320Z")
        let m = try XCTUnwrap(SharedDateFormats.date("20260926205953Z", format: "yyyyMMddHHmmss'Z'", locale: "en_US_POSIX", utc: true))
        XCTAssertEqual(m, fresh("yyyyMMddHHmmss'Z'", "en_US_POSIX", true).date(from: "20260926205953Z"))
        XCTAssertNil(SharedDateFormats.date("junk", format: "yyyyMMddHHmmss'Z'", locale: "en_US_POSIX", utc: true))
    }
}
