import Foundation

/// 934 — what a ping's answer cost, part by part (`HostStatus.pingTimings`, milliseconds). A ping (`doz daemon status`, and
/// the "another build" note every command without `-q` asks for) took ~4 s on a Mac with 64 session records, and pings
/// queued behind each other; the parts are timed for good so a slow one is named, not guessed. A ping of 250 ms or more
/// leaves one line in the daemon's log.
public final class PingTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var parts: [String: Double] = [:]
    public let start = DispatchTime.now()

    public init() {}

    /// Milliseconds since `start`.
    public func elapsed() -> Double { Self.ms(since: start) }

    static func ms(since t: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- t.uptimeNanoseconds) / 1e6
    }

    /// Records `value` under `name` (a later value replaces an earlier one).
    public func record(_ name: String, _ value: Double) {
        lock.lock()
        parts[name] = (value * 100).rounded() / 100
        lock.unlock()
    }

    /// `f`, timed as `name`.
    public func time<T>(_ name: String, _ f: () async -> T) async -> T {
        let t = DispatchTime.now()
        let v = await f()
        record(name, Self.ms(since: t))
        return v
    }

    /// The same, for synchronous work.
    public func timeSync<T>(_ name: String, _ f: () -> T) -> T {
        let t = DispatchTime.now()
        let v = f()
        record(name, Self.ms(since: t))
        return v
    }

    public var timings: [String: Double] {
        lock.lock()
        defer { lock.unlock() }
        return parts
    }

    /// The log line of a slow ping (nil: under 250 ms).
    public static func slowLine(_ timings: [String: Double], looks: Int?) -> String? {
        guard let total = timings["total"], total >= 250 else { return nil }
        let parts = timings.filter { $0.key != "total" && !$0.key.hasSuffix(".records") }.sorted { $0.value > $1.value }.prefix(6)
            .map { "\($0.key) \(String(format: "%.0f", $0.value))" }.joined(separator: ", ")
        return "a slow ping: \(String(format: "%.0f", total)) ms (\(parts))" + (looks.map { $0 > 0 ? ", \($0) login look\($0 == 1 ? "" : "s")" : "" } ?? "")
    }
}
