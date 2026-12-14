import Darwin
import DozableKit
import Foundation

/// One refusal of a fenced session's fence, as the kernel reported it (never a `ConnectionRecord`).
public struct FenceDenial: Codable, Equatable, Sendable {
    public var time: Date
    /// The program refused and its pid (`cat(123)`).
    public var process: String
    public var pid: Int?
    /// The operation (`file-read-data`, `network-outbound`, `mach-lookup`, …).
    public var operation: String
    /// What it was refused (a path, an address, a service) — as the kernel wrote it.
    public var target: String
    public init(time: Date, process: String, pid: Int?, operation: String, target: String) {
        self.time = time; self.process = process; self.pid = pid; self.operation = operation; self.target = target
    }
}

/// What `doz net log @mac --session S --fence` answers.
public struct FenceDenials: Codable, Equatable, Sendable {
    public var session: String
    /// `on`, `unavailable` (this account may not read the system log — nothing else is affected) or `off` (no host).
    public var denialLog: String
    /// The refusals seen (macOS folds repeats of one refusal: these are what reached the log), oldest first.
    public var denials: [FenceDenial]
}

/// The fence's refusals: while at least one fenced session lives, ONE `log stream --style ndjson --predicate …` child of
/// the host (`predicate`: the kernel's Sandbox lines carrying `doz-fence:` — 885). Only KERNEL lines count (`processID` 0, `/kernel`), and a line belongs to a
/// session ONLY when its message ends with `\ndoz-fence:<that session's tag>` — the text every rule of the session's
/// profile appends (`(with message …)`), always last; never a substring found elsewhere in the message, so a path a
/// program chooses cannot put a line in another session's ring. Each session keeps the last 256.
///
/// An account that cannot read the system log (`log stream` needs an administrator): said once, `unavailable`, and
/// nothing else changes. TEST SEAM (guarded runs only): `DOZ_TEST_FENCE_LOG=unavailable`.
final class MacFenceDenials: @unchecked Sendable {
    static let ringSize = 256
    private let lock = NSLock()
    private var rings: [String: [FenceDenial]] = [:]
    /// tag → session
    private var tags: [String: String] = [:]
    private var process: Process?
    private var state = "off"
    private var saidUnavailable = false
    private let environment: [String: String]

    init(environment: [String: String]) { self.environment = environment }

    /// `on`, `unavailable` or `off`.
    var status: String { lock.withLock { state } }

    /// A fenced session's tag to watch for (the stream starts with the first).
    func watch(session: String, tag: String) {
        lock.withLock {
            tags = tags.filter { $0.value != session }
            tags[tag] = session
        }
        ensureRunning()
    }

    /// A session ended: its tag is no longer watched (its ring is kept until it is forgotten), and the stream stops
    /// with the last one.
    func unwatch(session: String) {
        let none: Bool = lock.withLock {
            tags = tags.filter { $0.value != session }
            return tags.isEmpty
        }
        if none { stop() }
    }

    func forget(session: String) { lock.withLock { rings[session] = nil } }

    func denials(_ session: String) -> [FenceDenial] { lock.withLock { rings[session] ?? [] } }

