import Foundation
import DozableKit

/// 859: what a session's agent needs from a person, settled from its program-status record (OSC 7501) — one of four plain
/// states every client shows alike (the terminal frame, `doz sessions`, the dashboard). Worked out by the DAEMON
/// (`HostCore+Attention`), so every client agrees on the debounce; stamped on `SessionStatus.attention` wherever a status
/// is read or sent. No record at all (Codex, a shell, an older holder) is no attention — never guessed.
public struct SessionAttention: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable, CaseIterable {
        /// The program is at work.
        case working
        /// It waits on a person: a permission, a question, a sign-in (debounced).
        case waiting
        /// It finished (or stopped with an error) and nobody has looked since.
        case yourTurn = "your-turn"
        /// Nothing for anyone to do.
        case idle
    }

    public var state: State
    /// What a waiting program waits for (`waiting` only).
    public var reason: ProgramStatus.Kind?
    /// `your-turn` because the program stopped with an error.
    public var error: Bool?
    /// When the value began (after any debounce).
    public var since: Date

    public init(state: State, reason: ProgramStatus.Kind? = nil, error: Bool? = nil, since: Date) {
        self.state = state
        self.reason = state == .waiting ? reason : nil
        self.error = state == .yourTurn && error == true ? true : nil
        self.since = since
    }

    /// The same value, whenever it began.
    public func sameValue(as o: SessionAttention) -> Bool { state == o.state && reason == o.reason && error == o.error }

    /// For people — the ATTENTION column, the panel: "waiting on you · permission", "your turn", "stopped with an error",
    /// "working", "idle".
    public var words: String {
        switch state {
        case .waiting: return "waiting on you" + (reason.map { " · " + Self.reasonWord($0) } ?? "")
        case .yourTurn: return error == true ? "stopped with an error" : "your turn"
        case .working: return "working"
        case .idle: return "idle"
        }
    }

    /// The reason as a word: permission, question, sign-in.
    public static func reasonWord(_ k: ProgramStatus.Kind) -> String {
        switch k {
        case .permission: return "permission"
        case .question: return "question"
        case .auth: return "sign-in"
        }
    }

    /// `doz sessions wait --until` words: `waiting`, `your-turn`.
    public var waitWord: String { state.rawValue }
}

/// 859: the mapping, pure (`SessionAttentionTests`) — the probe's table (859.02).
public enum Attention {
    /// How long a `blocked` permission or question must hold before it is "waiting on you".
    public static let blockedDebounce: TimeInterval = 0.5
    /// How long a `blocked:auth` must hold — agy reports one at every start for up to 2.6 s, then `idle`.
    public static let authDebounce: TimeInterval = 4
    /// No `blocked:auth` is waiting within this long of the watcher's start (the session's start, for a new session).
    public static let authStartGrace: TimeInterval = 5

    /// The value for `status` now, and when it would change by itself (a debounce running out; nil: never by itself).
    /// - `lookedAt`: when a person last looked at the session (an attach, a key, a focus-in, its dashboard tab shown).
    /// - `watchedSince`: when the daemon began watching the session's status (an auth block is never waiting within
    ///   `authStartGrace` of it).
    /// - `running`: false when its program is known to have ended — then it is idle.
    public static func of(status: SessionStatus?, now: Date, lookedAt: Date?, watchedSince: Date?, running: Bool = true)
        -> (value: SessionAttention?, nextChange: Date?) {
        guard let s = status else { return (nil, nil) }
        guard running else { return (SessionAttention(state: .idle, since: s.updatedAt), nil) }
        switch s.state {
        case .working:
            return (SessionAttention(state: .working, since: s.updatedAt), nil)
        case .idle:
            return (SessionAttention(state: .idle, since: s.updatedAt), nil)
        case .done, .error:
            if let l = lookedAt, l >= s.updatedAt { return (SessionAttention(state: .idle, since: l), nil) }
            return (SessionAttention(state: .yourTurn, error: s.state == .error, since: s.updatedAt), nil)
        case .blocked:
            let kind = s.kind ?? .permission
            if kind == .auth {
                var due = s.updatedAt.addingTimeInterval(authDebounce)
                if let w = watchedSince { due = max(due, w.addingTimeInterval(authStartGrace)) }
                if now >= due { return (SessionAttention(state: .waiting, reason: .auth, since: due), nil) }
                return (SessionAttention(state: .idle, since: s.updatedAt), due)
            }
            let due = s.updatedAt.addingTimeInterval(blockedDebounce)
            if now >= due { return (SessionAttention(state: .waiting, reason: s.kind, since: due), nil) }
            return (SessionAttention(state: .working, since: s.updatedAt), due)
        }
    }
}

/// 859: the attention push an attached terminal asked for (`HostRequest.attention`) — the `attention` notice's JSON:
/// this session's value, and how many OTHER sessions wait on you (the frame's "+N waiting") with the first of them.
public struct AttentionNotice: Codable, Equatable, Sendable {
    public static let kind = "attention"
    public var here: SessionAttention?
    public var others: Int
    /// "PLACE/SESSION" of the other session that has waited longest (nil: none).
    public var firstOther: String?
    public init(here: SessionAttention?, others: Int = 0, firstOther: String? = nil) {
        self.here = here
        self.others = others
        self.firstOther = firstOther
    }
}

/// 859: every session that waits on you, and how many are your turn — the read op `attention`, the dashboard's overview.
public struct AttentionSummary: Codable, Equatable, Sendable {
    public struct Waiting: Codable, Equatable, Sendable {
        public var place: String
        public var session: String
        public var reason: ProgramStatus.Kind?
        public var since: Date
        public init(place: String, session: String, reason: ProgramStatus.Kind?, since: Date) {
            self.place = place
            self.session = session
            self.reason = reason
            self.since = since
        }
    }
    /// Longest-waiting first.
    public var waiting: [Waiting]
    public var yourTurn: Int
    /// "PLACE/SESSION" of each that is your turn (a projection may leave some out — a remote browser this Mac's).
    public var yourTurnSessions: [String]
    public init(waiting: [Waiting] = [], yourTurn: Int = 0, yourTurnSessions: [String] = []) {
        self.waiting = waiting
        self.yourTurn = yourTurn
        self.yourTurnSessions = yourTurnSessions
    }

    /// Only the places `keep` allows (another computer without `serve.mac_sessions`: no `@mac`).
    public func only(_ keep: (String) -> Bool) -> AttentionSummary {
        let turns = yourTurnSessions.filter { keep(String($0.prefix { $0 != "/" })) }
        return AttentionSummary(waiting: waiting.filter { keep($0.place) }, yourTurn: turns.count, yourTurnSessions: turns)
    }
}
