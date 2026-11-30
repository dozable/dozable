import Foundation
import XCTest
@testable import DozableHost

/// 791f: schedules' rules with an injected clock — due times (`every` elapsed, `at` wall-clock in the zone, across both of
/// Sydney's daylight-saving changes), quiet hours across midnight, a tick's outcomes (idle, busy and collapsed, quiet, the
/// agent down), run-now, a pause, eight days with no expiry; the screen rule. The daemon end to end with a FAKE claude is
/// `make test-cli-host` SC1–SC8; `ScheduleHostTests` is the daemon's part in process with a fake port.
final class ScheduleTests: XCTestCase {
    let sydney = TimeZone(identifier: "Australia/Sydney")!
    let iso = ISO8601DateFormatter()
    func t(_ s: String) -> Date { iso.date(from: s)! }

    func sched(every: Int? = nil, at: String? = nil, quiet: String? = nil, anchor: Date? = nil) -> ScheduleRecord {
        var s = ScheduleRecord(name: "loop", owner: "team", to: "lead", createdAt: anchor ?? t("2026-01-01T00:00:00Z"))
        s.every = every; s.at = at; s.quiet = quiet; s.zone = "Australia/Sydney"; s.prompt = "review the loop"
        return s
    }

    /// Every due time after `from` up to `to`.
    func runs(_ s: ScheduleRecord, from: Date, to: Date) -> [Date] {
        var out: [Date] = []
        var x = from
        while let n = SchedulePolicy.next(s, after: x, zone: sydney), n <= to { out.append(n); x = n }
        return out
    }

    func local(_ d: Date) -> String {
        let f = DateFormatter()
        f.timeZone = sydney
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm xxx"
        return f.string(from: d)
    }

    // MARK: when (T1, T8)

    func testClockMinutesArriveAtThoseMinutes() {
        let r = runs(sched(at: ":04,:19,:34,:49"), from: t("2026-03-01T00:00:00Z"), to: t("2026-03-01T02:00:00Z"))
        XCTAssertEqual(r.count, 8)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = sydney
        XCTAssertEqual(r.map { cal.component(.minute, from: $0) }, [4, 19, 34, 49, 4, 19, 34, 49])
        XCTAssertTrue(r.allSatisfy { cal.component(.second, from: $0) == 0 })
    }

    func testDaylightSavingEndsNeitherDoublesNorLosesARun() {
        // Sydney, 5 April 2026: 03:00 AEDT becomes 02:00 AEST (the hour 02:00–02:59 is lived twice).
        let q = runs(sched(at: ":04,:19,:34,:49"), from: t("2026-04-04T13:00:00Z"), to: t("2026-04-04T19:00:00Z"))
        XCTAssertEqual(q.count, 24, q.map(local).joined(separator: ", "))
        XCTAssertEqual(Set(zip(q, q.dropFirst()).map { $1.timeIntervalSince($0) }), [900], "every 15 minutes of real time, through the change")
        // A time of day runs once on the day the clock repeats it.
        let d = runs(sched(at: "02:30"), from: t("2026-04-03T00:00:00Z"), to: t("2026-04-06T00:00:00Z"))
        XCTAssertEqual(d.map(local), ["2026-04-04 02:30 +11:00", "2026-04-05 02:30 +11:00", "2026-04-06 02:30 +10:00"], "once a day, never twice")
        // Every: elapsed time.
        let e = runs(sched(every: 900, anchor: t("2026-04-04T12:00:00Z")), from: t("2026-04-04T13:00:00Z"), to: t("2026-04-04T19:00:00Z"))
        XCTAssertEqual(e.count, 24)
        XCTAssertEqual(Set(zip(e, e.dropFirst()).map { $1.timeIntervalSince($0) }), [900])
    }

