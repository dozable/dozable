import DozableKit
import Foundation

// 791f: schedules — a prompt the DAEMON types into an agent on a timer, for a workspace or for this Mac
// (docs/engineering/sessions.md, "Schedules"). A schedule belongs to its owner, never to the session that added it: it is a record
// here, read by every daemon of the store, so it outlives the agent's restart, the session that added it and a daemon's
// replacement (the login hand-over, an upgrade), and it never expires.
//
//     <store>/schedules/schedules.json      0600 in a 0700 folder; fields only ever added (`ScheduleFile`)
//
// When it is due, the prompt is typed only when the agent is idle by its screen (790c's rule: an empty prompt box, no
// spinner, nothing unsent — never time since output). Sends due while it works COLLAPSE to one: the one waiting is skipped
// at the next due time (`skipped-busy`) and the new one waits instead, so when the agent goes idle it is typed once
// (`collapsed`). Quiet hours hold in the schedule's zone (default this Mac's); `at:` times are wall-clock in that zone (a
// daylight-saving change neither doubles nor loses a run); `every:` is elapsed time. A send while the agent is stopped is
// skipped and said (`agent-down`), never queued.

/// One schedule's record.
public struct ScheduleRecord: Codable, Equatable, Sendable {
    public var name: String
    /// `mac` (this Mac's own) or a workspace's name.
    public var owner: String
    /// The agent it prompts: a workspace's agent's name (`--in W`), or a session on this Mac (`--mac`).
    public var to: String
    /// `every:` in seconds (elapsed time from `anchor`), or `at:` clock times as written (`:04,:19`, `09:00,17:30`).
    public var every: Int?
    public var at: String?
    /// The prompt's text, or a file read at each send (absolute; yours; at most 64 KiB) — one of the two.
    public var prompt: String?
    public var promptFile: String?
    /// Quiet hours `HH:MM-HH:MM` in its zone (nil: none).
    public var quiet: String?
    /// Its zone (an IANA name); nil: this Mac's, whatever it is at the time.
    public var zone: String?
    public var createdAt: Date
    /// `every:`'s start: its sends are `anchor + k × every`.
    public var anchor: Date
    /// Paused by a person: nothing is sent until resumed.
    public var pausedAt: Date?
    /// A space file's `lives: run` (removed at the run's finish); nil: the workspace's (or this Mac's).
    public var lives: String?
    /// Who added it: `you`, or `space` (a space file's `up`).
    public var addedBy: String?

    // Its state.
    /// The next due time.
    public var nextAt: Date?
    /// The last outcome and when: `delivered`, `collapsed`, `skipped-busy`, `skipped-quiet`, `agent-down`, `prompt-missing`.
    public var lastAt: Date?
    public var lastOutcome: String?
    public var lastNote: String?
    /// A send due while the agent worked, waiting for it to go idle (its due time); and how many were skipped meanwhile.
    public var waitingSince: Date?
    public var waitingSkipped: Int?
    /// The agent was down at its last send: said once per stretch (in Needs you); cleared by a delivery.
    public var downSaid: Bool?
    /// How many it has typed.
    public var sent: Int?
    /// The last few outcomes, newest last.
    public var history: [ScheduleEvent]?

    public init(name: String, owner: String, to: String, createdAt: Date = Date()) {
        self.name = name; self.owner = owner; self.to = to; self.createdAt = createdAt; self.anchor = createdAt
    }
}

/// One outcome.
public struct ScheduleEvent: Codable, Equatable, Sendable {
    public var at: Date
    /// The due time it was for.
    public var due: Date
    public var outcome: String
    public var note: String?
    public init(at: Date, due: Date, outcome: String, note: String? = nil) { self.at = at; self.due = due; self.outcome = outcome; self.note = note }
}

/// `<store>/schedules/schedules.json`.
public struct ScheduleFile: Codable, Equatable, Sendable {
    public var version = 1
    public var schedules: [String: ScheduleRecord] = [:]
    public init() {}
}

public enum ScheduleStore {
    public static func folder(_ store: DozableStore) -> URL { store.root.appendingPathComponent("schedules") }
    public static func url(_ store: DozableStore) -> URL { folder(store).appendingPathComponent("schedules.json") }

