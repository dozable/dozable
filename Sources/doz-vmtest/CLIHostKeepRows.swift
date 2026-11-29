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
//  KR5. sessions end: not restarted ("it stays kept"), ended-by-you; restart clears it
//  KR6. it dies at once every time: six deaths → stopped restarting (--json, the text), "after 5 restarts"; restart clears it
//  KR7. a second store beside this one: its kept session is restarted by its own daemon only — this store's record untouched,
//       and each daemon counts its own (daemon status --json keepers)
//  KR8. DOZ_DAEMON_IDLE=0.05 (3 s) with a kept session: the daemon is still up after 10 s; unkeep → it exits by itself
//  KR9. unkeep, then kill: not restarted
//  KR10. 790b: what a restart loses — a kept agent's child program and the port it listens on, named in the restart's notice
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
    // The daemon again with the test schedule.
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    t.env["DOZ_TEST_KEEP_BACKOFF"] = "0.2,0.4,0.6,0.8"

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

    // KR5
    r = t.run(["sessions", "end", "@mac", "kx", "--yes"], timeout: 30)
    check(r.code == 0 && r.out.contains("it stays kept"), "KR5 sessions end: it says it stays kept (\(r.out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)))")
    Thread.sleep(forTimeInterval: 3)
    check(row("kx")?.ended == true && row("kx")?.keep?.state == "ended-by-you", "KR5 …not restarted: ended, ended-by-you (\(row("kx")?.keep?.state ?? "none"))")
    r = t.run(["sessions", "restart", "@mac", "kx", "--yes", "-d"], timeout: 30)
    check(r.code == 0 && t.waitFor(5) { row("kx")?.ended == false && row("kx")?.keep?.state == "kept" }, "KR5 restart: running and kept again")

    // KR6: a program that dies at once, every time.
    r = run("kd", ["/bin/sh", "-c", "sleep 0.5; exit 3"])
    check(r.code == 0 && r.out.contains("started"), "KR6 a kept session that dies at once (\(r.code) \(r.err.prefix(160)))")
    let stopped = t.waitFor(60) { row("kd")?.keep?.state == "stopped-restarting" }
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
    r = run("kl", ["/bin/sh", "-c", "/usr/bin/nc -l 127.0.0.1 \(port) & exec /bin/sleep 600"])
    check(r.code == 0 && t.waitFor(5) { row("kl")?.pid != nil }, "KR10 a kept agent with a child listening on :\(port)")
    Thread.sleep(forTimeInterval: 19)                                    // the keeper's look (2 s, then every 15 s)
    let kl0 = row("kl")?.pid
    if let p = kl0 { kill(pid_t(p), SIGKILL) }
    let klBack = restartPid("kl", from: kl0)
    let daemonLog = (try? String(contentsOf: DozableStore(root: root).logFile, encoding: .utf8)) ?? ""
    let lostLine = daemonLog.split(separator: "\n").last { $0.contains("kept agent kl on this Mac ended") }.map(String.init) ?? ""
    check(klBack != nil && lostLine.contains("lost:") && lostLine.contains("nc :\(port)") && lostLine.contains("scheduled inside its session"),
          "KR10 the restart's notice names its child program and port (\(lostLine.suffix(200)))")
    t.run(["sessions", "unkeep", "@mac", "kl"], timeout: 30)
    t.run(["sessions", "end", "@mac", "kl", "--yes"], timeout: 30)
    pkillChild()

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