    func testDaylightSavingStartsNeitherDoublesNorLosesARun() {
        // Sydney, 4 October 2026: 02:00 AEST becomes 03:00 AEDT (the hour 02:00–02:59 never happens).
        let q = runs(sched(at: ":04,:19,:34,:49"), from: t("2026-10-03T13:00:00Z"), to: t("2026-10-03T19:00:00Z"))
        XCTAssertEqual(q.count, 24, q.map(local).joined(separator: ", "))
        XCTAssertEqual(Set(zip(q, q.dropFirst()).map { $1.timeIntervalSince($0) }), [900])
        // A time of day the clock skips runs once that day, just after the gap.
        let d = runs(sched(at: "02:30"), from: t("2026-10-02T00:00:00Z"), to: t("2026-10-05T00:00:00Z"))
        XCTAssertEqual(d.map(local), ["2026-10-03 02:30 +10:00", "2026-10-04 03:30 +11:00", "2026-10-05 02:30 +11:00"], "one a day, none lost")
        let e = runs(sched(every: 3600, anchor: t("2026-10-03T12:00:00Z")), from: t("2026-10-03T13:00:00Z"), to: t("2026-10-03T19:00:00Z"))
        XCTAssertEqual(Set(zip(e, e.dropFirst()).map { $1.timeIntervalSince($0) }), [3600], "every: elapsed hours, whatever the clock says")
    }

    func testQuietHoursAcrossMidnightInTheZone() {
        // 20:00–06:00 Sydney (AEDT, +11, in March).
        func q(_ utc: String) -> Bool { SchedulePolicy.inQuiet("20:00-06:00", at: t(utc), zone: sydney) }
        XCTAssertFalse(q("2026-03-02T08:59:00Z"))      // 19:59
        XCTAssertTrue(q("2026-03-02T09:00:00Z"))       // 20:00
        XCTAssertTrue(q("2026-03-02T16:00:00Z"))       // 03:00
        XCTAssertTrue(q("2026-03-02T18:59:00Z"))       // 05:59
        XCTAssertFalse(q("2026-03-02T19:00:00Z"))      // 06:00
        XCTAssertTrue(SchedulePolicy.inQuiet("09:00-17:00", at: t("2026-03-02T00:00:00Z"), zone: sydney))   // 11:00
        XCTAssertFalse(SchedulePolicy.inQuiet("09:00-17:00", at: t("2026-03-02T07:00:00Z"), zone: sydney))  // 18:00
        XCTAssertFalse(SchedulePolicy.inQuiet(nil, at: Date(), zone: sydney))
        // The same instant in London is not quiet: the zone decides.
        XCTAssertFalse(SchedulePolicy.inQuiet("20:00-06:00", at: t("2026-03-02T16:00:00Z"), zone: TimeZone(identifier: "Europe/London")!))
    }

    // MARK: a tick

    /// A run of ticks every `step` seconds from `from` to `to`; `look(now)` is the agent; the prompts typed and the record.
    func simulate(_ s0: ScheduleRecord, from: Date, to: Date, step: TimeInterval = 60, look: (Date) -> SchedulePolicy.Look,
                  forcedAt: Set<Date> = []) async -> (ScheduleRecord, [Date]) {
        var s = s0
        var typed: [Date] = []
        var now = from
        while now <= to {
            let l = look(now)
            let (after, act) = SchedulePolicy.step(s, now: now, zone: sydney, forced: forcedAt.contains(now)) { l }
            s = after
            if case .type(let outcome, let due) = act {
                typed.append(now)
                s = SchedulePolicy.typed(s, now: now, due: due, outcome: outcome, ok: true)
            }
            now = now.addingTimeInterval(step)
        }
        return (s, typed)
    }

    func testQuietHoursHoldAndTheFirstSendAfterThemIsOnTime() async {
        // T2: :04/:19/:34/:49 with quiet 20:00–06:00 Sydney, an idle agent, 18:00 to 07:00 (AEDT).
        var s = sched(at: ":04,:19,:34,:49", quiet: "20:00-06:00")
        s.nextAt = SchedulePolicy.next(s, after: t("2026-03-02T07:00:00Z"), zone: sydney)
        let (after, typed) = await simulate(s, from: t("2026-03-02T07:00:00Z"), to: t("2026-03-02T20:00:00Z"), look: { _ in .idle })
        let quiet = typed.filter { SchedulePolicy.inQuiet("20:00-06:00", at: $0, zone: sydney) }
        XCTAssertTrue(quiet.isEmpty, "nothing in quiet hours: \(quiet.map(local))")
        let morning = typed.first { $0 > t("2026-03-02T18:00:00Z") }
        XCTAssertEqual(morning.map(local), "2026-03-03 06:04 +11:00", "the first send after 06:00 is on time")
        XCTAssertEqual(typed.count, 8 + 4, "18:04–19:49 and 06:04–06:49")
        XCTAssertEqual(after.lastOutcome, "delivered")
        XCTAssertTrue(after.history?.contains { $0.outcome == "skipped-quiet" && $0.note == "quiet hours 20:00-06:00 Australia/Sydney" } == true)
    }

