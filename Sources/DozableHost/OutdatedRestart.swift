import DozableKit
import Foundation

/// 942 — `doz sessions restart @mac --outdated`: every session on this Mac whose holder is older than the running doz,
/// restarted onto it, each continuing its conversation — never one that is working or holds input you have not sent (the
/// owner's rule); those are skipped, with why. The pure parts: the request, the answer, and the judge of one look.

/// `session-restart-outdated`'s request (`HostRequest.outdatedRestart`).
public struct OutdatedRestartRequest: Codable, Equatable, Sendable {
    /// Only these sessions (nil: every session on this Mac).
    public var sessions: [String]?
    /// Say what would be restarted and skipped; change nothing.
    public var dryRun: Bool?
    public init(sessions: [String]? = nil, dryRun: Bool? = nil) { self.sessions = sessions; self.dryRun = dryRun }
}

/// Its answer — the plan (`restart`, `skipped`) on a dry run; what was done otherwise. Fields are only ever added.
public struct SessionsRestartedOutdated: Codable, Equatable, Sendable {
    public struct Restarted: Codable, Equatable, Sendable {
        public var session: String
        /// The doz version it ran before (nil: not known).
        public var from: String?
        /// Its conversation continues.
        public var resumed: Bool
        public var notice: String?
        public init(session: String, from: String?, resumed: Bool, notice: String? = nil) {
            self.session = session; self.from = from; self.resumed = resumed; self.notice = notice
        }
    }
    public struct Skipped: Codable, Equatable, Sendable {
        public var session: String
        public var from: String?
        /// A stable word (`working`, `question`, `unsent`, `unreadable`, `waiting`, `error`, `unknown-state`, `self`,
        /// `stopped-for-git`, `workspace-changing`, `not-running`, `not-behind`, `not-found`).
        public var reason: String
        /// What a person reads.
        public var why: String
        public init(session: String, from: String?, reason: String, why: String) {
            self.session = session; self.from = from; self.reason = reason; self.why = why
        }
    }
    public struct Failed: Codable, Equatable, Sendable {
        public var session: String
        public var error: String
        public init(session: String, error: String) { self.session = session; self.error = error }
    }

    public var dryRun: Bool
    /// The doz version running now (what each comes back on).
    public var current: String
    /// The sessions it restarts (a dry run: would restart).
    public var restart: [String]
    public var restarted: [Restarted]
    public var skipped: [Skipped]
    public var failed: [Failed]

    public init(dryRun: Bool, current: String, restart: [String] = [], restarted: [Restarted] = [], skipped: [Skipped] = [],
                failed: [Failed] = []) {
        self.dryRun = dryRun; self.current = current; self.restart = restart; self.restarted = restarted; self.skipped = skipped
        self.failed = failed
    }
}

public enum OutdatedRestart {
    /// What one look at a session saw: its screen's text (and, for Claude Code, its cells), its cursor's row, the state
    /// its program reports (OSC 7501; nil: it reports nothing) and the kind of a block.
    public struct Look: Equatable, Sendable {
        public var text: String?
        public var grid: ScreenGrid?
        public var cursorY: UInt16?
        public var state: ProgramStatus.State?
        public var kind: String?
        public init(text: String?, grid: ScreenGrid? = nil, cursorY: UInt16? = nil, state: ProgramStatus.State? = nil, kind: String? = nil) {
            self.text = text; self.grid = grid; self.cursorY = cursorY; self.state = state; self.kind = kind
        }
    }

    public enum Verdict: Equatable, Sendable {
        case restart
        case skip(reason: String, why: String)
    }

    /// The judge of one look (`OutdatedRestartTests`):
    ///
    /// | program                     | restarted when                               | skipped                                    |
    /// |-----------------------------|----------------------------------------------|--------------------------------------------|
    /// | Claude Code                 | its screen is idle (`ClaudeScreenSignals`)   | working · question · unsent · unreadable   |
    /// | reports OSC 7501 (agy, …)   | idle or done, and nothing unsent             | working · waiting · error · unsent         |
    /// | reports nothing (a shell…)  | never                                        | unknown-state                              |
    /// | the session that asked      | never                                        | self                                       |
    public static func judge(session: String, argv: [String], look: Look, isSelf: Bool,
                             command: String = CommandName.current) -> Verdict {
        if isSelf { return .skip(reason: "self", why: "it is the session that asked") }
        if MacPlace.isClaude(argv) {
            guard let text = look.text else { return unreadable }
            let r = ClaudeScreenSignals.read(text, grid: look.grid)
            if r.idle { return .restart }
            if r.working { return working }
            if r.trustPrompt || r.bypassQuestion || r.securityNotes {
                return .skip(reason: "question", why: "it asks a question — answer it first")
            }
            if r.promptFound && !r.promptEmpty { return unsent }
            return unreadable
        }
        guard let state = look.state else {
            return .skip(reason: "unknown-state",
                         why: "it reports no state, so doz can't tell whether it is busy or holds unsent text — restart it yourself: "
                            + "\(command) sessions restart @mac \(session) (or Ctrl-] r there)")
        }
        switch state {
        case .working: return working
        case .blocked: return .skip(reason: "waiting", why: "it waits for you" + (look.kind.map { " (blocked: \($0))" } ?? ""))
        case .error: return .skip(reason: "error", why: "it stopped with an error — look at it first")
        case .idle, .done:
            guard let text = look.text else { return unreadable }
            // Where the cursor's row is not known, it counts as holding text (never a guess that loses input); a row below
            // the screen's text (its trailing blank rows are not in it) is blank.
            guard let y = look.cursorY else { return unsent }
            let blankBelow = Int(y) >= text.components(separatedBy: "\n").count
            let held = blankBelow ? false : FeedSessionDelivery.unsentInput(.init(text: text, cursorY: y)) ?? true
            return held ? unsent : .restart
        }
    }

    static let working = Verdict.skip(reason: "working", why: "it is working")
    static let unsent = Verdict.skip(reason: "unsent", why: "its prompt holds text you have not sent")
    static let unreadable = Verdict.skip(reason: "unreadable", why: "its screen can't be read as idle")

    /// Two looks about a second apart: restarted only when both say so; else the first skip seen.
    public static func both(_ a: Verdict, _ b: Verdict) -> Verdict {
        if case .skip = a { return a }
        return b
    }

    /// The question the CLI asks once before the act.
    public static func question(_ names: [String]) -> String {
        let list = names.joined(separator: ", ")
        return names.count == 1 ? "Restart \(list)? It continues its conversation; what it does now is lost"
                                : "Restart \(list)? Each continues its conversation; what they do now is lost"
    }
}
