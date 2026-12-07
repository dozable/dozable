import Foundation

// 790a: kept agents — an agent on this Mac that Dozable restarts when its program dies, never when it is quiet.
// docs/engineering/sessions.md ("Kept agents"). The policy is pure (`KeepPolicy`, KeepPolicyTests); the daemon's part is
// HostCore+Keep.swift. Everything here is additive in `<store>/mac-sessions/sessions.json`.

/// What a kept session's record holds (`MacSessionRecord.keep`; nil: not kept). Kept, like the fence, belongs to the record:
/// a restart, a resume and an adoption keep it.
public struct MacKeep: Codable, Equatable, Sendable {
    /// When it was kept.
    public var since: Date
    /// The automatic restarts of the current streak (a run longer than `KeepPolicy.resetAfter` ends a streak), oldest first.
    public var restarts: [Date]?
    /// Every automatic restart since it was kept.
    public var total: Int?
    /// The last exit the keeper saw: its code (nil: unknown — its holder was gone) and when.
    public var lastExit: Int32?
    public var lastExitAt: Date?
    /// The last restart: when, and by whom — `keeper`, `login` or `person`.
    public var lastRestartAt: Date?
    public var lastRestartBy: String?
    /// When the current run began (the keeper's restart or a person's): a run longer than `resetAfter` resets the backoff.
    public var upSince: Date?
    /// A restart is due at this time (the backoff).
    public var nextAt: Date?
    /// It stopped restarting (the cap), and why in words.
    public var stoppedAt: Date?
    public var stoppedWhy: String?
    /// It waits for something before it restarts (790c: `account`; 790b: `login`) — nil: it does not.
    public var waiting: String?
    /// You ended it (`doz sessions end`, `doz worker end`, a workspace's stop or sleep): never restarted until you start it.
    public var endedByYou: Date?
    /// The program whose exit was handled last (its pid): the status watcher and the backstop never count one exit twice.
    public var handledPid: Int?
    /// The workspace that keeps it (its identity's policy — the daemon writes and clears this one); nil: a loose agent.
    public var workspace: String?
    /// Dozable's own Ask in the agent's room, posted when it stopped restarting: its msg id and room.
    public var askID: String?
    public var askRoom: String?
    /// 790b, held (`x-dozable.keep.at_login`): it also starts at login. Recorded only in this version.
    public var atLogin: Bool?
    /// 790b: its holder was ended by a daemon handing over in a lost login (`daemon-handover`): resumable — the next daemon,
    /// in the live login, resumes it with the same conversation and flags (`lastRestartBy` `login`). Never "ended by you".
    public var loginResume: Date?
    /// 790a-fix: why it waits, in words (`waiting` `consent`: "stopped: restarting it needs your consent (…)" or "start at
    /// login needs your consent (…)").
    public var waitingWhy: String?
    /// 790a-fix (F2): the previous exit's code when it came within `KeepPolicy.cantStartWithin` of its start (nil: it did not).
    public var quickExit: Int32?
    /// 790a-fix (F2): the last line its program left on screen (deckhold's `.final`), at its last exit.
    public var lastLine: String?
    /// 790a-fix: what its last automatic restart lost, in words, and when.
    public var lost: String?
    /// 791d-fix (G1): when it restarts — `on-failure` (not after exit 0: `/exit` ends it) or `always` (any exit). nil:
    /// `always` (every keep before, `doz sessions keep`).
    public var restart: String?
    /// 791d-fix (G1): it ended with exit 0 under `restart: on-failure` — left ended, not restarted, until a person starts it.
    public var exitedCleanly: Date?
    /// 791m (rule 4): who kept it, in words — "you", "gm for you", "a Claude Code agent (session …) for you", "diag (trusted)
    /// for you"; "you (given … through …)" for a 790b consent folded in. nil: kept before this version (by you).
    public var keptBy: String?
    /// 791m: the agent that kept it by its token (`W/NAME`) — revoking its trusted role suspends this keep (rule 5).
    public var keptByAgent: String?
    /// 791m (rule 3): the command it was kept for, normalised; a more powerful one clears "kept". nil: recorded at the next look.
    public var keptCommand: StartConsent.Command?
    /// 791m (rule 5): suspended — the trusted agent that kept it lost its role; one keep (by you, or one allowed) brings it back.
    public var suspendedAt: Date?
    public var suspendedWhy: String?