    func testSendsWhileItWorksCollapseToOne() async {
        // T3: mid-turn for an hour (10:00–10:55): four due times, then idle — one prompt, never a queue of four.
        var s = sched(at: ":04,:19,:34,:49")
        let from = t("2026-03-02T23:00:00Z")      // 10:00 AEDT
        s.nextAt = SchedulePolicy.next(s, after: from, zone: sydney)
        let busyUntil = t("2026-03-02T23:55:00Z")
        let (after, typed) = await simulate(s, from: from, to: t("2026-03-02T23:58:00Z"), look: { $0 < busyUntil ? .busy("it is working") : .idle })
        XCTAssertEqual(typed.map(local), ["2026-03-03 10:55 +11:00"], "typed once, when it went idle")
        XCTAssertEqual(after.lastOutcome, "collapsed")
        XCTAssertEqual(after.history?.map(\.outcome), ["skipped-busy", "skipped-busy", "skipped-busy", "collapsed"])
        XCTAssertEqual(after.lastNote, "typed once for 4 sends due while it worked")
        XCTAssertNil(after.waitingSince)
        XCTAssertEqual(after.sent, 1)
        // 791 (S-F2): `schedule show` lists EVERY due time with its outcome, by the time it was due — :04, :19, :34
        // skipped (decided at the next), :49 collapsed (typed at 10:55) — never by the time it was decided.
        let lines = SchedulePolicy.dueLines(SchedulePolicy.row(after), zone: sydney, now: t("2026-03-02T23:58:00Z"))
        XCTAssertEqual(lines.map { String($0.prefix(5)) }, ["10:49", "10:34", "10:19", "10:04"], "\(lines)")
        XCTAssertTrue(lines[0].hasPrefix("10:49  collapsed  (typed 10:55)  typed once for 4 sends"), lines[0])
        XCTAssertTrue(lines[3].hasPrefix("10:04  skipped-busy  (decided 10:19)"), lines[3])
        // The one waiting now (no outcome yet) is listed too, first.
        let (mid, _) = await simulate(s, from: from, to: t("2026-03-02T23:30:00Z"), look: { _ in .busy("it is working") })
        let waiting = SchedulePolicy.dueLines(SchedulePolicy.row(mid), zone: sydney, now: t("2026-03-02T23:30:00Z"))
        XCTAssertEqual(waiting.map { String($0.prefix(5)) }, ["10:19", "10:04"], "\(waiting)")
        XCTAssertTrue(waiting[0].hasPrefix("10:19  waiting"), waiting[0])
        // A send due while it worked, then idle before the next: delivered (late), not collapsed.
        let (one, typed1) = await simulate(s, from: from, to: t("2026-03-02T23:12:00Z"),
                                           look: { $0 < t("2026-03-02T23:10:00Z") ? .busy("it is working") : .idle })
        XCTAssertEqual(typed1.map(local), ["2026-03-03 10:10 +11:00"])
        XCTAssertEqual(one.lastOutcome, "delivered")
        XCTAssertEqual(one.lastNote, "typed when it went idle")
    }

