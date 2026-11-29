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
    public var active: Bool { stoppedAt == nil && endedByYou == nil && waiting == nil }

    /// Its state in a word: `running`, `restarting`, `stopped-restarting`, `waiting` or `ended-by-you` (`running` is
    /// "kept"; the caller knows whether its program runs).
    public var state: String {
        if endedByYou != nil { return "ended-by-you" }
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

    public init(_ k: MacKeep) {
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
            case "consent": t = "kept · start at login needs your consent"
            case "login": t = "kept · waiting for a daemon from your login"
            default: t = "kept · waiting for you" + (waiting.map { " (\($0))" } ?? "")
            }
        case "ended-by-you": t = "kept · ended by you (not restarted until you start it)"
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

/// The restart policy, pure (790a; KeepPolicyTests). On death only — any exit, `/exit` (exit 0) included; never on silence.
/// Backoff 2 s, 10 s, 60 s, then 300 s for each restart of a streak; a run longer than 10 minutes ends the streak. A streak's
/// sixth death (five automatic restarts, none of whose runs lasted 10 minutes) stops it: "stopped restarting". You ending it
/// is never a death; your restart clears everything and is not counted.
public enum KeepPolicy {
    public static let backoff: [TimeInterval] = [2, 10, 60, 300]
    /// A run at least this long ends the streak (the backoff starts again at its first step).
    public static let resetAfter: TimeInterval = 600
    /// The automatic restarts of one streak; the death after them stops it.
    public static let cap = 5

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
    public static func onExit(_ k: MacKeep, pid: Int?, code: Int32?, now: Date, schedule: [TimeInterval] = backoff) -> (MacKeep, Decision) {
        var k = k
        if let pid, k.handledPid == pid { return (k, .none) }
        guard k.active, k.nextAt == nil else { return (k, .none) }
        k.handledPid = pid
        k.lastExit = code
        k.lastExitAt = now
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
        k.endedByYou = nil
        k.nextAt = nil
        k.askID = nil
        k.askRoom = nil
        k.upSince = now
        if k.total ?? 0 > 0 || k.lastRestartAt != nil { k.lastRestartBy = "person"; k.lastRestartAt = now }
        return k
    }

    /// 790b: the login start resumed it at `now` (after a lost login or a restart of the Mac): counted in the total, never in
    /// the streak (it is no death).
    public static func resumedAtLogin(_ k: MacKeep, now: Date) -> MacKeep {
        var k = k
        k.total = (k.total ?? 0) + 1
        k.lastRestartAt = now
        k.lastRestartBy = "login"
        k.upSince = now
        k.nextAt = nil
        k.loginResume = nil
        k.waiting = nil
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