    public init(since: Date = Date(), workspace: String? = nil, atLogin: Bool? = nil) {
        self.since = since
        self.workspace = workspace
        self.atLogin = atLogin
    }

    /// The same, its run starting now (a new open).
    public func startedNow(_ now: Date = Date()) -> MacKeep {
        var k = self
        k.upSince = now
        return k
    }

    /// It counts as kept now: it keeps the daemon up and is restarted when it dies.
    public var active: Bool { stoppedAt == nil && endedByYou == nil && waiting == nil && exitedCleanly == nil && suspendedAt == nil }

    /// Its state in a word: `running`, `restarting`, `stopped-restarting`, `waiting` or `ended-by-you` (`running` is
    /// "kept"; the caller knows whether its program runs).
    public var state: String {
        if endedByYou != nil { return "ended-by-you" }
        if suspendedAt != nil { return "suspended" }
        if exitedCleanly != nil { return "exited" }
        if stoppedAt != nil { return "stopped-restarting" }
        if waiting != nil { return "waiting" }
        if nextAt != nil { return "restarting" }
        return "kept"
    }
}

/// How a kept session shows (`SessionRow.keep`): its state and its counts.
public struct MacKeepRow: Codable, Equatable, Sendable {
    /// `kept` | `restarting` | `stopped-restarting` | `waiting` | `ended-by-you`.
    public var state: String
    public var total: Int
    public var lastExit: Int32?
    public var lastExitAt: Date?
    public var lastRestartAt: Date?
    public var lastRestartBy: String?
    public var nextAt: Date?
    public var stoppedWhy: String?
    public var waiting: String?
    public var workspace: String?
    /// 790a-fix: why it waits; the last line its program left; what its last automatic restart lost.
    public var waitingWhy: String?
    public var lastLine: String?
    public var lost: String?
    /// 791m: who kept it, and why it is suspended.
    public var keptBy: String?
    public var suspendedWhy: String?

    public init(_ k: MacKeep) {
        keptBy = k.keptBy ?? "you"
        suspendedWhy = k.suspendedWhy
        waitingWhy = k.waitingWhy
        lastLine = k.lastLine
        lost = k.lost
        state = k.state
        total = k.total ?? 0
        lastExit = k.lastExit
        lastExitAt = k.lastExitAt
        lastRestartAt = k.lastRestartAt
        lastRestartBy = k.lastRestartBy
        nextAt = k.nextAt
        stoppedWhy = k.stoppedWhy
        waiting = k.waiting
        workspace = k.workspace
    }

    /// The CLI's words: `kept · restarted 2× (last 09:02, after exit 137)`, `restarting in 10 s`, `stopped restarting …`.
    public func words(now: Date = Date()) -> String {
        var t: String
        switch state {
        case "restarting":
            let s = nextAt.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
            t = "kept · restarting in \(s) s"
        case "stopped-restarting": t = "kept · " + (stoppedWhy ?? "stopped restarting")
        case "waiting":
            // 790b: the two waits of a login start, in words.
            switch waiting {
            case "consent": t = "kept · " + (waitingWhy ?? "start at login needs your consent")
            case "login": t = "kept · waiting for a daemon from your login"
            case "account": t = "kept · " + (waitingWhy ?? "waiting for you: its account")
            case "question": t = "kept · " + (waitingWhy ?? "waiting for you: Claude asks a question")
            case "paused": t = "kept · " + (waitingWhy ?? "paused for a deploy")
            default: t = "kept · waiting for you" + (waiting.map { " (\($0))" } ?? "")
            }
        case "ended-by-you": t = "kept · ended by you (not restarted until you start it)"
        case "exited": t = "kept · it exited (exit 0) — restarted only when it fails; start it to run it again"
        default: t = "kept"
        }
        if total > 0, state != "stopped-restarting" {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            var last: [String] = []
            if let at = lastRestartAt { last.append("last \(f.string(from: at))") }
            if let e = lastExit { last.append("after exit \(e)") }
            t += " · restarted \(total)×" + (last.isEmpty ? "" : " (\(last.joined(separator: ", ")))")
        }
        return t
    }
}