    func testAStoppedAgentsSendsAreSkippedAndSaidNeverQueued() async {
        // T5: down from 10:00 to 11:00, up after: nothing typed for the sends it missed; the next is at its time.
        var s = sched(at: ":04,:19,:34,:49")
        let from = t("2026-03-02T23:00:00Z")
        s.nextAt = SchedulePolicy.next(s, after: from, zone: sydney)
        let (after, typed) = await simulate(s, from: from, to: t("2026-03-03T00:10:00Z"),
                                            look: { $0 < t("2026-03-03T00:00:00Z") ? .down("lead is stopped") : .idle })
        XCTAssertEqual(typed.map(local), ["2026-03-03 11:04 +11:00"], "no catch-up: the next send at its time")
        XCTAssertEqual(after.history?.prefix(4).map(\.outcome), ["agent-down", "agent-down", "agent-down", "agent-down"])
        XCTAssertEqual(after.history?.first?.note, "lead is stopped — skipped, not queued")
        XCTAssertEqual(after.lastOutcome, "delivered")
    }

    func testAWaitingSendMeetsQuietHours() async {
        var s = sched(at: "19:50", quiet: "20:00-06:00")
        let from = t("2026-03-02T08:45:00Z")       // 19:45
        s.nextAt = SchedulePolicy.next(s, after: from, zone: sydney)
        let (after, typed) = await simulate(s, from: from, to: t("2026-03-02T09:30:00Z"), look: { _ in .busy("it is working") })
        XCTAssertTrue(typed.isEmpty)
        XCTAssertEqual(after.lastOutcome, "skipped-quiet")
        XCTAssertEqual(after.lastNote, "it waited for the agent until quiet hours began")
        XCTAssertNil(after.waitingSince)
    }

    func testRunsForEightDaysWithNoExpiry() async {
        // T6: Claude Code's own cron expires after 7 days; a schedule does not.
        var s = sched(every: 900, anchor: t("2026-03-01T00:00:00Z"))
        s.nextAt = SchedulePolicy.next(s, after: s.anchor, zone: sydney)
        let (after, typed) = await simulate(s, from: t("2026-03-01T00:00:00Z"), to: t("2026-03-09T00:00:00Z"), look: { _ in .idle })
        XCTAssertEqual(typed.count, 8 * 96)
        XCTAssertEqual(after.sent, 8 * 96)
        XCTAssertGreaterThan(typed.last!, t("2026-03-08T23:00:00Z"), "still sending on the eighth day")
    }

    func testAMissedTimeIsSentOnceNotOncePerMissedTime() async {
        // The daemon away 10:00–12:00 (or the Mac asleep): at its return, one send.
        var s = sched(every: 900, anchor: t("2026-03-02T23:00:00Z"))
        s.nextAt = t("2026-03-02T23:15:00Z")
        let (after, act) = SchedulePolicy.step(s, now: t("2026-03-03T01:00:30Z"), zone: sydney) { .idle }
        guard case .type(let outcome, _) = act else { return XCTFail("\(act)") }
        XCTAssertEqual(outcome, "delivered")
        XCTAssertEqual(after.nextAt, t("2026-03-03T01:15:00Z"))
    }

    func testRunNowAndAPause() async {
        var s = sched(at: "09:00", quiet: "00:00-23:59")
        s.nextAt = t("2026-03-03T22:00:00Z")
        let now = t("2026-03-02T23:00:00Z")
        // Run now: quiet hours do not hold it; the screen rule does.
        var (a, act) = SchedulePolicy.step(s, now: now, zone: sydney, forced: true) { .idle }
        XCTAssertEqual(act, .type(outcome: "delivered", due: now))
        XCTAssertEqual(a.nextAt, s.nextAt, "run-now leaves its next time")
        (a, act) = SchedulePolicy.step(s, now: now, zone: sydney, forced: true) { .busy("it is working") }
        XCTAssertEqual(act, .none)
        XCTAssertEqual(a.waitingSince, now, "a working agent gets it when idle")
        // Paused: nothing, its look not even asked.
        s.pausedAt = now
        s.nextAt = now
        var asked = false
        (a, act) = SchedulePolicy.step(s, now: now.addingTimeInterval(60), zone: sydney) { asked = true; return .idle }
        XCTAssertEqual(act, .none)
        XCTAssertFalse(asked)
    }