    public static func read(_ store: DozableStore) -> ScheduleFile {
        guard let d = try? Data(contentsOf: url(store)), let f = try? HostWire.decoder.decode(ScheduleFile.self, from: d) else { return ScheduleFile() }
        return f
    }

    public static func write(_ store: DozableStore, _ f: ScheduleFile) throws {
        try FileManager.default.createDirectory(at: folder(store), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try SavedScreens.writePrivate(try HostWire.encoder.encode(f), to: url(store))
    }
}

/// What a schedule request carries (`schedule-add`, `schedule-edit`; the others name it only).
public struct ScheduleSpec: Codable, Equatable, Sendable {
    public var name: String
    /// A workspace (`--in W`); nil: this Mac's (`--mac`).
    public var workspace: String?
    /// 792: a workspace group (`--group G`): the schedule is the group's (owner `group:G`) and `to` is its group manager,
    /// who belongs to none of its workspaces. Additive.
    public var group: String?
    public var to: String?
    public var every: Int?
    public var at: String?
    public var prompt: String?
    public var promptFile: String?
    public var quiet: String?
    /// `schedule-edit`: quiet hours taken away.
    public var noQuiet: Bool?
    public var zone: String?
    public var lives: String?
    public var addedBy: String?
    public init(name: String) { self.name = name }
}

/// One schedule as `doz schedule ls` shows it.
public struct ScheduleRow: Codable, Equatable, Sendable {
    public var name: String
    public var owner: String
    public var to: String
    /// `every 15m` or `at :04,:19,:34,:49`.
    public var when: String
    public var quiet: String?
    /// The zone its times and quiet hours are in, and whether it is this Mac's.
    public var zone: String
    public var zoneIsMac: Bool
    /// `active`, `paused`, `waiting` (a send waits for the agent to go idle).
    public var state: String
    public var next: Date?
    public var lastAt: Date?
    public var lastOutcome: String?
    public var lastNote: String?
    public var sent: Int
    /// The prompt's text (nil: it is a file's), or the file it is read from.
    public var prompt: String?
    public var promptFile: String?
    public var history: [ScheduleEvent]?
    /// 791 (S-F2): the due time of the send waiting now for the agent to go idle (no outcome yet).
    public var waitingDue: Date?
}

public struct ScheduleList: Codable, Equatable, Sendable {
    public var schedules: [ScheduleRow]
    public init(schedules: [ScheduleRow]) { self.schedules = schedules }
}

public struct ScheduleDone: Codable, Equatable, Sendable {
    public var schedule: ScheduleRow?
    public var notice: String?
    public init(schedule: ScheduleRow?, notice: String? = nil) { self.schedule = schedule; self.notice = notice }
}

/// The rules, pure (ScheduleTests): when it is due, quiet hours, and what a tick does.
public enum SchedulePolicy {
    public static let outcomes = ["delivered", "collapsed", "skipped-busy", "skipped-quiet", "agent-down", "prompt-missing"]
    public static let historyKept = 20
    public static let maximumPromptBytes = 16 << 10
    public static let maximumPromptFileBytes = 64 << 10
    /// The tick: 15 s, or `DOZ_TEST_SCHEDULE_TICK` (seconds) in a guarded run.
    public static func tick(_ env: [String: String]) -> TimeInterval {
        guard TestSafety.guarded(env), let s = env["DOZ_TEST_SCHEDULE_TICK"], let v = Double(s), v > 0 else { return 15 }
        return v
    }
    /// The shortest `every`: a minute (in a guarded run, a second: the CLI rows' own clock).
    public static func minimumEvery(_ env: [String: String]) -> Int { TestSafety.guarded(env) && env["DOZ_TEST_SCHEDULE_TICK"] != nil ? 1 : 60 }

    /// Why `n` can't be a schedule's name (nil: it can).
    public static func nameRefusal(_ n: String) -> String? {
        SpaceFormat.isName(n) && n.count <= 40 ? nil : "\"\(n)\" can't be a schedule's name: a lower-case letter, then lower-case letters, digits and - (at most 40)"
    }

    /// The zone it uses (its own, else this Mac's).
    public static func zone(_ s: ScheduleRecord, mac: TimeZone = .current) -> TimeZone {
        s.zone.flatMap { TimeZone(identifier: $0) } ?? mac
    }

    // MARK: when