    private func ensureRunning() {
        lock.lock()
        if process != nil || state == "unavailable" { lock.unlock(); return }
        if TestSafety.guarded(environment), environment["DOZ_TEST_FENCE_LOG"] == "unavailable" {
            state = "unavailable"
            lock.unlock()
            sayUnavailable("the test seam says so")
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        p.arguments = ["stream", "--style", "ndjson", "--predicate", Self.predicate]
        p.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        process = p
        state = "on"
        lock.unlock()
        p.terminationHandler = { [weak self] proc in
            guard let self else { return }
            let e = String(decoding: err.fileHandleForReading.availableData, as: UTF8.self)
            let mine: Bool = self.lock.withLock {
                guard self.process === proc else { return false }
                self.process = nil
                // It ended by itself (we did not stop it): this account may not read the log.
                if self.state == "on", !self.tags.isEmpty { self.state = "unavailable" }
                return self.state == "unavailable"
            }
            if mine { self.sayUnavailable(e.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        do { try p.run() } catch {
            lock.withLock { process = nil; state = "unavailable" }
            sayUnavailable("\(error)")
            return
        }
        // 885: this thread lives as long as the stream and never drains an autorelease pool of its own, so everything
        // Foundation autoreleases per read and per line (`FileHandle.availableData`'s buffer, `JSONSerialization`'s
        // strings) must go in a pool per read — without one it was kept forever (~18 KB a line, gigabytes a day).
        // `read(2)` into one reused buffer instead of `availableData`, which made a 16 KB `NSData` per read.
        // The handle is held by the thread (its fd closes with it), never only the fd number.
        let h = out.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            let fd = h.fileDescriptor
            var lines = LineSplitter()
            var buf = [UInt8](repeating: 0, count: 16 << 10)
            while true {
                let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                guard let self else { break }
                buf.withUnsafeBytes { self.consume(UnsafeRawBufferPointer(rebasing: $0[0..<n]), &lines) }
            }
        }
    }

    /// The `log stream` predicate: only the KERNEL's Sandbox lines that carry a fence tag — `parse` keeps nothing else,
    /// so everything else (any program's own sandbox refusals on this Mac, ~4 a second) is never sent to the host at
    /// all. `parse` still checks every line in full: the predicate only saves work, it is never what decides.
    static let predicate = #"processID == 0 AND sender == "Sandbox" AND eventMessage CONTAINS "doz-fence:""#

    /// One read's bytes: each whole line to `take`, inside ONE autorelease pool (885 — the reader thread has none of its
    /// own). The per-read handler, apart from the thread so a test can drive it.
    func consume(_ bytes: UnsafeRawBufferPointer, _ lines: inout LineSplitter) {
        autoreleasepool {
            lines.feed(bytes) { take($0) }
        }
    }

    private func sayUnavailable(_ why: String) {
        let first: Bool = lock.withLock { defer { saidUnavailable = true }; return !saidUnavailable }
        if first {
            HostLog.line("@mac: the fence's refusals cannot be read from the system log by this account (\(why.isEmpty ? "log stream ended" : String(why.prefix(160))))"
                         + " — fenced sessions work as before; only their refusals are not listed")
        }
    }

    private func stop() {
        let p: Process? = lock.withLock {
            let p = process
            process = nil
            if state == "on" { state = "off" }
            return p
        }
        if let p, p.isRunning { p.terminate() }
    }

    /// One ndjson line.
    func take(_ line: Data) {
        guard let (tag, d) = autoreleasepool(invoking: { Self.parse(line) }) else { return }
        lock.withLock {
            guard let s = tags[tag] else { return }
            var r = rings[s] ?? []
            r.append(d)
            if r.count > Self.ringSize { r.removeFirst(r.count - Self.ringSize) }
            rings[s] = r
        }
    }

    /// `log stream`'s timestamps (`2026-12-14 16:07:39.810767+1100`) — ONE formatter (885: never one per line; a configured
    /// `DateFormatter` is safe to share between threads for parsing).
    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return f
    }()

    /// A kernel Sandbox line → (tag, denial); nil for anything else (a user process's line, no tag, not a refusal).
    static func parse(_ line: Data, now: Date = Date()) -> (String, FenceDenial)? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return nil }
        // Only the kernel's own lines: a user process cannot log as pid 0 from /kernel.
        guard (o["processID"] as? NSNumber)?.intValue == 0, (o["processImagePath"] as? String) == "/kernel",
              let msg = o["eventMessage"] as? String, let nl = msg.lastIndex(of: "\n") else { return nil }
        let last = msg[msg.index(after: nl)...]
        guard last.hasPrefix("doz-fence:") else { return nil }
        let tag = String(last.dropFirst("doz-fence:".count))
        guard tag.count == 16, tag.allSatisfy({ $0.isHexDigit }) else { return nil }
        // "Sandbox: cat(123) deny(1) file-read-data /path…" (the path may itself hold newlines: everything up to the last).
        let body = String(msg[..<nl])
        guard body.hasPrefix("Sandbox: ") else { return nil }
        let rest = body.dropFirst("Sandbox: ".count)
        guard let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") else { return nil }
        let process = String(rest[..<open])
        let pid = Int(rest[rest.index(after: open)..<close])
        let after = rest[rest.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard after.hasPrefix("deny") else { return nil }
        var words = after.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
        guard words.count >= 2 else { return nil }
        words.removeFirst()              // deny(1)
        let operation = words[0]
        let target = words.count > 1 ? words[1] : ""
        var time = now
        if let ts = o["timestamp"] as? String { time = timestampFormatter.date(from: ts) ?? now }
        return (tag, FenceDenial(time: time, process: process, pid: pid, operation: operation, target: target))
    }
}

/// 885: bytes in, whole lines out (`\n` dropped), with a cursor — never a copy of what is left per line. A line longer
/// than `limit` is dropped whole (the rest of it too, up to its newline), as the reader always did.
struct LineSplitter {
    private var pending: [UInt8] = []
    private var dropping = false
    let limit: Int
    init(limit: Int = 1 << 20) { self.limit = limit }

    /// Bytes held for a line not yet ended.
    var pendingCount: Int { pending.count }

    mutating func feed(_ bytes: UnsafeRawBufferPointer, _ each: (Data) -> Void) {
        var start = 0
        while let nl = bytes[start...].firstIndex(of: 10) {
            if dropping { dropping = false }
            else if pending.isEmpty { each(Data(bytes[start..<nl])) }
            else {
                pending.append(contentsOf: bytes[start..<nl])
                each(Data(pending))
            }
            pending.removeAll(keepingCapacity: true)
            start = nl + 1
        }
        guard start < bytes.count, !dropping else { return }
        pending.append(contentsOf: bytes[start...])
        if pending.count > limit { pending.removeAll(); dropping = true }
    }
}