/// The restart policy, pure (790a; KeepPolicyTests). On death only — any exit, `/exit` (exit 0) included (`restart: always`;
/// 791d-fix: `on-failure` leaves an exit 0 ended); never on silence.
/// Backoff 2 s, 10 s, 60 s, then 300 s for each restart of a streak; a run longer than 10 minutes ends the streak. A streak's
/// sixth death (five automatic restarts, none of whose runs lasted 10 minutes) stops it: "stopped restarting". You ending it
/// is never a death; your restart clears everything and is not counted.
public enum KeepPolicy {
    public static let backoff: [TimeInterval] = [2, 10, 60, 300]
    /// A run at least this long ends the streak (the backoff starts again at its first step).
    public static let resetAfter: TimeInterval = 600
    /// The automatic restarts of one streak; the death after them stops it.
    public static let cap = 5
    /// 790a-fix (F2): two exits in a row with the same non-zero code, each this soon after its start, mean it can't start.
    public static let cantStartWithin: TimeInterval = 5

    /// The schedule in effect: `DOZ_TEST_KEEP_BACKOFF=0.2,0.4,…` in a guarded run only, else `backoff`.
    public static func schedule(_ env: [String: String] = ProcessInfo.processInfo.environment) -> [TimeInterval] {
        guard TestSafety.guarded(env), let s = env["DOZ_TEST_KEEP_BACKOFF"] else { return backoff }
        let v = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.filter { $0 >= 0 }
        return v.isEmpty ? backoff : v
    }

    public enum Decision: Equatable, Sendable {
        /// Restart after this many seconds.
        case restart(after: TimeInterval)
        /// Stop restarting: the cap was reached (the words say how many restarts, over how long).
        case stop(why: String)
        /// Nothing: not kept now (ended by you, stopped, waiting), or this exit was handled already.
        case none
    }

    /// Its program `pid` exited (`code`; nil: unknown) at `now`: the record after, and what to do.
    public static func onExit(_ k: MacKeep, pid: Int?, code: Int32?, now: Date, schedule: [TimeInterval] = backoff,
                              startedAt: Date? = nil, lastLine: String? = nil) -> (MacKeep, Decision) {
        var k = k
        if let pid, k.handledPid == pid { return (k, .none) }
        guard k.active, k.nextAt == nil else { return (k, .none) }
        k.handledPid = pid
        k.lastExit = code
        k.lastExitAt = now
        if let lastLine { k.lastLine = lastLine }
        // F2: a command that can never start — the same non-zero exit twice, each within seconds of its start — stops at once.
        let started = startedAt ?? k.upSince
        let quick: Int32? = code.flatMap { c in c != 0 && started.map { now.timeIntervalSince($0) <= cantStartWithin } == true ? c : nil }
        if let q = quick, k.quickExit == q {
            let why = "stopped: it can't start (exit \(q) twice, each within \(Int(cantStartWithin)) s of its start)"
                + (k.lastLine.map { " — its last line: \($0)" } ?? "")
            k.stoppedAt = now
            k.stoppedWhy = why
            k.quickExit = nil
            return (k, .stop(why: why))
        }
        k.quickExit = quick
        // G1: `restart: on-failure` — exit 0 (`/exit`) is no failure: it stays ended.
        if k.restart == "on-failure", code == 0 {
            k.exitedCleanly = now
            return (k, .none)
        }
        // A long run ends the streak.
        if let up = k.upSince, now.timeIntervalSince(up) >= resetAfter { k.restarts = [] }
        let streak = k.restarts ?? []
        if streak.count >= cap {
            let span = streak.first.map { now.timeIntervalSince($0) } ?? 0
            let why = "stopped restarting after \(streak.count) restarts in \(Self.minutes(span))"
            k.stoppedAt = now
            k.stoppedWhy = why
            return (k, .stop(why: why))
        }
        let steps = schedule.isEmpty ? backoff : schedule
        let delay = steps[min(streak.count, steps.count - 1)]
        k.nextAt = now.addingTimeInterval(delay)
        return (k, .restart(after: delay))
    }

    /// The keeper restarted it at `now`.
    public static func restarted(_ k: MacKeep, now: Date) -> MacKeep {
        var k = k
        k.restarts = (k.restarts ?? []) + [now]
        k.total = (k.total ?? 0) + 1
        k.lastRestartAt = now
        k.lastRestartBy = "keeper"
        k.upSince = now
        k.nextAt = nil
        return k
    }

