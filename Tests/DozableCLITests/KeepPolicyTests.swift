import XCTest
@testable import DozableHost
import DozableKit

/// 790a: the keep policy — on death only, the backoff and its reset, the cap, your end and your restart.
final class KeepPolicyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// One exit and the keeper's restart after its delay; answers the decision.
    func die(_ k: inout MacKeep, pid: Int, at t: Date, code: Int32? = 137) -> KeepPolicy.Decision {
        let (after, d) = KeepPolicy.onExit(k, pid: pid, code: code, now: t)
        k = after
        if case .restart(let delay) = d { k = KeepPolicy.restarted(k, now: t.addingTimeInterval(delay)) }
        return d
    }

    func testTheScheduleIsTwoTenSixtyThenThreeHundred() {
        var k = MacKeep(since: t0).startedNow(t0)
        var t = t0
        var delays: [TimeInterval] = []
        for pid in 1...5 {
            t = t.addingTimeInterval(6)
            guard case .restart(let d) = die(&k, pid: pid, at: t) else { return XCTFail("restart \(pid)") }
            delays.append(d)
            t = t.addingTimeInterval(d)
        }
        XCTAssertEqual(delays, [2, 10, 60, 300, 300])
        XCTAssertEqual(k.total, 5)
        XCTAssertEqual(k.lastExit, 137)
        XCTAssertEqual(k.lastRestartBy, "keeper")
    }

    func testTheSixthQuickDeathStopsItAndSaysHowManyRestarts() {
        var k = MacKeep(since: t0).startedNow(t0)
        var t = t0
        for pid in 1...5 {
            t = t.addingTimeInterval(6)
            if case .restart(let d) = die(&k, pid: pid, at: t) { t = t.addingTimeInterval(d) } else { XCTFail("restart \(pid)") }
        }
        let d = die(&k, pid: 6, at: t.addingTimeInterval(6))
        guard case .stop(let why) = d else { return XCTFail("the sixth death stops it: \(d)") }
        XCTAssertTrue(why.hasPrefix("stopped restarting after 5 restarts in "), why)
        XCTAssertEqual(k.state, "stopped-restarting")
        XCTAssertFalse(k.active, "a stopped one keeps the daemon up no more")
        // A seventh exit report changes nothing.
        XCTAssertEqual(die(&k, pid: 7, at: t.addingTimeInterval(2)), KeepPolicy.Decision.none)
    }

    func testALongRunResetsTheBackoffAndTheCount() {
        var k = MacKeep(since: t0).startedNow(t0)
        var t = t0
        for pid in 1...4 {
            t = t.addingTimeInterval(6)
            if case .restart(let d) = die(&k, pid: pid, at: t) { t = t.addingTimeInterval(d) }
        }
        // It ran 11 minutes this time: the next delay is the first again, and the streak starts over.
        t = t.addingTimeInterval(660)
        XCTAssertEqual(die(&k, pid: 10, at: t), .restart(after: 2))
        XCTAssertEqual(k.restarts?.count, 1)
        XCTAssertEqual(k.total, 5, "the total counts every restart")
    }

    func testExitZeroRestartsToo() {
        let k = MacKeep(since: t0)
        XCTAssertEqual(KeepPolicy.onExit(k, pid: 1, code: 0, now: t0).1, .restart(after: 2), "/exit restarts it")
    }

    /// 791d-fix (G1): `restart: on-failure` leaves an exit 0 (`/exit`) ended; a failure restarts it; `always` restarts any.
    func testOnFailureLeavesExitZeroEndedAndAlwaysDoesNot() {
        var f = MacKeep(since: t0).startedNow(t0)
        f.restart = "on-failure"
        let t = t0.addingTimeInterval(700)
        let (after, d) = KeepPolicy.onExit(f, pid: 1, code: 0, now: t)
        XCTAssertEqual(d, .none)
        XCTAssertEqual(after.exitedCleanly, t)
        XCTAssertEqual(after.state, "exited")
        XCTAssertFalse(after.active, "an ended on-failure agent keeps nothing up")
        XCTAssertTrue(MacKeepRow(after).words().contains("restarted only when it fails"))
        XCTAssertEqual(KeepPolicy.startedByPerson(after, now: t).exitedCleanly, nil, "your start runs it again")
        guard case .restart = KeepPolicy.onExit(f, pid: 1, code: 1, now: t).1 else { return XCTFail("a failure restarts it") }
        guard case .restart = KeepPolicy.onExit(f, pid: 1, code: nil, now: t).1 else { return XCTFail("a holder gone is a failure") }
        var a = MacKeep(since: t0).startedNow(t0)
        a.restart = "always"
        guard case .restart = KeepPolicy.onExit(a, pid: 1, code: 0, now: t).1 else { return XCTFail("always restarts exit 0") }
    }

    func testOneExitIsHandledOnce() {
        let k = MacKeep(since: t0)
        let (after, d) = KeepPolicy.onExit(k, pid: 42, code: 1, now: t0)
        XCTAssertEqual(d, .restart(after: 2))
        XCTAssertEqual(KeepPolicy.onExit(after, pid: 42, code: 1, now: t0).1, .none, "the watcher and the backstop never count one exit twice")
    }

    func testEndedByYouIsNeverRestarted() {
        var k = KeepPolicy.endedByYou(MacKeep(since: t0), now: t0)
        XCTAssertEqual(k.state, "ended-by-you")
        XCTAssertEqual(KeepPolicy.onExit(k, pid: 1, code: 0, now: t0).1, .none)
        XCTAssertFalse(k.active)
        // Your start clears it.
        k = KeepPolicy.startedByPerson(k, now: t0)
        XCTAssertTrue(k.active)
        XCTAssertEqual(KeepPolicy.onExit(k, pid: 2, code: 0, now: t0).1, .restart(after: 2))
    }

    func testAPersonsRestartIsNotCountedAndClearsStopped() {
        var k = MacKeep(since: t0).startedNow(t0)
        var t = t0
        for pid in 1...6 {
            t = t.addingTimeInterval(1)
            if case .restart(let d) = die(&k, pid: pid, at: t) { t = t.addingTimeInterval(d) }
        }
        XCTAssertEqual(k.state, "stopped-restarting")
        let total = k.total
        k = KeepPolicy.startedByPerson(k, now: t)
        XCTAssertEqual(k.state, "kept")
        XCTAssertEqual(k.total, total, "your restart is not one of the keeper's")
        XCTAssertEqual(k.restarts, [])
        XCTAssertEqual(KeepPolicy.onExit(k, pid: 99, code: 137, now: t.addingTimeInterval(5)).1, .restart(after: 2))
    }

    func testASilentAgentIsNeverTouched() {
        // Silence is not an input of the policy: there is no decision without an exit. The record of a quiet agent has no
        // restart due and is active — only an exit makes one.
        let k = MacKeep(since: t0).startedNow(t0)
        XCTAssertNil(k.nextAt)
        XCTAssertEqual(k.state, "kept")
    }

    func testTheTestScheduleIsOnlyForAGuardedRun() {
        XCTAssertEqual(KeepPolicy.schedule(["DOZ_TEST_REAL_MAC": "1", "DOZ_TEST_KEEP_BACKOFF": "0.2,0.4"]), KeepPolicy.backoff, "unguarded: the real schedule")
        XCTAssertEqual(KeepPolicy.schedule(["DOZ_TEST_GUARD": "1", "DOZ_TEST_KEEP_BACKOFF": "0.2,0.4,0.6,0.8"]), [0.2, 0.4, 0.6, 0.8])
    }

    func testTheWords() {
        var k = MacKeep(since: t0)
        k.total = 2
        k.lastExit = 137
        k.lastRestartAt = t0
        let w = MacKeepRow(k).words(now: t0)
        XCTAssertTrue(w.hasPrefix("kept · restarted 2× (last ") && w.hasSuffix(", after exit 137)"), w)
        k.nextAt = t0.addingTimeInterval(10)
        XCTAssertTrue(MacKeepRow(k).words(now: t0).hasPrefix("kept · restarting in 10 s"))
    }

    func testTheKeptCountIsOneStoresOwnRecords() {
        var a = MacSessionRecords()
        var r = MacSessionRecord(argv: ["claude"], workdir: "/tmp", environmentKeys: nil, openedAt: t0)
        r.keep = MacKeep(since: t0)
        a.sessions["admin"] = r
        var stopped = r
        stopped.keep?.stoppedAt = t0
        a.sessions["gone"] = stopped
        var b = MacSessionRecords()
        b.sessions["other"] = r
        XCTAssertEqual(MacSessions.keptCount(a), 1, "a stopped one does not count")
        XCTAssertEqual(MacSessions.keptCount(b), 1)
        // Read from two stores' own files: each counts its own only.
        let fm = FileManager.default
        let s1 = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("keep-a-\(getpid())")
        let s2 = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("keep-b-\(getpid())")
        defer { try? fm.removeItem(at: s1); try? fm.removeItem(at: s2) }
        for (root, recs) in [(s1, a), (s2, MacSessionRecords())] {
            try? fm.createDirectory(at: root.appendingPathComponent("mac-sessions"), withIntermediateDirectories: true)
            try? HostWire.encoder.encode(recs).write(to: root.appendingPathComponent("mac-sessions/sessions.json"))
        }
        XCTAssertEqual(MacSessions.keptCount(store: DozableStore(root: s1)), 1)
        XCTAssertEqual(MacSessions.keptCount(store: DozableStore(root: s2)), 0, "another store's kept agents never count here")
    }

    // MARK: 790a-fix

    /// F2: the same non-zero exit twice, each within 5 s of its start — it can't start: stopped at once, with its last line.
    func testACommandThatCannotStartStopsAtOnce() {
        var k = MacKeep(since: t0).startedNow(t0)
        var (after, d) = KeepPolicy.onExit(k, pid: 1, code: 127, now: t0.addingTimeInterval(1), lastLine: "zsh: command not found: claud")
        guard case .restart(let delay) = d else { return XCTFail("the first quick exit restarts") }
        k = KeepPolicy.restarted(after, now: t0.addingTimeInterval(1 + delay))
        (after, d) = KeepPolicy.onExit(k, pid: 2, code: 127, now: t0.addingTimeInterval(1 + delay + 0.5), lastLine: "zsh: command not found: claud")
        guard case .stop(let why) = d else { return XCTFail("the second stops it: \(d)") }
        XCTAssertTrue(why.hasPrefix("stopped: it can't start (exit 127 twice"), why)
        XCTAssertTrue(why.contains("its last line: zsh: command not found: claud"), why)
        XCTAssertEqual(after.lastLine, "zsh: command not found: claud")
        XCTAssertEqual(after.state, "stopped-restarting")
    }

    func testDifferentCodesOrASlowExitAreNotCantStart() {
        var k = MacKeep(since: t0).startedNow(t0)
        _ = die(&k, pid: 1, at: t0.addingTimeInterval(1), code: 3)
        let up = k.upSince!
        let (_, d) = KeepPolicy.onExit(k, pid: 2, code: 4, now: up.addingTimeInterval(1))
        if case .stop = d { XCTFail("another code is another failure") }
        var k2 = MacKeep(since: t0).startedNow(t0)
        _ = die(&k2, pid: 1, at: t0.addingTimeInterval(1), code: 3)
        let (_, d2) = KeepPolicy.onExit(k2, pid: 2, code: 3, now: k2.upSince!.addingTimeInterval(30))
        if case .stop = d2 { XCTFail("a run of 30 s started") }
        var k3 = MacKeep(since: t0).startedNow(t0)
        _ = die(&k3, pid: 1, at: t0.addingTimeInterval(1), code: 0)
        let (_, d3) = KeepPolicy.onExit(k3, pid: 2, code: 0, now: k3.upSince!.addingTimeInterval(1))
        if case .stop = d3 { XCTFail("exit 0 (/exit) is never can't-start") }
    }

    /// F3: a running program never shows "restarting".
    func testTheRowOfARunningProgramIsNeverRestarting() {
        var k = MacKeep(since: t0)
        k.nextAt = t0
        var row = SessionRow(SessionInfo(name: "kp", command: "x"))
        row.ended = false
        MacSessions.fill(&row, MacSessionRecord(argv: ["x"], workdir: "/tmp", openedAt: t0, keep: k))
        XCTAssertEqual(row.keep?.state, "kept")
        XCTAssertNil(row.keep?.nextAt)
    }

    /// K-LOGIN (0.60.9): five reboots of a never-failing agent took it to "restarted 7×, restarting in 252 s". A start at login
    /// (or after a daemon's replacement) ends the streak: the next death is the first of a new one, no backoff carried over.
    func testALoginStartResetsTheStreakAndCarriesNoBackoff() {
        var k = MacKeep(since: t0)
        k.upSince = t0
        for i in 0..<4 {
            let at = t0.addingTimeInterval(Double(i) * 30)
            k = KeepPolicy.onExit(k, pid: 100 + i, code: 1, now: at).0
            k = KeepPolicy.restarted(k, now: at)
        }
        XCTAssertEqual(k.restarts?.count, 4)
        k.nextAt = t0.addingTimeInterval(9999)
        k.quickExit = 1
        for n in 0..<7 { k = KeepPolicy.resumedAtLogin(k, now: t0.addingTimeInterval(200 + Double(n))) }
        XCTAssertEqual(k.restarts ?? [], [], "login starts count toward nothing")
        XCTAssertNil(k.nextAt, "no backoff carried across a reboot")
        XCTAssertNil(k.quickExit)
        XCTAssertEqual(k.lastRestartBy, "login")
        XCTAssertEqual(KeepPolicy.resumedAtLogin(k, now: t0, by: "daemon").lastRestartBy, "daemon")
        // The next death of a program this daemon ran is the first of a new streak: the first backoff step, never the cap.
        let (_, d) = KeepPolicy.onExit(k, pid: 999, code: 1, now: t0.addingTimeInterval(300))
        XCTAssertEqual(d, .restart(after: 2))
    }

    /// 792 (K-F1): an agent that ends in the system's shutdown (exit 143 while the daemon stops) is not counted as a crash:
    /// no restart scheduled, nothing toward the streak or the cap, and it waits for the next daemon from your login.
    func testADeathDuringTheSystemsShutdownIsNotACrash() {
        XCTAssertEqual(KeepPolicy.sigtermExit, 143)
        XCTAssertTrue(KeepPolicy.diedInShutdown(code: 137, stopping: true, stoppingAfterGrace: true), "the daemon stopping: any exit")
        XCTAssertTrue(KeepPolicy.diedInShutdown(code: 143, stopping: false, stoppingAfterGrace: true), "SIGTERM, then the daemon's stop")
        XCTAssertFalse(KeepPolicy.diedInShutdown(code: 143, stopping: false, stoppingAfterGrace: false), "a SIGTERM alone is a death")
        XCTAssertFalse(KeepPolicy.diedInShutdown(code: 1, stopping: false, stoppingAfterGrace: true), "only a SIGTERM waits for the stop")
        var k = MacKeep(since: t0).startedNow(t0)
        for pid in 1...4 { _ = die(&k, pid: pid, at: t0.addingTimeInterval(Double(pid) * 6)) }
        let streak = k.restarts, total = k.total
        let after = KeepPolicy.endedInShutdown(k, pid: 50, code: 143, now: t0.addingTimeInterval(60))
        XCTAssertEqual(after.restarts, streak, "nothing counted toward the streak")
        XCTAssertEqual(after.total, total, "nor the total")
        XCTAssertNil(after.nextAt, "no restart scheduled")
        XCTAssertEqual(after.waiting, "login", "the next daemon from your login starts it")
        XCTAssertEqual(after.handledPid, 50)
        XCTAssertEqual(after.lastExit, 143)
        // The same exit reported again (the backstop tick) is handled.
        XCTAssertEqual(KeepPolicy.onExit(after, pid: 50, code: 143, now: t0.addingTimeInterval(61)).1, .none)
        XCTAssertEqual(KeepPolicy.shutdownGrace(["DOZ_TEST_GUARD": "1", "DOZ_TEST_KEEP_SHUTDOWN_GRACE": "0.1"]), 0.1)
        XCTAssertEqual(KeepPolicy.shutdownGrace([:]), 3)
    }

    /// 816: a terminal attached to a kept session whose program exited stays attached through a restart due soon, and ends
    /// with words that say when or why not otherwise; a session not kept, or ended by you, ends as before.
    func testAnAttachedTerminalFollowsASoonKeptRestart() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let k = MacKeep(since: t0).startedNow(t0)
        XCTAssertEqual(KeptViewer.look(nil, endedPid: 50, now: t0, session: "s"), .leave(nil), "not kept")
        XCTAssertEqual(KeptViewer.look(k, endedPid: 50, now: t0, session: "s"), .undecided, "the keeper has not decided this exit")
        let (after, d) = KeepPolicy.onExit(k, pid: 50, code: 0, now: t0)
        XCTAssertEqual(d, .restart(after: 2))
        XCTAssertEqual(KeptViewer.look(after, endedPid: 50, now: t0, session: "s"), .follow(after: 2), "the first restart: followed")
        var underWay = after
        underWay.nextAt = nil
        XCTAssertEqual(KeptViewer.look(underWay, endedPid: 50, now: t0, session: "s"), .follow(after: 0), "a restart under way")
        var later = after
        later.nextAt = t0.addingTimeInterval(60)
        guard case .leave(let w?) = KeptViewer.look(later, endedPid: 50, now: t0, session: "s") else { return XCTFail("a 1 min wait ends the terminal") }
        XCTAssertTrue(w.contains("restarts in 1 min") && w.contains("attach @mac s"), w)
        XCTAssertEqual(KeptViewer.look(KeepPolicy.endedByYou(after, now: t0), endedPid: 50, now: t0, session: "s"), .leave(nil), "ended by you")
        var stopped = after
        stopped.stoppedAt = t0
        stopped.stoppedWhy = "stopped restarting after 5 restarts in 3 min"
        guard case .leave(let s?) = KeptViewer.look(stopped, endedPid: 50, now: t0, session: "s") else { return XCTFail("stopped") }
        XCTAssertTrue(s.contains("stopped restarting after 5") && s.contains("sessions restart @mac s"), s)
        var waiting = after
        waiting.waiting = "consent"
        waiting.waitingWhy = "restarting it needs your consent"
        guard case .leave(let c?) = KeptViewer.look(waiting, endedPid: 50, now: t0, session: "s") else { return XCTFail("waiting") }
        XCTAssertTrue(c.contains("needs your consent"), c)
        XCTAssertEqual(KeptViewer.look(after, endedPid: 51, now: t0, session: "s"), .undecided, "another program's exit was decided, not this one")
    }
}