    /// The first due time strictly after `t`. `every`: elapsed time from the anchor; `at`: wall-clock times in `zone` — a
    /// daily time that the clock skips (spring forward) runs at the same minutes past the hour after the gap, one the
    /// clock repeats (fall back) runs once; a minute past every hour runs once per real hour (so the repeated hour, an
    /// hour of elapsed time, is not a doubled run).
    public static func next(_ s: ScheduleRecord, after t: Date, zone: TimeZone) -> Date? {
        if let e = s.every, e > 0 {
            let elapsed = t.timeIntervalSince(s.anchor)
            let k = elapsed < 0 ? 0 : floor(elapsed / Double(e)) + 1
            return s.anchor.addingTimeInterval(k * Double(e))
        }
        guard let at = s.at, let times = SpaceDozable.clockTimes(at) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var best: Date?
        for x in times {
            let d: Date?
            if let h = x.hour {
                var after = t
                var found: Date?
                for _ in 0..<3 {
                    guard let c = cal.nextDate(after: after, matching: DateComponents(hour: h, minute: x.minute, second: 0),
                                               matchingPolicy: .nextTimePreservingSmallerComponents, repeatedTimePolicy: .first, direction: .forward) else { break }
                    // The clock's second pass through a repeated time is not another day's run.
                    if repeated(c, cal: cal) { after = c; continue }
                    found = c
                    break
                }
                d = found
            } else {
                d = nextMinutePastTheHour(x.minute, after: t, cal: cal)
            }
            if let d, best == nil || d < best! { best = d }
        }
        return best
    }

    /// Is `d`'s wall-clock time one the clock showed already, half an hour or an hour before (a fall-back's second pass)?
    static func repeated(_ d: Date, cal: Calendar) -> Bool {
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        let w = cal.dateComponents(parts, from: d)
        return [1800.0, 3600.0].contains { cal.dateComponents(parts, from: d.addingTimeInterval(-$0)) == w }
    }

    /// The first instant after `t` whose wall clock in `cal`'s zone reads `:MM` (every real hour has one — a repeated hour
    /// two, an hour apart).
    static func nextMinutePastTheHour(_ m: Int, after t: Date, cal: Calendar) -> Date? {
        // Whole minutes: every zone's offset is whole minutes.
        var x = Date(timeIntervalSince1970: (floor(t.timeIntervalSince1970 / 60) + 1) * 60)
        for _ in 0..<(26 * 60) {
            if cal.component(.minute, from: x) == m { return x }
            x = x.addingTimeInterval(60)
        }
        return nil
    }

    /// Is `t` inside quiet hours `q` (`HH:MM-HH:MM`, across midnight when the end is earlier) in `zone`?
    public static func inQuiet(_ q: String?, at t: Date, zone: TimeZone) -> Bool {
        guard let q, let (from, to) = SpaceDozable.quietHours(q) else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let c = cal.dateComponents([.hour, .minute], from: t)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return from < to ? (m >= from && m < to) : (m >= from || m < to)
    }

    // MARK: a tick

    /// What the agent's screen says now.
    public enum Look: Equatable, Sendable {
        /// Not running (stopped, ended, its sandbox asleep or off, or no such agent now).
        case down(String)
        /// Running and not idle (why: it is working, its prompt holds text, its prompt is not on screen).
        case busy(String)
        case idle
    }

    /// What to do after a tick's decision.
    public enum Act: Equatable, Sendable {
        case none
        /// Type the prompt now; when typed, `typed(…)` with `outcome`.
        case type(outcome: String, due: Date)
    }