    /// A person (or a workspace's start or wake) started it at `now`: everything cleared, not counted.
    public static func startedByPerson(_ k: MacKeep, now: Date) -> MacKeep {
        var k = k
        k.restarts = []
        k.stoppedAt = nil
        k.stoppedWhy = nil
        k.waiting = nil
        k.waitingWhy = nil
        k.quickExit = nil
        k.endedByYou = nil
        k.exitedCleanly = nil
        k.nextAt = nil
        k.askID = nil
        k.askRoom = nil
        k.upSince = now
        if k.total ?? 0 > 0 || k.lastRestartAt != nil { k.lastRestartBy = "person"; k.lastRestartAt = now }
        return k
    }

    /// 790b: the login start resumed it at `now` (after a lost login or a restart of the Mac): counted in the total, never in
    /// the streak (it is no death).
    public static func resumedAtLogin(_ k: MacKeep, now: Date, by: String = "login") -> MacKeep {
        var k = k
        k.total = (k.total ?? 0) + 1
        k.lastRestartAt = now
        k.lastRestartBy = by
        // 791-fix (K-LOGIN): a start at login or after a daemon's replacement is not a death of a program this daemon ran —
        // it ends the streak (no backoff, nothing toward the cap), and no restart carried across a reboot is still due.
        k.restarts = []
        k.quickExit = nil
        k.upSince = now
        k.nextAt = nil
        k.loginResume = nil
        k.waiting = nil
        k.waitingWhy = nil
        return k
    }

    /// 792 (K-F1): the exit code of a program ended by SIGTERM (128 + 15) — what a system shutdown sends every process.
    public static let sigtermExit: Int32 = 128 + SIGTERM
    /// How long the keeper waits after a SIGTERM exit to see whether the daemon is stopping too (a shutdown reaches the
    /// agents and the daemon within moments of each other, in either order). `DOZ_TEST_KEEP_SHUTDOWN_GRACE` in a guarded run.
    public static func shutdownGrace(_ env: [String: String] = ProcessInfo.processInfo.environment) -> TimeInterval {
        if TestSafety.guarded(env), let s = env["DOZ_TEST_KEEP_SHUTDOWN_GRACE"], let v = Double(s), v >= 0 { return v }
        return 3
    }

    /// 792 (K-F1): whether an exit belongs to the system's own shutdown, not to the agent: the daemon itself is stopping
    /// (its SIGTERM or `doz daemon stop` came first), or the exit was a SIGTERM and the daemon was stopping within the grace.
    public static func diedInShutdown(code: Int32?, stopping: Bool, stoppingAfterGrace: Bool) -> Bool {
        stopping || (code == sigtermExit && stoppingAfterGrace)
    }

    /// 792 (K-F1): its program `pid` ended (`code`) at `now` during the system's shutdown: not a death — nothing counted
    /// toward its backoff or cap, no restart scheduled; it waits for the next daemon from your login, which starts it as at
    /// login (`resumedAtLogin`).
    public static func endedInShutdown(_ k: MacKeep, pid: Int?, code: Int32?, now: Date) -> MacKeep {
        var k = k
        k.handledPid = pid
        k.lastExit = code
        k.lastExitAt = now
        k.nextAt = nil
        k.waiting = "login"
        k.waitingWhy = nil
        return k
    }

    /// You ended it at `now`.
    public static func endedByYou(_ k: MacKeep, now: Date) -> MacKeep {
        var k = k
        k.endedByYou = now
        k.nextAt = nil
        return k
    }

    /// "4 min", "1 min", "40 s".
    static func minutes(_ t: TimeInterval) -> String {
        t < 60 ? "\(max(0, Int(t))) s" : "\(Int((t / 60).rounded())) min"
    }
}

/// 816: a terminal attached to a KEPT session whose program just exited (pid `endedPid`) — stay attached through the
/// keeper's restart when it is due soon, or end with words that say when it comes back or why it does not. Pure
/// (`KeepPolicyTests.testAnAttachedTerminalFollowsASoonKeptRestart`).
public enum KeptViewer {
    /// A restart due within this long is waited for; a longer one (the backoff's 1 and 5 min) ends the terminal.
    public static let follow: TimeInterval = 15