    func testTheLookIsTheScreenRule() throws {
        let dir = ClaudeScreenSignalsTests.fixtures
        func judge(_ f: String, statusIdle: Bool = false) throws -> SchedulePolicy.Look {
            HostCore.scheduleJudge(text: try String(contentsOf: dir.appendingPathComponent(f + ".txt"), encoding: .utf8), cursorY: nil, statusIdle: statusIdle)
        }
        XCTAssertEqual(try judge("idle-bypass"), .idle)
        XCTAssertEqual(try judge("done-idle"), .idle)
        XCTAssertEqual(try judge("working"), .busy("it is working"))
        XCTAssertEqual(try judge("working", statusIdle: true), .busy("it is working"), "the screen, never a status, says a Claude agent is idle")
        XCTAssertEqual(try judge("unsent-input"), .busy("its prompt holds text"))
        if case .idle = try judge("trust") { XCTFail("a question is never idle") }
        if case .idle = try judge("bypass-question") { XCTFail("a question is never idle") }
        // 791 (S-F1): Claude's suggestion after a reply (dim, or grey) is an empty box; the same words typed are not.
        let text = try String(contentsOf: dir.appendingPathComponent("suggestion-dim.txt"), encoding: .utf8)
        for g in ["suggestion-dim", "suggestion-grey"] {
            XCTAssertEqual(HostCore.scheduleJudge(text: text, cursorY: nil, statusIdle: false, grid: try ClaudeScreenSignalsTests.grid(g)), .idle, g)
        }
        XCTAssertEqual(HostCore.scheduleJudge(text: text, cursorY: nil, statusIdle: false, grid: try ClaudeScreenSignalsTests.grid("draft-typed")),
                       .busy("its prompt holds text"))
        XCTAssertEqual(HostCore.scheduleJudge(text: text, cursorY: nil, statusIdle: false), .busy("its prompt holds text"), "no cells: the text alone")
        // Another program: its status, and nothing unsent on its cursor's line.
        XCTAssertEqual(HostCore.scheduleJudge(text: "$ ", cursorY: 0, statusIdle: true), .idle)
        XCTAssertEqual(HostCore.scheduleJudge(text: "$ half typed", cursorY: 0, statusIdle: true), .busy("its prompt holds text"))
        XCTAssertEqual(HostCore.scheduleJudge(text: "$ ", cursorY: 0, statusIdle: false), .busy("it is not idle"))
    }

