import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-daemon`, 790b — a SIMULATED dead login, through seams only: the old daemon runs with
// DOZ_TEST_LOGIN_SESSION=100, the fake launchctl's managername failing (FAKE_LAUNCHCTL_MANAGERNAME=fail, exit 6) and
// DOZ_TEST_HEALTH_USER=fail — the 28 Nov outage's three facts; the login item's job runs as the new login's
// (DOZ_TEST_LOGIN_SESSION=200, managername Aqua). Harmless programs and a FAKE claude only.
//
//   13a. daemon status --json: login dead, loginSession 100; the text says "login: dead"; doctor's live login row warns
//        with what to do
//   13b. 791m: keeping is consenting — no consent is needed; the old consent command keeps it, off a terminal, writing no
//        consents.json
//   13c. doz daemon stop's hold written in the old login (asid 100) does not stop the replacement
//   13d. the job: replace-survivor logged; the old daemon gone; a new daemon with a new pid, parent 1, login live, 200
//   13e. the kept agent resumed with the SAME conversation (fake claude --resume ID), lastRestartBy login
//   13f. 791m: the other kept No-fence bypass agent is started at login too (no consent step)
//   13g. the agent that was not kept is left in the old login (still its pid), listed (sessions, status); restarting it
//        brings it into the new login
//   13i. the old consent ls lists nothing new; consent revoke is the unkeep's alias
//   13j. K-LOGIN: five simulated reboots in a row start the kept agent at once each time — no backoff, never the cap
//   13h. a second store's daemon in the same dead login is never touched by this store's job (never a survivor of ours)
//   13k. 797 (D-F10): a login that did not END is not "the old login": a daemon over ssh starts bc (fake claude) and bs;
//        the desktop's daemon adopts both (pids kept) — bc, a session you started, is said with how to bring it in, never
//        restarted on its own (only a workspace's agents are); a daemon that
//        comes up over ssh again (the 0.60.14 upgrade) adopts both, pids kept, none listed
func loginItemDeadLoginChecks(_ h: CLIHarness, binary: String, base: URL, store: DozableStore,
                              killDaemon: () -> Void, pidFile: () -> Int32?,
                              runJob: ([String: String]) -> (Int32, Double), jobLog: () -> String,
                              started: (String) -> Void) {
    print("cli: a simulated dead login (790b)")
    let fm = FileManager.default
    killDaemon()
    var r = h.run(["daemon", "login-item", "on"])
    // A fake claude on the sessions' PATH; Claude's folders scratch.
    let bin = base.appendingPathComponent("bin")
    let claudeHome = base.appendingPathComponent("claude-home").resolvingSymlinksInPath()
    let projects = claudeHome.appendingPathComponent("projects")
    try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
    try? fm.createDirectory(at: projects, withIntermediateDirectories: true)
    try? fakeClaude.replacingOccurrences(of: "@PROJECTS@", with: projects.resolvingSymlinksInPath().path)
        .replacingOccurrences(of: "@SESSIONS@", with: claudeHome.path + "/sessions")
        .write(to: bin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
    chmod(bin.appendingPathComponent("claude").path, 0o755)
    let work = base.appendingPathComponent("w").resolvingSymlinksInPath()
    let saved = h.env
    defer { h.env = saved }
    h.env["DOZ_TEST_MAC_PATH"] = bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
    h.env["DOZ_TEST_CLAUDE_PROJECTS"] = projects.path
    let dead = CLIHarness(binary: binary, store: store.root)
    dead.env = h.env
    dead.env["DOZ_TEST_LOGIN_SESSION"] = "100"
    dead.env["FAKE_LAUNCHCTL_MANAGERNAME"] = "fail"
    dead.env["DOZ_TEST_HEALTH_USER"] = "fail"
    func rows(_ x: CLIHarness = h) -> [SessionRow] { x.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }

    // 13a
    r = dead.run(["daemon", "start"], timeout: 60)
    var st = h.json(["daemon", "status"], HostStatus.self)
    let oldPid = st?.pid
    check(r.code == 0 && st?.login == "dead" && st?.loginDead == true && st?.loginSession == 100,
          "13a daemon status --json in a dead login: login dead, loginSession 100 (\(st?.login ?? "nil"), \(st?.loginSession.map(String.init) ?? "nil"))")
    check(h.run(["daemon", "status"]).out.contains("login: dead"), "13a daemon status says login: dead")
    let docRun = h.run(["doctor", "--json"], timeout: 120)
    let doc = (try? JSONSerialization.jsonObject(with: docRun.outData)) as? [[String: String]] ?? []
    let row13 = doc.first { $0["check"] == "live login" }
    check(row13?["status"] == "warn" && row13?["detail"]?.contains("Log in again") == true,
          "13a doctor's live login row warns, with what to do (\(row13?["detail"]?.prefix(120) ?? "none"))")

    // Three agents in the old login: ka kept (No fence, bypass) with consent; kb kept the same way without; kn not kept.
    let idA = "aaaaaaaa-0000-4000-8000-000000000001", idB = "bbbbbbbb-0000-4000-8000-000000000002"
    for (s, id) in [("ka", idA), ("kb", idB)] {
        r = h.run(["run", "@mac", "-d", "--unfenced", "--keep", "--session", s, "--folder", work.path, "--",
                   "claude", "--session-id", id, "--permission-mode", "bypassPermissions"], timeout: 60)
        if r.code == 0 { started(s) }
    }
    r = h.run(["run", "@mac", "-d", "--unfenced", "--session", "kn", "--folder", work.path, "--", "/bin/sleep", "600"], timeout: 60)
    if r.code == 0 { started("kn") }
    check(h.waitFor(10) { ["ka", "kb", "kn"].allSatisfy { row($0)?.pid != nil } }, "13 three agents run in the old login (ka, kb kept; kn not)")
    check(row("ka")?.consentNeeded == nil && row("ka")?.keep?.keptBy != nil, "13 a kept No-fence bypass agent needs no consent; it says who kept it (\(row("ka")?.keep?.keptBy ?? "nil"))")
    let kaPid = row("ka")?.pid, knPid = row("kn")?.pid

    // 13b
    r = h.run(["sessions", "consent", "@mac", "ka", "--start-at-login"], timeout: 30)
    check(r.code == 0 && r.out.contains("keeping is consenting") && !fm.fileExists(atPath: StartConsent.url(store).path),
          "13b the old consent command keeps it, off a terminal, nothing written (\(r.code) \(r.out.prefix(140)) \(r.err.prefix(140)))")

    // 13h: a second store's daemon in the same dead login.
    let root2 = URL(fileURLWithPath: base.path + "-2")
    try? fm.createDirectory(at: root2, withIntermediateDirectories: true)
    let other = CLIHarness(binary: binary, store: root2)
    other.env = dead.env
    other.env["DOZ_STORE"] = root2.path
    other.env["XDG_CONFIG_HOME"] = root2.path + "-xdg"
    defer {
        other.run(["daemon", "stop"], timeout: 60)
        try? fm.removeItem(atPath: MacPlace.socketDirectory(store: DozableStore(root: root2)))
        try? fm.removeItem(at: root2)
        try? fm.removeItem(atPath: root2.path + "-xdg")
    }
    r = other.run(["daemon", "start"], timeout: 60)
    let otherPid = other.json(["daemon", "status"], HostStatus.self)?.pid

    // 13c: the hold of `doz daemon stop`, written in the old login.
    LoginStart.hold(store, asid: 100)

    // 13d: the job, as the new login runs it (only its own lines of the log are read).
    let logBefore = jobLog().count
    let (code, took) = runJob(["DOZ_TEST_LOGIN_SESSION": "200"])
    func newLog() -> String { String(jobLog().dropFirst(logBefore)) }
    st = h.json(["daemon", "status"], HostStatus.self)
    check(code == 0 && newLog().contains("replace-survivor"), String(format: "13d the job replaced the survivor (exit %d, %.1f s)", code, took))
    check(oldPid.map { kill($0, 0) != 0 } == true, "13d the old daemon (pid \(oldPid ?? -1)) has gone")
    check(st != nil && st?.pid != oldPid && st?.parentPid == 1 && st?.login == "live" && st?.loginSession == 200,
          "13d a new daemon: pid \(st?.pid ?? -1), parent \(st?.parentPid ?? -1), login \(st?.login ?? "nil") \(st?.loginSession.map(String.init) ?? "nil")")
    check(newLog().contains("replace-survivor") && !newLog().contains("held — "), "13c the old login's hold did not stop the replacement")

    // 13e
    var ka: SessionRow?
    let resumed = h.waitFor(30) {
        ka = row("ka")
        return ka?.ended == false && ka?.pid != nil && ka?.pid != kaPid && ka?.keep?.lastRestartBy == "login"
    }
    // The screen's rows joined (a long command wraps at its width).
    let screen = h.run(["sessions", "screen", "@mac", "ka"], timeout: 30).out.replacingOccurrences(of: "\n", with: "")
    check(resumed && screen.contains("--resume \(idA)") && screen.contains("--permission-mode bypassPermissions"),
          "13e the kept agent resumed in the new login: the same conversation and flags, lastRestartBy login (\(ka?.keep?.lastRestartBy ?? "nil"); \(screen.split(separator: "\n").first { $0.contains("fake-claude") } ?? "no screen"))")
    let recA = (try? Data(contentsOf: store.root.appendingPathComponent("mac-sessions/sessions.json")))
        .flatMap { try? HostWire.decoder.decode(MacSessionRecords.self, from: $0) }?.sessions["ka"]
    check(recA?.loginSession == 200 && (recA?.claudeSessionID == nil || recA?.claudeSessionID == idA),
          "13e …its record is of the new login (\(recA?.loginSession.map(String.init) ?? "nil")) and the same conversation id")

    // 13f
    let kbBack = h.waitFor(20) { row("kb")?.ended == false && row("kb")?.oldLogin != true }
    check(kbBack && row("kb")?.keep?.waiting == nil, "13f the other kept No-fence bypass agent is started at login too (waiting \(row("kb")?.keep?.waiting ?? "nil"))")

    // 13i: the old consent commands.
    let ls = h.json(["sessions", "consent", "ls"], [StartConsent.Record].self) ?? []
    check(ls.isEmpty, "13i sessions consent ls: nothing written now (\(ls.map(\.subject)))")
    r = h.run(["sessions", "consent", "revoke", "@mac", "ka"], timeout: 30)
    check(r.code == 0 && h.waitFor(5) { row("ka")?.keep == nil }, "13i sessions consent revoke @mac ka unkeeps it (\(r.out.prefix(120)))")

    // 13g
    let kn = row("kn")
    check(kn?.oldLogin == true && kn?.pid == knPid && kn?.ended == false, "13g the agent that was not kept is left in the old login, still running (pid \(kn?.pid ?? -1))")
    st = h.json(["daemon", "status"], HostStatus.self)
    check(st?.oldLoginSessions == ["kn"], "13g daemon status lists it as left in the old login (\(st?.oldLoginSessions ?? []))")
    r = h.run(["sessions", "restart", "@mac", "kn", "--yes", "-d"], timeout: 60)
    check(r.code == 0 && h.waitFor(10) { row("kn")?.oldLogin == nil && row("kn")?.ended == false }, "13g Restart brings it into the new login")

    // 13h
    let o = other.json(["daemon", "status"], HostStatus.self)
    check(otherPid != nil && o?.pid == otherPid && o?.login == "dead", "13h another store's daemon in the dead login was not touched (pid \(otherPid ?? -1) → \(o?.pid ?? -1))")

    // 13j (K-LOGIN): five simulated reboots in a row — each a new login, kb's program gone, a new daemon — start the kept
    // agent at once every time, as a login start: nothing counted toward its restarts, no backoff, never the cap.
    var fast = 0
    for i in 0..<5 {
        h.run(["daemon", "stop"], timeout: 60)
        _ = h.waitFor(20) { !h.hostRunning }
        if let p = row("kb")?.pid { kill(pid_t(p), SIGKILL) }
        let boot = CLIHarness(binary: binary, store: store.root)
        boot.env = h.env
        boot.env["DOZ_TEST_LOGIN_SESSION"] = String(300 + i)
        let t0 = Date()
        boot.run(["daemon", "start"], timeout: 60)
        let back = h.waitFor(20) { row("kb")?.ended == false && row("kb")?.keep?.lastRestartBy == "login" }
        let k = row("kb")?.keep
        if back, Date().timeIntervalSince(t0) < 20, k?.nextAt == nil, k?.state == "kept", k?.stoppedWhy == nil { fast += 1 }
    }
    let kbKeep = row("kb")?.keep
    check(fast == 5 && kbKeep?.state == "kept" && kbKeep?.stoppedWhy == nil,
          "13j five reboots in a row: started at once each time, never backed off or stopped (\(fast) of 5; \(kbKeep?.state ?? "nil") \(kbKeep?.stoppedWhy ?? ""))")

    // 13k (797, D-F10): an upgrade's daemon in another login is not a lost login. The seams say the running WindowServer
    // started long ago (1970) and every program after it: no session's login ENDED.
    func daemonLog() -> String { (try? String(contentsOf: store.root.appendingPathComponent("daemon.log"), encoding: .utf8)) ?? "" }
    func restartDaemon(asid: String, managername: String) {
        h.run(["daemon", "stop"], timeout: 60)
        _ = h.waitFor(20) { !h.hostRunning }
        let d = CLIHarness(binary: binary, store: store.root)
        d.env = h.env
        d.env["DOZ_TEST_LOGIN_SESSION"] = asid
        d.env["FAKE_LAUNCHCTL_MANAGERNAME"] = managername
        d.env["DOZ_TEST_WINDOWSERVER_START"] = "1"
        d.env["DOZ_TEST_PROGRAM_START"] = String(Int(Date().timeIntervalSince1970))
        d.run(["daemon", "start"], timeout: 60)
    }
    // A daemon over ssh (a background login, asid 400) starts an unfenced Claude Code agent and a plain program there.
    restartDaemon(asid: "400", managername: "Background")
    r = h.run(["run", "@mac", "-d", "--unfenced", "--session", "bc", "--folder", work.path, "--", "claude", "--session-id", "cccccccc-0000-4000-8000-000000000003"], timeout: 60)
    if r.code == 0 { started("bc") }
    r = h.run(["run", "@mac", "-d", "--unfenced", "--session", "bs", "--folder", work.path, "--", "/bin/sleep", "600"], timeout: 60)
    if r.code == 0 { started("bs") }
    check(h.waitFor(10) { ["bc", "bs"].allSatisfy { row($0)?.pid != nil } }, "13k two agents run in a background login (bc Claude Code, bs a program)")
    let bcPid = row("bc")?.pid, bsPid = row("bs")?.pid
    // The desktop's daemon replaces it (asid 500, live): both adopted, neither "left in the old login". bc is a session
    // you started (`doz run … -- claude`), not a workspace's agent: said with the command that brings it in, never
    // restarted on its own (797 review — only a workspace's agents are restarted into your login).
    let logAt = daemonLog().count
    restartDaemon(asid: "500", managername: "Aqua")
    _ = h.waitFor(15) { String(daemonLog().dropFirst(logAt)).contains("session bc on this Mac runs in a background login (ssh)") }
    let newLines = String(daemonLog().dropFirst(logAt))
    check(row("bc")?.pid == bcPid && newLines.contains("session bc on this Mac runs in a background login (ssh), without your desktop's Keychain: adopted")
          && newLines.contains("sessions restart @mac bc brings it into your login") && !newLines.contains("session bc on this Mac ran in a background login"),
          "13k an unfenced Claude Code session you started, in a background login, is adopted (pid kept) and said with how to bring it in — never restarted on its own")
    check(row("bs")?.pid == bsPid && row("bs")?.oldLogin == nil && newLines.contains("session bs on this Mac runs in a background login (ssh)"),
          "13k the plain program is adopted (pid kept), said once, never listed as left behind")
    st = h.json(["daemon", "status"], HostStatus.self)
    check(st?.oldLoginSessions?.contains("bc") != true && st?.oldLoginSessions?.contains("bs") != true,
          "13k daemon status lists neither as left in the old login (\(st?.oldLoginSessions ?? []))")
    // The upgrade of 0.60.14 (D-F8): the next daemon comes up over ssh (asid 600) — the agents stay where they are, adopted.
    let bcPid2 = row("bc")?.pid
    restartDaemon(asid: "600", managername: "Background")
    _ = h.waitFor(10) { h.hostRunning }
    st = h.json(["daemon", "status"], HostStatus.self)
    check(row("bc")?.pid == bcPid2 && row("bc")?.oldLogin == nil && row("bs")?.pid == bsPid && (st?.oldLoginSessions ?? []).isEmpty,
          "13k a daemon that came up in another login adopts every agent, pids kept, none left in the old login (\(st?.oldLoginSessions ?? []))")

    for s in ["ka", "kb", "kn", "bc", "bs"] {
        h.run(["sessions", "unkeep", "@mac", s], timeout: 30)
        h.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30)
    }
    killDaemon()
}