    public enum Look: Equatable, Sendable {
        /// The keeper has not decided this exit yet.
        case undecided
        /// Stay attached: the restart is due in this many seconds (0: under way).
        case follow(after: TimeInterval)
        /// End the terminal, with these words after "has ended (exit N)" (nil: none to add).
        case leave(String?)
    }

    public static func look(_ k: MacKeep?, endedPid: Int?, now: Date, session s: String) -> Look {
        guard let k, k.endedByYou == nil, k.suspendedAt == nil, k.exitedCleanly == nil else { return .leave(nil) }
        if k.stoppedAt != nil { return .leave("it is kept but \(k.stoppedWhy ?? "stopped restarting") — \(CommandName.current) sessions restart @mac \(s) starts it again") }
        if let w = k.waiting { return .leave("it is kept and waits before it restarts: \(k.waitingWhy ?? w)") }
        guard let pid = endedPid, k.handledPid == pid else { return .undecided }
        // Decided: a restart due (`nextAt`), or under way (the keeper clears `nextAt` as it starts one).
        let after = max(0, k.nextAt.map { $0.timeIntervalSince(now) } ?? 0)
        if after <= follow { return .follow(after: after) }
        return .leave("it is kept: it restarts in \(KeepPolicy.minutes(after)) — \(CommandName.current) attach @mac \(s) then")
    }
}

/// 818: a terminal that STAYS attached to a session on this Mac whose program is not running (`doz attach` sends
/// `HostRequest.stay`): what it shows, sent as the `not-running` notice (`ClientWire.notRunningNotice`) and drawn by the
/// client as a panel. Pure (`NotRunningTests`); the relay builds it from the record every 250 ms and sends it when it
/// changes. `KeptViewer` stays the answer for a terminal that does not stay (an older client, `doz run`).
public struct NotRunning: Codable, Equatable, Sendable {
    /// `restarting` (kept: due at `dueAt`, or under way when nil — also a person's restart), `deciding` (kept: the keeper
    /// has not decided this exit yet), `waiting`, `stopped` (stopped restarting), `ended-by-you`, `exited-cleanly`
    /// (kept `on-failure`, exit 0), `suspended`, `ended` (not kept), `removed` (its record is gone).
    public var state: String
    public var session: String
    /// What ran, in words ("Claude Code", else the program's file name).
    public var program: String?
    /// Its last exit's code (nil: unknown — its holder was gone).
    public var exitCode: Int32?
    public var endedAt: Date?
    public var kept: Bool
    /// The kept restart is due at this time (the client counts down to it).
    public var dueAt: Date?
    /// Why it waits, stopped or is suspended, in words.
    public var why: String?
    /// The keys the panel offers: `restart`, `end`, `keep`, `detach`.
    public var actions: [String]

    public init(state: String, session: String, program: String? = nil, exitCode: Int32? = nil, endedAt: Date? = nil,
                kept: Bool = false, dueAt: Date? = nil, why: String? = nil, actions: [String]) {
        self.state = state; self.session = session; self.program = program; self.exitCode = exitCode; self.endedAt = endedAt
        self.kept = kept; self.dueAt = dueAt; self.why = why; self.actions = actions
    }

    /// The notice's kind.
    public static let kind = "not-running"
    /// `why` is cut to this many characters (the whole notice stays well under the 1 KiB a viewer holds back).
    static let whyLimit = 240