    func testWordsAndTheStoresFile() throws {
        XCTAssertEqual(SchedulePolicy.period(900), "15m")
        XCTAssertEqual(SchedulePolicy.period(7200), "2h")
        XCTAssertEqual(SchedulePolicy.period(86400), "1d")
        XCTAssertNil(SchedulePolicy.nameRefusal("review-loop"))
        XCTAssertNotNil(SchedulePolicy.nameRefusal("Review Loop"))
        var s = sched(at: ":04,:34", quiet: "20:00-06:00")
        s.zone = nil
        let row = SchedulePolicy.row(s, mac: sydney)
        XCTAssertEqual(row.zone, "Australia/Sydney")
        XCTAssertTrue(row.zoneIsMac)
        XCTAssertTrue(SchedulePolicy.line(row, mac: sydney).contains("Australia/Sydney (this Mac's)"), SchedulePolicy.line(row))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("doz-sched-\(getpid())-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DozableStore(root: dir)
        var f = ScheduleFile()
        f.schedules["loop"] = s
        try ScheduleStore.write(store, f)
        XCTAssertEqual(ScheduleStore.read(store), f)
        var st = stat()
        XCTAssertEqual(stat(ScheduleStore.url(store).path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
    }
}

/// 791f: the daemon's part in process (a fake port records what is typed): added through the socket's request, typed when
/// due and idle, an edited prompt file used at the next send (T7), held by the store so a new daemon carries it on (T4),
/// the agent stopped (T5), a workspace's delete removes its schedules, the plan's step.
final class ScheduleHostTests: XCTestCase {
    var dir = ""

    override func setUpWithError() throws {
        dir = "/tmp/doz-sched-\(getpid())-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    final class Port: SchedulePort, @unchecked Sendable {
        private let lock = NSLock()
        private var _typed: [String] = []
        var state: SchedulePolicy.Look = .idle
        var typed: [String] { lock.withLock { _typed } }
        func look(_ place: AgentPlace) async -> SchedulePolicy.Look { lock.withLock { state } }
        func type(_ place: AgentPlace, _ text: String) async -> Bool { lock.withLock { _typed.append(text) }; return true }
    }

    var store: DozableStore { DozableStore(root: URL(fileURLWithPath: dir + "/store")) }

    func host(_ port: Port) async throws -> HostCore {
        if !FileManager.default.fileExists(atPath: dir + "/store/workspaces") {
            try FileManager.default.createDirectory(atPath: dir + "/store", withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var rec = WorkspaceRecord(name: "team", createdAt: Date(), brief: WorkspaceBrief(sha256: "", bytes: 0, updatedAt: Date()), folders: [])
            rec.agents = [WorkspaceAgent(name: "lead", role: "manager", place: .macSession("team-lead"), startedAt: Date(), bot: "lead")]
            try WorkspaceStore(store: store).create(rec, brief: Data("Run the loop\n".utf8), log: [WorkspaceLogEntry(action: "created")])
        }
        let c = HostCore(store: store, readOnly: false, version: "test")
        await c.setSchedulePort(port)
        return c
    }

    func stopLead(_ at: Date?) throws {
        let ws = WorkspaceStore(store: store)
        var r = try XCTUnwrap(try ws.read("team"))
        r.agents[0].stoppedAt = at
        try ws.write(r)
    }

    func send(_ c: HostCore, _ op: HostOp, _ q: ScheduleSpec) async -> HostMessage {
        var r = HostRequest(op)
        r.schedule = q
        return await c.handle(r)
    }

    func spec(_ f: String? = nil) -> ScheduleSpec {
        var q = ScheduleSpec(name: "loop")
        q.workspace = "team"; q.to = "lead"; q.every = 900; q.zone = "Australia/Sydney"
        if let f { q.promptFile = f } else { q.prompt = "review the loop" }
        return q
    }

    func testAddedTypedWhenDueEditedAndCarriedOnByANewDaemon() async throws {
        let port = Port()
        let prompt = dir + "/prompt.md"
        try "first text\n".write(toFile: prompt, atomically: true, encoding: .utf8)
        let c = try await host(port)
        let m = await send(c, .scheduleAdd, spec(prompt))
        XCTAssertNil(m.error, m.error?.message ?? "")
        let row = try XCTUnwrap(try XCTUnwrap(m.result).decode(ScheduleDone.self).schedule)
        XCTAssertEqual(row.zone, "Australia/Sydney")
        let next = try XCTUnwrap(row.next)
        // Not before its time; at it, typed (idle).
        await c.scheduleTick(now: next.addingTimeInterval(-5))
        XCTAssertEqual(port.typed, [])
        await c.scheduleTick(now: next.addingTimeInterval(1))
        XCTAssertEqual(port.typed, ["first text"])
        // T7: the file edited — the next send uses it, nothing restarted.
        try "second text\n".write(toFile: prompt, atomically: true, encoding: .utf8)
        await c.scheduleTick(now: next.addingTimeInterval(901))
        XCTAssertEqual(port.typed, ["first text", "second text"])
        // …and `schedule edit --prompt`.
        var e = ScheduleSpec(name: "loop")
        e.prompt = "third text"
        let em = await send(c, .scheduleEdit, e)
        XCTAssertNil(em.error, em.error?.message ?? "")
        // T4: a new daemon on the same store carries it on (the record is the store's, not a session's).
        let c2 = try await host(port)
        await c2.scheduleTick(now: next.addingTimeInterval(1801))
        XCTAssertEqual(port.typed.last, "third text")
        // T5: its agent stopped — skipped and said, never queued.
        try stopLead(Date())
        await c2.scheduleTick(now: next.addingTimeInterval(2701))
        let after = try XCTUnwrap(ScheduleStore.read(store).schedules["loop"])
        XCTAssertEqual(after.lastOutcome, "agent-down")
        XCTAssertEqual(after.lastNote, "lead is stopped — skipped, not queued")
        XCTAssertEqual(port.typed.count, 3)
        let log = try WorkspaceStore(store: store).log("team").map(\.action)
        XCTAssertTrue(log.contains("schedule-added") && log.contains("schedule-delivered") && log.contains("schedule-agent-down"), "\(log)")
        // Back: nothing catches up until its next time.
        try stopLead(nil)
        await c2.scheduleTick(now: next.addingTimeInterval(2760))
        XCTAssertEqual(port.typed.count, 3)
        // Busy at its time, then run-now while it still works: one waits; idle: typed once.
        port.state = .busy("it is working")
        await c2.scheduleTick(now: next.addingTimeInterval(3601))
        let rn = await send(c2, .scheduleRunNow, ScheduleSpec(name: "loop"))
        XCTAssertEqual(try XCTUnwrap(rn.result).decode(ScheduleDone.self).schedule?.state, "waiting")
        port.state = .idle
        await c2.scheduleTick(now: next.addingTimeInterval(3700))
        XCTAssertEqual(port.typed.count, 4)
        XCTAssertEqual(ScheduleStore.read(store).schedules["loop"]?.lastOutcome, "collapsed")
        // Paused: nothing; resumed: from now.
        _ = await send(c2, .schedulePause, ScheduleSpec(name: "loop"))
        await c2.scheduleTick(now: next.addingTimeInterval(4501))
        XCTAssertEqual(port.typed.count, 4)
        let list = await send(c2, .scheduleList, ScheduleSpec(name: ""))
        XCTAssertEqual(try XCTUnwrap(list.result).decode(ScheduleList.self).schedules.first?.state, "paused")
        _ = await send(c2, .scheduleResume, ScheduleSpec(name: "loop"))
        // A workspace's delete removes its schedules.
        await c2.schedulesAfterLifecycle("team", .delete)
        XCTAssertNil(ScheduleStore.read(store).schedules["loop"])
    }

    func testWhatAnAddRefuses() async throws {
        let c = try await host(Port())
        func refused(_ q: ScheduleSpec) async -> String? { await send(c, .scheduleAdd, q).error?.message }
        var q = spec(); q.to = "nobody"
        let m1 = await refused(q)
        XCTAssertTrue(m1?.contains("no agent nobody in the workspace team") == true, m1 ?? "nil")
        q = spec(); q.every = 10
        let m2 = await refused(q)
        XCTAssertTrue(m2?.contains("too often") == true, m2 ?? "nil")
        q = spec(); q.every = nil; q.at = "9am"
        let m3 = await refused(q)
        XCTAssertTrue(m3?.contains("--at 9am") == true, m3 ?? "nil")
        q = spec(); q.quiet = "20-06"
        let m5 = await refused(q)
        XCTAssertNotNil(m5)
        q = spec(); q.zone = "Mars/Olympus"
        let m6 = await refused(q)
        XCTAssertNotNil(m6)
        q = spec(dir + "/missing.md")
        let m4 = await refused(q)
        XCTAssertTrue(m4?.contains("no such file") == true, m4 ?? "nil")
        q = spec(); q.workspace = "none"
        let m7 = await refused(q)
        XCTAssertNotNil(m7)
        let ok = await send(c, .scheduleAdd, spec())
        XCTAssertNil(ok.error)
        let again = await refused(spec())
        XCTAssertNotNil(again, "one name, one schedule")
        XCTAssertTrue(ScheduleStore.read(store).schedules.count == 1)
    }

    func testASpaceFilesScheduleIsPlannedAsAStep() {
        var q = ScheduleSpec(name: "review")
        q.to = "lead"; q.at = ":04,:19,:34,:49"; q.quiet = "20:00-06:00"; q.zone = "Australia/Sydney"
        XCTAssertEqual(SchedulePolicy.planText(q),
                       "send the schedule review to lead at :04,:19,:34,:49, quiet 20:00–06:00 Australia/Sydney; typed only when it is idle")
        q.zone = nil
        XCTAssertTrue(SchedulePolicy.planText(q, macZone: TimeZone(identifier: "Europe/London")!).contains("Europe/London (this Mac's)"))
    }
}
