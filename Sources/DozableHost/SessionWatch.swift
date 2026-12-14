import Foundation
import DozableKit

// 882: watching the status of the sessions on this Mac without polling — the daemon's `session-watch` op and the public
// NDJSON `doz sessions watch @mac --json` prints (docs/engineering/sessions.md, "Watching sessions").
//
// The daemon SUBSCRIBES first, then makes the snapshot (`macRows`), then answers it as ONE `result` line, then forwards
// the `@mac` `session-status` events: those that came while the snapshot was made are replayed after it, each only when
// it says something the snapshot (or the last line) did not (`SessionWatchFilter`) — so "list, then stream" can never
// lose a change, and never repeats one.

/// The first line a `session-watch` stream answers (the daemon → the CLI; the CLI prints the public wire from it).
public struct SessionWatchSnapshot: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public var name: String
        /// Its program ended, or its holder is gone.
        public var ended: Bool
        /// What its program reports (nil: nothing). The daemon's own record — `message`/`title` never reach the wire.
        public var status: SessionStatus?

        public init(name: String, ended: Bool, status: SessionStatus?) {
            self.name = name; self.ended = ended; self.status = status
        }
    }
    public var place: String
    /// The daemon's version (the public `hello` names it).
    public var daemon: String
    public var sessions: [Row]
    /// When it was made (after the subscription): a report older than this about a session it shows ended is not a new
    /// program's.
    public var takenAt: Date

    public init(place: String, daemon: String, sessions: [Row], takenAt: Date = Date()) {
        self.place = place; self.daemon = daemon; self.sessions = sessions; self.takenAt = takenAt
    }

    /// From `sessions @mac`'s rows.
    public init(place: String, daemon: String, rows: [SessionRow], takenAt: Date = Date()) {
        self.init(place: place, daemon: daemon,
                  sessions: rows.map { Row(name: $0.name, ended: $0.ended || $0.gone == true, status: $0.status) }, takenAt: takenAt)
    }
}

/// Which events a `session-watch` stream forwards, after its snapshot — pure. Only `@mac` `session-status` events; a
/// status only when its public part (state, kind, app) changed or it is newer than the last one told (a buffered event
/// older than the snapshot is dropped; an attention-only change is dropped: the wire carries no attention); an `ended`
/// once per end.
public struct SessionWatchFilter: Sendable {
    /// The last status told for each session (nil: none / cleared). A session absent: never told.
    private var told: [String: SessionStatus?] = [:]
    /// The sessions told ended, and from when (a report older than that is the ended program's, never a new one's).
    private var ended: [String: Date] = [:]
    public let place: String

    public init(_ snapshot: SessionWatchSnapshot) {
        place = snapshot.place
        for r in snapshot.sessions {
            told[r.name] = .some(r.status)
            if r.ended { ended[r.name] = snapshot.takenAt }
        }
    }

    public mutating func pass(_ e: HostEvent) -> HostEvent? {
        guard e.kind == .sessionStatus, e.sandbox == place, let session = e.session else { return nil }
        if e.ended == true {
            guard ended[session] == nil else { return nil }
            ended[session] = e.time
            return e
        }
        let now = e.sessionStatus
        if let since = ended[session], let n = now, n.updatedAt < since { return nil }   // the ended program's, replayed
        switch (told[session], now) {
        case (.some(.some(let last)), .some(let n)):
            // Not newer than what was told (an event buffered while the snapshot was made), or the same report again
            // (its attention changed: the wire carries none).
            // After an end, a report is a new program's: told whatever it says.
            if ended[session] == nil, n.updatedAt <= last.updatedAt || last.sameReport(as: n) { return nil }
        case (.none, .none), (.some(.none), .none):
            return nil                                                            // nothing to clear
        default:
            break
        }
        if now != nil { ended[session] = nil }                                   // it reports again: it runs (a restart)
        told[session] = .some(now)
        return e
    }
}

/// The public wire of `doz sessions watch @mac --json` — NDJSON, one object per line, `type` first. Fields are only ever
/// added; `v` changes only for a breaking change. A status carries `state`, `kind`, `app`, `updatedAt` — never the
/// program's `message` or `title`.
public enum SessionWatchWire {
    public static let stream = "sessions-watch"
    public static let version = 1
    /// A reader may drop a longer line.
    public static let maxLineBytes = 64 * 1024

    public static func hello(place: String, daemon: String) -> String {
        "{\"type\":\"hello\",\"stream\":\(str(stream)),\"v\":\(version),\"place\":\(str(place)),\"daemon\":\(str(daemon))}"
    }

    public static func snapshot(_ s: SessionWatchSnapshot) -> String {
        let rows = s.sessions.map { "{\"name\":\(str($0.name)),\"ended\":\($0.ended),\"status\":\(status($0.status))}" }
        return "{\"type\":\"snapshot\",\"sessions\":[\(rows.joined(separator: ","))]}"
    }

    public static func status(session: String, _ s: SessionStatus?) -> String {
        "{\"type\":\"status\",\"session\":\(str(session)),\"status\":\(status(s))}"
    }

    public static func ended(session: String) -> String { "{\"type\":\"ended\",\"session\":\(str(session))}" }

    /// The last line before exit 7: the running daemon does not serve the stream.
    public static let unsupported = "{\"type\":\"unsupported\"}"

    /// An event's line (nil: not one the wire carries).
    public static func line(_ e: HostEvent) -> String? {
        guard e.kind == .sessionStatus, let session = e.session else { return nil }
        return e.ended == true ? ended(session: session) : status(session: session, e.sessionStatus)
    }

    static func status(_ s: SessionStatus?) -> String {
        guard let s else { return "null" }
        return "{\"state\":\(str(s.state.rawValue)),\"kind\":\(s.kind.map { str($0.rawValue) } ?? "null"),"
            + "\"app\":\(s.app.map(str) ?? "null"),\"updatedAt\":\(str(HostWire.isoFormatter().string(from: s.updatedAt)))}"
    }

    static func str(_ s: String) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.withoutEscapingSlashes]
        return (try? e.encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    /// For people (no `--json`): one line per change.
    public static func human(_ e: HostEvent) -> String? {
        guard e.kind == .sessionStatus, let session = e.session else { return nil }
        if e.ended == true { return "\(session): ended" }
        return "\(session): " + (e.sessionStatus.map { $0.label + ($0.app.map { " (\($0))" } ?? "") } ?? "no status")
    }
}

extension HostCore {
    /// 882: a `session-watch` stream's start — the events SUBSCRIBED first, then the snapshot made (`macRows`), so a status
    /// set meanwhile is in the stream (and replayed after the snapshot when newer). `beforeSnapshot`: the test seam.
    func sessionWatchStart(beforeSnapshot: (@Sendable () async -> Void)? = nil) async -> (SessionWatchSnapshot, AsyncStream<HostEvent>) {
        let events = subscribe()
        await beforeSnapshot?()
        let rows = await macRows()
        return (SessionWatchSnapshot(place: MacPlace.name, daemon: version, rows: rows), events)
    }

    /// 882: a session's program ended (or its holder is gone): one `session-status` event with `ended` (only a
    /// `session-watch` stream forwards it).
    func sessionEnded(_ name: String, session: String) {
        var e = HostEvent(kind: .sessionStatus, sandbox: name, text: "session \(session): ended")
        e.session = session
        e.ended = true
        hub.yield(e)
    }
}