    /// The state of session `s` whose program (`endedPid`) is not running. `exitCode`/`endedAt`: what the relay saw;
    /// `endedByYou`: `doz sessions end` ended that program (a session that is not kept has no mark of it in its record);
    /// `restartInProgress`: a person's restart is opening it again.
    public static func state(session s: String, record rec: MacSessionRecord?, endedPid: Int?, exitCode: Int32?, endedAt: Date?,
                             endedByYou: Bool = false, restartInProgress: Bool = false) -> NotRunning {
        guard let rec else { return NotRunning(state: "removed", session: s, exitCode: exitCode, endedAt: endedAt, actions: ["detach"]) }
        var n = NotRunning(state: "ended", session: s, program: programName(rec.argv), exitCode: exitCode, endedAt: endedAt,
                           kept: rec.keep != nil, actions: [])
        guard let k = rec.keep else {
            if restartInProgress { n.state = "restarting"; n.actions = ["detach"]; return n }
            n.state = endedByYou ? "ended-by-you" : "ended"
            n.actions = ["restart", "keep", "detach"]
            return n
        }
        // The keeper's record of this exit, once it handled it.
        let handled = endedPid != nil && k.handledPid == endedPid
        if handled || endedPid == nil {
            n.exitCode = k.lastExit ?? exitCode
            n.endedAt = k.lastExitAt ?? endedAt
        }
        func cut(_ w: String?) -> String? { w.map { $0.count > whyLimit ? String($0.prefix(whyLimit - 1)) + "…" : $0 } }
        if restartInProgress {
            n.state = "restarting"; n.actions = ["end", "detach"]
        } else if k.endedByYou != nil {
            n.state = "ended-by-you"; n.actions = ["restart", "detach"]
        } else if k.suspendedAt != nil {
            n.state = "suspended"; n.why = cut(k.suspendedWhy); n.actions = ["restart", "detach"]
        } else if k.exitedCleanly != nil {
            n.state = "exited-cleanly"; n.actions = ["restart", "detach"]
        } else if k.stoppedAt != nil {
            n.state = "stopped"; n.why = cut(k.stoppedWhy ?? "stopped restarting"); n.actions = ["restart", "detach"]
        } else if let w = k.waiting {
            n.state = "waiting"; n.why = cut(k.waitingWhy ?? w); n.actions = ["restart", "end", "detach"]
        } else if !handled, endedPid != nil {
            n.state = "deciding"; n.actions = ["restart", "end", "detach"]
        } else {
            // Due (`nextAt`), or under way (the keeper clears `nextAt` as it starts one).
            n.state = "restarting"; n.dueAt = k.nextAt; n.actions = ["restart", "end", "detach"]
        }
        return n
    }

    /// "Claude Code" for Claude Code, else the program's file name.
    public static func programName(_ argv: [String]) -> String? {
        if MacPlace.isClaude(argv) { return "Claude Code" }
        return MacPlace.program(argv).map { ($0 as NSString).lastPathComponent }
    }

    /// The panel's words: its title, its lines, and the keys it offers — what the client draws (`now`: the countdown).
    public func words(now: Date = Date(), timeZone: TimeZone = .current) -> (title: String, lines: [String], keys: String) {
        let what = program ?? "Its program"
        var first: String
        if state == "removed" {
            first = "This session's record is gone."
        } else if let c = exitCode {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            f.timeZone = timeZone
            first = "\(what) exited (exit \(c))" + (endedAt.map { " at \(f.string(from: $0))" } ?? "") + "."
        } else {
            first = "\(what) is not running (its holder is gone)."
        }
        let same = program == "Claude Code" ? " — the same conversation" : ""
        let second: String
        switch state {
        case "restarting":
            if let due = dueAt {
                let s = max(0, Int(due.timeIntervalSince(now).rounded(.up)))
                second = s > 0 ? "Kept: restarting in \(KeepPolicy.minutes(TimeInterval(s)))\(same)." : "Kept: restarting now\(same)…"
            } else {
                second = (kept ? "Kept: restarting now" : "Restarting now") + "\(same)…"
            }
        case "deciding": second = "Kept: it restarts shortly unless something stops it…"
        case "waiting": second = "Kept, and waiting before it restarts: \(why ?? "it waits for you")."
        case "stopped": second = "Kept, but \(why ?? "stopped restarting") — r starts it again."
        case "suspended": second = "Kept, but suspended: \(why ?? "its keeper lost its role")."
        case "exited-cleanly": second = "Kept to restart only when it fails: it exited cleanly, so it stays ended."
        case "ended-by-you": second = "Ended by you: it is not restarted until you start it."
        case "removed": second = "\(CommandName.current) run @mac --session \(session) -- CMD starts a new one."
        default: second = "Not kept: it stays ended until you restart it."
        }
        var keys: [String] = []
        for a in actions {
            switch a {
            case "restart": keys.append(state == "restarting" ? "r restart now" : "r restart")
            case "end": keys.append(state == "restarting" || state == "deciding" ? "e end (no restart)" : "e end")
            case "keep": keys.append("k keep running")
            case "detach": keys.append("d detach")
            default: break
            }
        }
        return ("\(session) · not running", [first, second], keys.joined(separator: "    "))
    }
}
