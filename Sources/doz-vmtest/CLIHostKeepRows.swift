import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host`, 790a — kept sessions on this Mac (`--keep`), harmless programs only, this suite's scratch store,
// the test schedule (DOZ_TEST_KEEP_BACKOFF=0.2,0.4,0.6,0.8; guarded runs only):
//
//  KR1. --keep with -e is refused (nothing opened); --keep for a sandbox is refused
//  KR2. run @mac --keep: kept (sessions @mac --json keep.state kept; the text says "kept")
//  KR3. kill -9 of its program: back within 5 s, a new pid; total 1, last exit 137 (the text: restarted 1×)
//  KR4. its program exits 0 by itself (what /exit does): restarted
//  KR4b. 816: a terminal attached to it stays attached through that restart — told, then the new program; never "has ended"
//  KR5. sessions end: not restarted ("it stays kept"), ended-by-you; restart clears it
//  KR6. it dies at once every time: six deaths → stopped restarting (--json, the text), "after 5 restarts"; restart clears it
//  KR7. a second store beside this one: its kept session is restarted by its own daemon only — this store's record untouched,
//       and each daemon counts its own (daemon status --json keepers)
//  KR8. DOZ_DAEMON_IDLE=0.05 (3 s) with a kept session: the daemon is still up after 10 s; unkeep → it exits by itself
//  KR9. unkeep, then kill: not restarted
//  KR10. 790b: what a restart loses — the turn in progress (it reported working), a kept agent's child program and the port
//        it listens on, named in the restart's notice; a loose agent's restart is in this Mac's Needs you (daemon status)
//  KR11. 790a-fix (F2): a command that can't start — the same non-zero exit twice, at once — stops at once: "it can't start",
//        its last line kept and said; never the 11 minutes of the cap
//  KR13. 790c (F7): this Mac's Needs you holds only what still holds — an agent unkept and ended leaves none; an
//        informational one is dismissed (`daemon dismiss ID`); one that needs you is not dismissible
//  KR8 is also A10: kept → unkeep and end → the daemon exits after its timeout (chat off)
//  KR12. 791m: keeping is consenting — a kept No-fence agent that bypasses its permissions, killed, IS restarted; kept by
//        whom; trust.agents_act_as_you off refuses an agent acting as you; the old consent command is the keep's alias;
//        Done for you lists it, high impact, and its undo unkeeps it
func cliHostKeepRows(_ t: CLIHarness, root: URL, work: URL, binary: String, started: (String) -> Void) {
    print("cli: kept sessions on this Mac (--keep)")
    func rows(_ h: CLIHarness = t) -> [SessionRow] { h.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String, _ h: CLIHarness = t) -> SessionRow? { rows(h).first { $0.name == s } }
    func run(_ s: String, _ argv: [String], _ h: CLIHarness = t, extra: [String] = []) -> CLIRun {
        let r = h.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", s, "--folder", work.path] + extra + ["--"] + argv, timeout: 60)
        if r.code == 0 { started(s) }
        return r
    }
    func restartPid(_ s: String, from old: Int?, within seconds: Double = 6, _ h: CLIHarness = t) -> SessionRow? {
        var got: SessionRow?
        _ = h.waitFor(seconds) {
            guard let x = row(s, h), !x.ended, let p = x.pid, p != old else { return false }
            got = x
            return true
        }
        return got
    }
    // NR1–NR6 (818): the not-running panel, with the daemon's own schedule (the first restart after 2 s).
    cliHostNotRunningRows(t, work: work, started: started)
    // The daemon again with the test schedule.
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    t.env["DOZ_TEST_KEEP_BACKOFF"] = "0.2,0.4,0.6,0.8"
    t.env["DOZ_COMMAND_NAME"] = "doz-kr"                                // F4: hints name the invoked program
    defer { t.env["DOZ_COMMAND_NAME"] = nil }

    // KR1
    var r = t.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", "kpe", "--folder", work.path, "-e", "X=1", "--", "/bin/sleep", "600"], timeout: 30)
    check(r.code != 0 && r.err.contains("a kept session restarts without -e values") && row("kpe") == nil,
          "KR1 --keep with -e is refused, nothing opened (\(r.code) \(r.err.prefix(160)))")
    r = t.run(["run", "somebox", "--keep", "--", "true"], timeout: 30)
    check(r.code != 0 && r.err.contains("--keep is for doz run @mac"), "KR1 --keep for a sandbox is refused (\(r.code))")

    // KR2
    r = run("kp", ["/bin/sh", "-c", "echo kp-up; sleep 600"])
    check(r.code == 0 && r.err.contains("is kept running"), "KR2 run @mac --keep: started, and it says kept (\(r.code) \(r.err.prefix(200)))")
    check(t.waitFor(5) { row("kp")?.keep?.state == "kept" && row("kp")?.ended == false }, "KR2 sessions @mac --json: keep.state kept (\(row("kp")?.keep?.state ?? "none"))")
    check(t.run(["sessions", "@mac"]).out.contains("kept"), "KR2 sessions @mac: the text says kept")

    // KR3
    let pid0 = row("kp")?.pid
    if let p = pid0 { kill(pid_t(p), SIGKILL) }
    let back = restartPid("kp", from: pid0)
    check(back != nil, "KR3 kill -9 of its program: back within 5 s with a new pid (\(pid0 ?? -1) → \(back?.pid ?? -1))")
    check(t.waitFor(3) { row("kp")?.keep?.total == 1 } && row("kp")?.keep?.lastExit == 137,
          "KR3 …restart count 1, last exit 137 (\(row("kp")?.keep?.total ?? -1), \(row("kp")?.keep?.lastExit.map(String.init) ?? "none"))")
    check(t.run(["sessions", "@mac"]).out.contains("restarted 1×"), "KR3 …the text: restarted 1×")

    // KR4: an exit 0 by itself (what /exit does in Claude Code) restarts it too.
    let gate = work.appendingPathComponent("kx-exit")
    r = run("kx", ["/bin/sh", "-c", "while [ ! -e \(gate.path) ]; do sleep 0.2; done; rm -f \(gate.path); exit 0"])
    check(r.code == 0 && t.waitFor(5) { row("kx")?.pid != nil }, "KR4 a kept session that exits 0 when told")
    let kx0 = row("kx")?.pid
    FileManager.default.createFile(atPath: gate.path, contents: nil)
    let kxBack = restartPid("kx", from: kx0)
    check(kxBack != nil && row("kx")?.keep?.lastExit == 0, "KR4 …exit 0: restarted, a new pid (\(kx0 ?? -1) → \(kxBack?.pid ?? -1), last exit \(row("kx")?.keep?.lastExit.map(String.init) ?? "none"))")

    // KR4b (816): a terminal attached to a kept session stays attached through the keeper's restart (what Ctrl-C twice
    // or /exit does in Claude Code): it is told, and sees the new program; the doz attach does not end. Its own session
    // name: the suite's Claude rows leave a fake claude running as `ka` (a full run attached to that one).
    r = run("kr4b", ["/bin/sh", "-c", "echo kr4b-up-$$; read x; exit 0"])
    check(r.code == 0 && t.waitFor(5) { row("kr4b")?.pid != nil }, "KR4b a kept session to attach to")
    let ka0 = row("kr4b")?.pid
    do {
        let c = try PTYClient(t, ["attach", "@mac", "kr4b"])
        defer { c.close() }
        check(c.wait(10) { $0.text.contains("kr4b-up-") }, "KR4b attached (\(c.text.suffix(300).debugDescription))")
        usleep(800_000)
        c.type("q\r")
        // 818: `doz attach` on a terminal stays — the not-running panel (NR2 counts it down), or straight to the new program.
        check(c.wait(10) { $0.text.contains("Kept: restarting") || $0.text.components(separatedBy: "kr4b-up-").count >= 3 },
              "KR4b …its exit 0: the panel says it is kept and restarting (or the new program is already there)")
        let kaBack = restartPid("kr4b", from: ka0)
        check(kaBack != nil, "KR4b …restarted, a new pid (\(ka0 ?? -1) → \(kaBack?.pid ?? -1))")
        check(c.wait(15) { $0.text.components(separatedBy: "kr4b-up-").count >= 3 }, "KR4b …the same terminal shows the new program (kr4b-up- twice)")
        check(c.exited(within: 1) == nil && !c.text.contains("has ended"), "KR4b …and the attach never ended")
        c.type("\u{1D}\u{1D}")
        check(c.exited(within: 8) == 0, "KR4b …Ctrl-] twice detaches")
    } catch { check(false, "KR4b pty: \(error)") }
    t.run(["sessions", "unkeep", "@mac", "kr4b"], timeout: 30)
    t.run(["sessions", "end", "@mac", "kr4b", "--yes"], timeout: 30)

    // KR5
    r = t.run(["sessions", "end", "@mac", "kx", "--yes"], timeout: 30)
    check(r.code == 0 && r.out.contains("it stays kept"), "KR5 sessions end: it says it stays kept (\(r.out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)))")
    Thread.sleep(forTimeInterval: 3)
    check(row("kx")?.ended == true && row("kx")?.keep?.state == "ended-by-you", "KR5 …not restarted: ended, ended-by-you (\(row("kx")?.keep?.state ?? "none"))")
    r = t.run(["sessions", "restart", "@mac", "kx", "--yes", "-d"], timeout: 30)
    check(r.code == 0 && t.waitFor(5) { row("kx")?.ended == false && row("kx")?.keep?.state == "kept" }, "KR5 restart: running and kept again")

    // KR6: a program that dies at once, every time.
    // (More than 5 s a run: a quicker one is "can't start", KR11.)
    r = run("kd", ["/bin/sh", "-c", "sleep 5.5; exit 3"])
    check(r.code == 0 && r.out.contains("started"), "KR6 a kept session that dies at once (\(r.code) \(r.err.prefix(160)))")
    let stopped = t.waitFor(90) { row("kd")?.keep?.state == "stopped-restarting" }
    let kd = row("kd")?.keep
    check(stopped && kd?.total == 5 && kd?.stoppedWhy?.contains("after 5 restarts") == true,
          "KR6 six quick deaths: stopped restarting after 5 restarts (\(kd?.state ?? "none"), \(kd?.total ?? -1), \(kd?.stoppedWhy ?? "none"))")
    check(t.run(["sessions", "@mac"]).out.contains("stopped restarting"), "KR6 …the text says stopped restarting")
    Thread.sleep(forTimeInterval: 2)
    check(row("kd")?.ended == true && row("kd")?.keep?.total == 5, "KR6 …and it stays stopped")
    r = t.run(["sessions", "restart", "@mac", "kd", "--yes", "-d"], timeout: 30)
    check(t.waitFor(3) { row("kd")?.keep?.state != "stopped-restarting" }, "KR6 restart clears stopped restarting (\(row("kd")?.keep?.state ?? "none"))")
    t.run(["sessions", "unkeep", "@mac", "kd"], timeout: 30)
    t.run(["sessions", "end", "@mac", "kd", "--yes"], timeout: 30)

    // KR7: a second store, its own daemon and its own kept session — they never cross.
    let root2 = URL(fileURLWithPath: root.path + "2")
    try? FileManager.default.removeItem(at: root2)
    try? FileManager.default.createDirectory(at: root2, withIntermediateDirectories: true)
    let t2 = CLIHarness(binary: binary, store: root2)
    t2.env = t.env
    t2.env["DOZ_STORE"] = root2.path
    t2.env["XDG_CONFIG_HOME"] = root2.path + "-xdg"
    defer {
        t2.run(["sessions", "end", "@mac", "kq", "--yes"], timeout: 30)
        t2.run(["daemon", "stop"], timeout: 60)
        try? FileManager.default.removeItem(atPath: MacPlace.socketDirectory(store: DozableStore(root: root2)))
        try? FileManager.default.removeItem(at: root2)
        try? FileManager.default.removeItem(atPath: root2.path + "-xdg")
    }
    r = t2.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", "kq", "--folder", work.path, "--", "/bin/sleep", "600"], timeout: 60)
    check(r.code == 0 && t2.waitFor(5) { row("kq", t2)?.pid != nil }, "KR7 a second store's kept session kq (\(r.code) \(r.err.prefix(160)))")
    check(row("kq") == nil && row("kp", t2) == nil, "KR7 …neither store lists the other's sessions")
    let kpBefore = row("kp")?.keep
    let kq0 = row("kq", t2)?.pid
    if let p = kq0 { kill(pid_t(p), SIGKILL) }
    let kqBack = restartPid("kq", from: kq0, t2)
    check(kqBack != nil && t2.waitFor(4) { row("kq", t2)?.keep?.total == 1 }, "KR7 its own daemon restarted kq (\(kq0 ?? -1) → \(kqBack?.pid ?? -1))")
    check(row("kp")?.keep == kpBefore, "KR7 …this store's kp record is untouched")
    let st1 = t.json(["daemon", "status"], HostStatus.self), st2 = t2.json(["daemon", "status"], HostStatus.self)
    check(st1?.keepers == 2 && st2?.keepers == 1, "KR7 each daemon counts its own kept sessions (\(st1?.keepers ?? -1), \(st2?.keepers ?? -1))")

    // KR10 (790b): the restart's notice names what it lost — its child program with its listening port (from the keeper's
    // 15 s look), and anything scheduled inside its session.
    let port = 47000 + Int(getpid() % 900)
    func pkillChild() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", "nc -l 127.0.0.1 \(port)"]
        try? p.run(); p.waitUntilExit()
    }
    r = run("kl", ["/bin/sh", "-c", #"printf '\033]7501;?\033\\'; sleep 1; printf '\033]7501;state=working:app=fake\033\\'; "#
                   + "/usr/bin/nc -l 127.0.0.1 \(port) & exec /bin/sleep 600"])
    check(r.code == 0 && t.waitFor(5) { row("kl")?.pid != nil }, "KR10 a kept agent with a child listening on :\(port)")
    Thread.sleep(forTimeInterval: 19)                                    // the keeper's look (2 s, then every 15 s)
    let kl0 = row("kl")?.pid
    if let p = kl0 { kill(pid_t(p), SIGKILL) }
    let klBack = restartPid("kl", from: kl0)
    let daemonLog = (try? String(contentsOf: DozableStore(root: root).logFile, encoding: .utf8)) ?? ""
    let lostLine = daemonLog.split(separator: "\n").last { $0.contains("kept agent kl on this Mac ended") }.map(String.init) ?? ""
    check(klBack != nil && lostLine.contains("lost:") && lostLine.contains("nc :\(port)") && lostLine.contains("scheduled inside its session"),
          "KR10 the restart's notice names its child program and port (\(lostLine.suffix(200)))")
    check(lostLine.contains("the turn in progress"), "KR10 …and the turn in progress (it was working)")
    var ny: [FeedNeedsYou] = []
    _ = t.waitFor(6) {
        ny = t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []
        return ny.contains { $0.kind == "health.restarted" && $0.source == "this Mac · kl" }
    }
    check(ny.contains { $0.kind == "health.restarted" && $0.source == "this Mac · kl" && ($0.text ?? "").contains("nc :\(port)") },
          "KR10 a loose agent's restart and what it lost are in this Mac's Needs you (daemon status --json needsYou: \(ny.map(\.title)))")
    t.run(["sessions", "unkeep", "@mac", "kl"], timeout: 30)
    t.run(["sessions", "end", "@mac", "kl", "--yes"], timeout: 30)
    pkillChild()

    // KR11 (F2): a command that can't start.
    func why(_ s: String) {
        info("sessions @mac: " + t.run(["sessions", "@mac"]).out.split(separator: "\n").filter { $0.hasPrefix(s + " ") }.joined(separator: " | "))
        let log = (try? String(contentsOf: DozableStore(root: root).logFile, encoding: .utf8)) ?? ""
        for l in log.split(separator: "\n").filter({ $0.contains(" \(s) ") || $0.contains("session \(s)") }).suffix(8) { info(String(l.prefix(300))) }
    }
    r = run("kz", ["/bin/sh", "-c", "echo boom-cant-start; exit 7"])
    let cant = t.waitFor(15) { row("kz")?.keep?.state == "stopped-restarting" }
    let kz = row("kz")?.keep
    check(cant && kz?.stoppedWhy?.contains("it can't start (exit 7 twice") == true && kz?.lastLine?.contains("boom-cant-start") == true
            && (kz?.total ?? 9) <= 1,
          "KR11 can't start: stopped at once with its last line (\(kz?.stoppedWhy ?? "nil"), restarts \(kz?.total ?? -1))")
    if !cant { why("kz") }
    check((t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "health.stopped-restarting" && $0.source == "this Mac · kz" },
          "KR11 …and it is in this Mac's Needs you (a loose agent has no room)")
    t.run(["sessions", "unkeep", "@mac", "kz"], timeout: 30)
    t.run(["sessions", "end", "@mac", "kz", "--yes"], timeout: 30)

    // KR12 (791m): keeping is consenting — a kept No-fence agent that bypasses its permissions, killed, IS restarted; who
    // kept it is recorded; the switch off refuses an agent acting as you; the old consent command keeps it; Done for you.
    r = run("kw", ["/bin/sh", "-c", "exec /bin/sleep 600", "sh", "--dangerously-skip-permissions"])
    check(r.code == 0 && t.waitFor(5) { row("kw")?.pid != nil }, "KR12 a kept No-fence agent whose command bypasses its permissions")
    check(row("kw")?.keep?.keptBy?.hasPrefix("a Claude Code agent") == true,
          "KR12 …kept by a Claude Code agent for you (this harness runs with CLAUDECODE=1): \(row("kw")?.keep?.keptBy ?? "nil")")
    let kb0 = row("kw")?.pid
    if let p = kb0 { kill(pid_t(p), SIGKILL) }
    let kbBack = restartPid("kw", from: kb0, within: 10)
    check(kbBack != nil && row("kw")?.keep?.waiting == nil, "KR12 killed: restarted with no consent step (\(kb0 ?? -1) → \(kbBack?.pid ?? -1))")
    if kbBack == nil { why("kw") }
    check(!(t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "health.waiting-consent" }, "KR12 …nothing waits for consent")
    let dfy = t.json(["daemon", "done-for-you"], DoneForYouList.self)?.entries.first { $0.undoSession == "kw" }
    check(dfy?.highImpact == true && dfy?.act.contains("No fence, permissions bypassed") == true, "KR12 …in Done for you, high impact (\(dfy?.act ?? "nil"))")
    t.run(["sessions", "unkeep", "@mac", "kw"], timeout: 30)
    t.run(["config", "set", "trust.agents_act_as_you", "false"])
    r = t.run(["sessions", "keep", "@mac", "kw"], timeout: 30)
    check(r.code != 0 && r.err.contains("only you, an agent that runs as you, or a trusted agent (superadmin) may keep it"),
          "KR12 trust.agents_act_as_you off: an agent acting as you may not keep it, and is told who may (\(r.code) \(r.err.prefix(200)))")
    t.run(["config", "unset", "trust.agents_act_as_you"])
    r = t.run(["sessions", "consent", "@mac", "kw", "--start-at-login"], timeout: 30)
    check(r.code == 0 && r.out.contains("keeping is consenting") && row("kw")?.keep != nil,
          "KR12 the old consent command is an alias that keeps it, off a terminal (\(r.code) \(r.out.prefix(160)) \(r.err.prefix(160)))")
    if let id = t.json(["daemon", "done-for-you"], DoneForYouList.self)?.entries.first(where: { $0.undoSession == "kw" && $0.undoable })?.id {
        r = t.run(["daemon", "done-for-you", "--undo", id], timeout: 30)
        check(r.code == 0 && t.waitFor(5) { row("kw")?.keep == nil }, "KR12 Done for you: its undo unkeeps it (\(r.out.prefix(120)) \(r.err.prefix(120)))")
    } else {
        check(false, "KR12 Done for you lists the keep with an undo")
    }
    t.run(["sessions", "end", "@mac", "kw", "--yes"], timeout: 30)

    // KR13 (F7)
    func needsYou() -> [FeedNeedsYou] { t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? [] }
    check(!needsYou().contains { $0.source == "this Mac · kz" || $0.source == "this Mac · kw" || $0.source == "this Mac · kl" },
          "KR13 agents unkept and ended leave nothing in Needs you (\(needsYou().map(\.title)))")
    if let info = needsYou().first(where: { $0.dismissible == true && $0.source == "this Mac · kp" }), let id = info.id {
        let d = t.run(["daemon", "dismiss", id], timeout: 30)
        check(d.code == 0 && !needsYou().contains { $0.id == id }, "KR13 an informational notice dismissed (\(info.title))")
    } else {
        check(false, "KR13 kp's restart is an informational notice (\(needsYou().map { "\($0.title) \($0.dismissible ?? false)" }))")
    }
    r = run("ky", ["/bin/sh", "-c", "echo boom; exit 9"])
    _ = t.waitFor(15) { row("ky")?.keep?.state == "stopped-restarting" }
    if let n = needsYou().first(where: { $0.source == "this Mac · ky" && $0.kind == "health.stopped-restarting" }), let id = n.id {
        check(t.run(["daemon", "dismiss", id], timeout: 30).code != 0, "KR13 one that needs you is not dismissed: it clears with its cause")
    } else { check(false, "KR13 ky stopped restarting is in Needs you") }
    t.run(["sessions", "restart", "@mac", "ky", "--yes", "-d"], timeout: 30)
    check(t.waitFor(5) { !needsYou().contains { $0.source == "this Mac · ky" && $0.kind == "health.stopped-restarting" } },
          "KR13 …your restart clears it")
    t.run(["sessions", "unkeep", "@mac", "ky"], timeout: 30)
    t.run(["sessions", "end", "@mac", "ky", "--yes"], timeout: 30)
    check(!needsYou().contains { $0.source == "this Mac · ky" }, "KR13 …unkept and ended: nothing left of it")

    // KR8: a kept session keeps the daemon up past its idle timeout.
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    let idle = t.env["DOZ_DAEMON_IDLE"]
    t.env["DOZ_DAEMON_IDLE"] = "0.05"
    defer { t.env["DOZ_DAEMON_IDLE"] = idle }
    r = t.run(["daemon", "start"], timeout: 60)
    check(r.code == 0 && t.waitFor(10) { t.hostRunning }, "KR8 a daemon with a 3 s idle timeout")
    Thread.sleep(forTimeInterval: 10)
    check(t.hostRunning, "KR8 …still up after 10 s: kp and kx are kept")
    t.run(["sessions", "unkeep", "@mac", "kx"], timeout: 30)
    t.run(["sessions", "end", "@mac", "kx", "--yes"], timeout: 30)
    // KR9: unkeep, then kill — not restarted.
    r = t.run(["sessions", "unkeep", "@mac", "kp"], timeout: 30)
    check(r.code == 0 && row("kp")?.keep == nil, "KR9 unkeep: no longer kept (\(r.code) \(r.out.prefix(120)))")
    let kp1 = row("kp")?.pid
    if let p = kp1 { kill(pid_t(p), SIGKILL) }
    Thread.sleep(forTimeInterval: 3)
    check(row("kp")?.ended == true, "KR9 …killed: not restarted")
    check(t.waitFor(20) { !t.hostRunning }, "KR8 …with nothing kept, the daemon exits by its idle timeout")
    t.env["DOZ_TEST_KEEP_BACKOFF"] = nil
}

// NR1–NR6 (818): `doz attach` stays when the session's program is not running — the not-running panel, its keys, the next
// program in the same terminal; `doz run` and a client without a terminal (as an older client) end as before. Run with the
// daemon's own restart schedule (2 s first), before the KR rows put the test schedule in place.
//  NR1. not kept, it exits 0: the terminal stays, the panel says "exit 0" and offers r / k / d; r restarts it here
//  NR2. kept, it exits: the panel counts down from 2 s, then the new program in the same terminal
//  NR3. kept, e while its restart is pending: ended by you, not restarted; the panel says so; d detaches (0)
//  NR4. not kept, doz sessions end from another terminal: the panel says ended by you; d detaches with exit 0
//  NR5. a foreground doz run @mac on a terminal whose program exits 3 still exits 3
//  NR6. doz attach without a terminal on stdout (no stay — as an older client): the end with its code, as before
func cliHostNotRunningRows(_ t: CLIHarness, work: URL, started: (String) -> Void) {
    print("cli: a terminal stays attached while the program is not running (the not-running panel)")
    func row(_ s: String) -> SessionRow? { (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == s } }
    func open(_ s: String, keep: Bool, _ argv: [String]) -> Bool {
        let r = t.run(["run", "@mac", "-d", "--unfenced"] + (keep ? ["--keep"] : []) + ["--session", s, "--folder", work.path, "--"] + argv, timeout: 60)
        if r.code == 0 { started(s) }
        return r.code == 0 && t.waitFor(5) { row(s)?.pid != nil }
    }
    /// The distinct `TAG-<pid>` marks a terminal showed (one per program).
    func programs(_ c: PTYClient, _ tag: String) -> Set<String> {
        var out = Set<String>()
        let text = c.text
        var from = text.startIndex
        while let r = text.range(of: tag + "-", range: from..<text.endIndex) {
            let digits = text[r.upperBound...].prefix { $0.isNumber }
            if !digits.isEmpty { out.insert(String(digits)) }
            from = r.upperBound
        }
        return out
    }
    func cleanup(_ s: String) {
        t.run(["sessions", "unkeep", "@mac", s], timeout: 30)
        t.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30)
    }

    // NR1
    if open("nr1", keep: false, ["/bin/sh", "-c", "echo nr1-up-$$; read x; exit 0"]) {
        do {
            let c = try PTYClient(t, ["attach", "@mac", "nr1"])
            defer { c.close() }
            check(c.wait(10) { programs($0, "nr1-up").count == 1 }, "NR1 attached to nr1 (not kept)")
            usleep(500_000)
            c.type("q\r")
            check(c.wait(10) { $0.text.contains("nr1 · not running") && $0.text.contains("exited (exit 0)") },
                  "NR1 …it exits 0: the terminal stays and shows the panel with exit 0")
            // The keys on one line ("r restart • …") or, where there is room, one each, explained ("r  restart   …").
            func offers(_ t: String, _ k: String) -> Bool {
                let plain = t.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                return plain.contains(k) || plain.contains(String(k.prefix(1)) + "  " + k.dropFirst(2))
            }
            check(c.text.contains("Not kept") && offers(c.text, "r restart") && offers(c.text, "k keep running") && offers(c.text, "d detach")
                  && !offers(c.text, "e end"), "NR1 …not kept: it offers r / k / d (no e)")
            check(c.exited(within: 1) == nil && !c.text.contains("has ended"), "NR1 …and the attach did not end")
            c.type("r")
            check(c.wait(15) { programs($0, "nr1-up").count == 2 }, "NR1 r: the restarted program in the same terminal (\(programs(c, "nr1-up").sorted()))")
            check(t.waitFor(5) { row("nr1")?.ended == false }, "NR1 …and the session runs again")
            check(c.exited(within: 0.5) == nil, "NR1 …still attached")
            c.type("\u{1D}\u{1D}")
            check(c.exited(within: 8) == 0, "NR1 Ctrl-] twice detaches (0)")
        } catch { check(false, "NR1 pty: \(error)") }
    } else { check(false, "NR1 a session nr1") }
    cleanup("nr1")

    // NR2
    if open("nr2", keep: true, ["/bin/sh", "-c", "echo nr2-up-$$; read x; exit 130"]) {
        do {
            let c = try PTYClient(t, ["attach", "@mac", "nr2"])
            defer { c.close() }
            check(c.wait(10) { programs($0, "nr2-up").count == 1 }, "NR2 attached to nr2 (kept)")
            usleep(500_000)
            c.type("q\r")
            check(c.wait(6) { $0.text.contains("Kept: restarting in 2 s") }, "NR2 …it exits 130: the panel says restarting in 2 s")
            check(c.wait(4) { $0.text.contains("Kept: restarting in 1 s") }, "NR2 …and counts down (1 s)")
            check(c.text.contains("exited (exit 130)") && (c.text.contains("e end (no restart)") || c.text.contains("cancel the restart")),
                  "NR2 …with its exit, and e to end it")
            check(c.wait(15) { programs($0, "nr2-up").count == 2 }, "NR2 …then the new program in the same terminal (\(programs(c, "nr2-up").sorted()))")
            check(c.exited(within: 0.5) == nil && !c.text.contains("has ended"), "NR2 …the attach never ended")
            c.type("\u{1D}\u{1D}")
            check(c.exited(within: 8) == 0, "NR2 Ctrl-] twice detaches (0)")
        } catch { check(false, "NR2 pty: \(error)") }
    } else { check(false, "NR2 a session nr2") }
    cleanup("nr2")

    // NR3
    if open("nr3", keep: true, ["/bin/sh", "-c", "echo nr3-up-$$; read x; exit 1"]) {
        do {
            let c = try PTYClient(t, ["attach", "@mac", "nr3"])
            defer { c.close() }
            check(c.wait(10) { programs($0, "nr3-up").count == 1 }, "NR3 attached to nr3 (kept)")
            let pid0 = row("nr3")?.pid
            usleep(500_000)
            c.type("q\r")
            check(c.wait(6) { $0.text.contains("Kept: restarting in") }, "NR3 …it exits: its restart is pending")
            c.type("e")
            check(c.wait(6) { $0.text.contains("Ended by you") }, "NR3 e: the panel says ended by you")
            Thread.sleep(forTimeInterval: 4)
            let r = row("nr3")
            check(r?.ended == true && r?.keep?.state == "ended-by-you" && (r?.keep?.total ?? 0) == 0 && programs(c, "nr3-up").count == 1,
                  "NR3 …not restarted: ended, ended-by-you, kept on record (\(r?.keep?.state ?? "none"), ended \(r?.ended.description ?? "gone"), restarts \(r?.keep?.total ?? -1), pid \(pid0 ?? -1) → \(r?.pid ?? -1), programs \(programs(c, "nr3-up").sorted()))")
            check(c.exited(within: 0.5) == nil, "NR3 …still attached")
            c.type("d")
            check(c.exited(within: 8) == 0 && c.text.contains("detached"), "NR3 d detaches (0)")
        } catch { check(false, "NR3 pty: \(error)") }
    } else { check(false, "NR3 a session nr3") }
    cleanup("nr3")

    // NR4
    if open("nr4", keep: false, ["/bin/sh", "-c", "echo nr4-up-$$; sleep 600"]) {
        do {
            let c = try PTYClient(t, ["attach", "@mac", "nr4"])
            defer { c.close() }
            check(c.wait(10) { programs($0, "nr4-up").count == 1 }, "NR4 attached to nr4 (not kept)")
            let r = t.run(["sessions", "end", "@mac", "nr4", "--yes"], timeout: 30)
            check(r.code == 0, "NR4 doz sessions end from another terminal (\(r.code) \(r.err.prefix(160)))")
            check(c.wait(8) { $0.text.contains("nr4 · not running") && $0.text.contains("Ended by you") },
                  "NR4 …the attached terminal shows the panel: ended by you")
            check(c.exited(within: 1) == nil && !c.text.contains("has ended"), "NR4 …and does not drop to the shell")
            c.type("d")
            check(c.exited(within: 8) == 0, "NR4 d detaches with exit 0")
        } catch { check(false, "NR4 pty: \(error)") }
    } else { check(false, "NR4 a session nr4") }
    cleanup("nr4")

    // NR5
    do {
        let c = try PTYClient(t, ["run", "@mac", "--unfenced", "--session", "nr5", "--folder", work.path, "--", "/bin/sh", "-c", "sleep 1; exit 3"])
        defer { c.close() }
        started("nr5")
        let code = c.exited(within: 30)
        check(code == 3 && !c.text.contains("not running"), "NR5 a foreground doz run @mac on a terminal still exits with its program's code (\(code.map(String.init) ?? "running"))")
    } catch { check(false, "NR5 pty: \(error)") }
    cleanup("nr5")

    // NR6
    if open("nr6", keep: false, ["/bin/sh", "-c", "sleep 2; exit 4"]) {
        let r = t.run(["attach", "@mac", "nr6"], timeout: 30)
        check(r.code == 4 && r.err.contains("has ended (exit 4)") && !r.out.contains("not-running"),
              "NR6 attach without a terminal (no stay): the end and its code, as before (\(r.code) \(r.err.suffix(160)))")
    } else { check(false, "NR6 a session nr6") }
    cleanup("nr6")
}
