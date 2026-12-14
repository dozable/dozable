import Foundation

/// 893: the shared ISO-8601 formatters. A new `ISO8601DateFormatter` per call opens ICU under its global lock (~0.3 ms
/// each), so each configuration is made ONCE here. All are configured at creation and never changed after, and a
/// configured `ISO8601DateFormatter` is safe to use from many threads at once. UTC (`Z`), as `ISO8601DateFormatter()` is.
public enum ISODates {
    nonisolated(unsafe) private static let plainFormatter = ISO8601DateFormatter()
    nonisolated(unsafe) private static let fractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let fullDateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withFullDate]
        return f
    }()

    /// `2026-11-20T09:30:00Z` — what `ISO8601DateFormatter().string(from:)` writes.
    public static func string(_ d: Date) -> String { plainFormatter.string(from: d) }
    /// `2026-11-20T09:30:00.123Z`.
    public static func fractionalString(_ d: Date) -> String { fractionalFormatter.string(from: d) }
    /// Parses what `string` writes (no fractions), and nothing else.
    public static func date(_ s: String) -> Date? { plainFormatter.date(from: s) }
    /// Parses what `fractionalString` writes (fractions required), and nothing else.
    public static func fractionalDate(_ s: String) -> Date? { fractionalFormatter.date(from: s) }
    /// Parses `2026-11-20`.
    public static func fullDate(_ s: String) -> Date? { fullDateFormatter.date(from: s) }
}

/// 893: shared `DateFormatter`s, made once. A `DateFormatter` configured at creation and never changed is safe to share
/// across threads on current macOS. The ones that follow the Mac use the auto-updating time zone and locale, so a
/// long-running daemon still follows a change of time zone as a fresh formatter per call did.
public enum SharedDateFormats {
    // MARK: any fixed configuration, cached

    private struct Key: Hashable { var format: String; var locale: String?; var utc: Bool }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: DateFormatter] = [:]

    /// The shared formatter for a fixed configuration, made on first use. `locale` nil follows the Mac's locale and
    /// `utc` false its time zone (both auto-updating), as a fresh `DateFormatter()` did.
    private static func formatter(_ format: String, locale: String?, utc: Bool) -> DateFormatter {
        let key = Key(format: format, locale: locale, utc: utc)
        lock.lock(); defer { lock.unlock() }
        if let f = cache[key] { return f }
        let f = DateFormatter()
        f.locale = locale.map { Locale(identifier: $0) } ?? .autoupdatingCurrent
        f.timeZone = utc ? TimeZone(identifier: "UTC") : .autoupdatingCurrent
        f.dateFormat = format
        cache[key] = f
        return f
    }

    /// `d` in `format`, with the shared formatter for that configuration.
    public static func string(_ d: Date, format: String, locale: String? = nil, utc: Bool = false) -> String {
        formatter(format, locale: locale, utc: utc).string(from: d)
    }
    /// `s` parsed in `format`, with the shared formatter for that configuration.
    public static func date(_ s: String, format: String, locale: String? = nil, utc: Bool = false) -> Date? {
        formatter(format, locale: locale, utc: utc).date(from: s)
    }
}