    /// One tick at `now`. `look` is asked (once) only when a send is to be made — the one due or the one waiting.
    /// `forced`: a person's `run-now` — a send due now (quiet hours and a pause do not hold it; the screen rule does).
    /// Returns the record after and what to do.
    public static func step(_ s0: ScheduleRecord, now: Date, zone: TimeZone, forced: Bool = false,
                            look: () -> Look) -> (ScheduleRecord, Act) {
        var s = s0
        if s.pausedAt != nil, !forced { return (s, .none) }
        if s.nextAt == nil { s.nextAt = next(s, after: now, zone: zone) }
        let due = forced || (s.nextAt.map { $0 <= now } ?? false)
        let dueAt = forced ? now : (s.nextAt ?? now)
        // A due time missed while the daemon was away (or the Mac slept) is sent once, never once per missed time.
        if due && !forced { s.nextAt = next(s, after: now, zone: zone) }
        var waited = false
        if due, let w = s.waitingSince {
            // One waits already: the next due time skips it (it collapses into this one, which waits instead).
            s = record(s, now: now, due: w, outcome: "skipped-busy", note: "still working at the next due time: this send waits instead")
            s.waitingSince = dueAt
            s.waitingSkipped = (s.waitingSkipped ?? 0) + 1
            waited = true
        } else if due {
            s.waitingSince = nil
            s.waitingSkipped = 0
        } else if s.waitingSince != nil {
            waited = true
        }
        // A send to make now: the one due, or the one waiting.
        guard due || s.waitingSince != nil else { return (s, .none) }
        let pending = s.waitingSince ?? dueAt
        if !forced, inQuiet(s.quiet, at: now, zone: zone) {
            var r = record(s, now: now, due: pending, outcome: "skipped-quiet",
                           note: waited ? "it waited for the agent until quiet hours began" : "quiet hours \(s.quiet!) \(s.zone ?? zone.identifier)")
            r.waitingSince = nil; r.waitingSkipped = nil
            return (r, .none)
        }
        switch look() {
        case .down(let why):
            var r = record(s, now: now, due: pending, outcome: "agent-down", note: why + " — skipped, not queued")
            r.waitingSince = nil; r.waitingSkipped = nil
            return (r, .none)
        case .busy:
            if s.waitingSince == nil { s.waitingSince = pending; s.waitingSkipped = 0 }
            return (s, .none)
        case .idle:
            let outcome = (s.waitingSkipped ?? 0) > 0 ? "collapsed" : "delivered"
            return (s, .type(outcome: outcome, due: pending))
        }
    }

    /// Would this tick look at the agent (a send to make now)? The caller looks only then, and passes what it saw.
    public static func wantsLook(_ s: ScheduleRecord, now: Date, zone: TimeZone, forced: Bool = false) -> Bool {
        var asked = false
        _ = step(s, now: now, zone: zone, forced: forced) { asked = true; return .busy("") }
        return asked
    }

    /// After the prompt was typed (`ok`) or could not be.
    public static func typed(_ s0: ScheduleRecord, now: Date, due: Date, outcome: String, ok: Bool, why: String? = nil) -> ScheduleRecord {
        var s = s0
        let n = s.waitingSkipped ?? 0
        s.waitingSince = nil
        s.waitingSkipped = nil
        guard ok else { return record(s, now: now, due: due, outcome: "agent-down", note: (why ?? "it could not be typed into") + " — skipped, not queued") }
        s.sent = (s.sent ?? 0) + 1
        s.downSaid = nil
        let late = now.timeIntervalSince(due) >= 60
        var note: String?
        if outcome == "collapsed" { note = "typed once for \(n + 1) sends due while it worked" }
        else if late { note = "typed when it went idle" }
        return record(s, now: now, due: due, outcome: outcome, note: note)
    }

    /// The prompt could not be read (its file): skipped and said.
    public static func promptMissing(_ s: ScheduleRecord, now: Date, due: Date, why: String) -> ScheduleRecord {
        var r = record(s, now: now, due: due, outcome: "prompt-missing", note: why)
        r.waitingSince = nil; r.waitingSkipped = nil
        return r
    }

    static func record(_ s0: ScheduleRecord, now: Date, due: Date, outcome: String, note: String?) -> ScheduleRecord {
        var s = s0
        s.lastAt = now
        s.lastOutcome = outcome
        s.lastNote = note
        s.history = Array(((s.history ?? []) + [ScheduleEvent(at: now, due: due, outcome: outcome, note: note)]).suffix(historyKept))
        return s
    }

    // MARK: words

    public static func when(_ s: ScheduleRecord) -> String {
        if let e = s.every { return "every " + period(e) }
        return "at " + (s.at ?? "?")
    }

    /// `15m`, `2h`, `1d`, `90s`.
    public static func period(_ e: Int) -> String {
        if e % 86400 == 0 { return "\(e / 86400)d" }
        if e % 3600 == 0 { return "\(e / 3600)h" }
        if e % 60 == 0 { return "\(e / 60)m" }
        return "\(e)s"
    }

    public static func row(_ s: ScheduleRecord, mac: TimeZone = .current) -> ScheduleRow {
        let z = zone(s, mac: mac)
        let state = s.pausedAt != nil ? "paused" : s.waitingSince != nil ? "waiting" : "active"
        // As written (Foundation names UTC "GMT").
        return ScheduleRow(name: s.name, owner: s.owner, to: s.to, when: when(s), quiet: s.quiet, zone: s.zone ?? z.identifier, zoneIsMac: s.zone == nil,
                           state: state, next: s.pausedAt == nil ? s.nextAt : nil, lastAt: s.lastAt, lastOutcome: s.lastOutcome, lastNote: s.lastNote,
                           sent: s.sent ?? 0, prompt: s.promptFile == nil ? s.prompt : nil, promptFile: s.promptFile, history: s.history,
                           waitingDue: s.pausedAt == nil ? s.waitingSince : nil)
    }

    /// 791 (S-F2): `doz schedule show`'s list — EVERY due time with its outcome, newest first, by the time it was DUE
    /// (a send skipped while the agent worked is decided at the next due time, a collapsed one when the agent went idle:
    /// listed by when the decision came, 16:01's skip read as 16:19's), the one waiting now first. `limit` entries.
    public static func dueLines(_ r: ScheduleRow, zone: TimeZone, now: Date = Date(), limit: Int = 10) -> [String] {
        var out: [String] = []
        if let w = r.waitingDue { out.append("\(clock(w, zone: zone, now: now))  waiting  for the agent to go idle") }
        for e in (r.history ?? []).sorted(by: { ($0.due, $0.at) > ($1.due, $1.at) }) {
            var t = "\(clock(e.due, zone: zone, now: now))  \(e.outcome)"
            if abs(e.at.timeIntervalSince(e.due)) >= 60 {
                t += "  (\(e.outcome == "delivered" || e.outcome == "collapsed" ? "typed" : "decided") \(clock(e.at, zone: zone, now: now)))"
            }
            if let n = e.note { t += "  \(n)" }
            out.append(t)
        }
        return Array(out.prefix(limit))
    }

    /// The outcome in words.
    public static func outcomeWords(_ o: String?) -> String {
        switch o {
        case "delivered": "delivered"
        case "collapsed": "delivered once (sends collapsed while it worked)"
        case "skipped-busy": "skipped: it was working"
        case "skipped-quiet": "skipped: quiet hours"
        case "agent-down": "skipped: the agent was not running"
        case "prompt-missing": "skipped: its prompt file could not be read"
        case nil: "not run yet"
        default: o!
        }
    }

    /// The row's words for a person (`doz schedule ls`).
    public static func line(_ r: ScheduleRow, mac: TimeZone = .current) -> String {
        var t = "\(r.name)  to \(r.to)  \(r.when)"
        if let q = r.quiet { t += ", quiet \(q.replacingOccurrences(of: "-", with: "–"))" }
        t += "  \(r.zone)\(r.zoneIsMac ? " (this Mac's)" : "")"
        t += "  owner \(OwnerWords.short(r.owner))"
        switch r.state {
        case "paused": t += "  paused"
        case "waiting": t += "  waiting for the agent to go idle"
        default: if let n = r.next { t += "  next \(clock(n, zone: TimeZone(identifier: r.zone) ?? mac))" }
        }
        t += "  last: " + outcomeWords(r.lastOutcome)
        return t
    }

    /// A time in words in `zone`: `14:04` today, else `Tue 14:04`.
    public static func clock(_ d: Date, zone: TimeZone, now: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = cal.isDate(d, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return f.string(from: d)
    }

    /// The plan's words for a space file's schedule.
    public static func planText(_ q: ScheduleSpec, macZone: TimeZone = .current) -> String {
        var t = "send the schedule \(q.name) to \(q.to ?? "?") "
        t += q.every.map { "every " + period($0) } ?? "at \(q.at ?? "?")"
        if let qh = q.quiet { t += ", quiet \(qh.replacingOccurrences(of: "-", with: "–"))" }
        t += " \(q.zone ?? macZone.identifier)\(q.zone == nil ? " (this Mac's)" : "")"
        t += "; typed only when it is idle"
        return t
    }
}
