import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-agentfrom` (the cli-host suite with CLI_HOST_ONLY=agentfrom), 791n — `doz agent new NAME --from claude:ID`, end to end through
// the real doz, its daemon and deckhold-mac, against a FAKE Claude Code (FakeClaudeMove.swift: this binary through a link
// named `claude`) started by the suite itself as the "terminal copy". Every process signalled is one the suite started; the
// Claude folder is a scratch one (DOZ_TEST_CLAUDE_PROJECTS) and the daemon may read or signal only programs under
// DOZ_TEST_PROCESS_ROOT (TestSafety.processViolation).
//
//  AF1  (AD1, AD10) --dry-run --json: running, the held command (--resume ID), the folder, FOO carried, TERM_PROGRAM dropped
//  AF2  (AD16, AD15) without --no-fence: exit 6; --where sandbox: exit 6; codex: exit 6, "not supported yet for codex"
//  AF3  (AD3) busy + --now: exit 3, nothing done (the copy still runs)
//  AF4  (AD7) two copies hold it: exit 3, both pids named
//  AF5  (AD2, AD10, AD12, AD17) an idle move, followed: exit 0; the copy ended cleanly (a hang-up), the held @mac/gm holds the
//       SAME conversation; its view: the same argv but the resume swap, the same folder, FOO carried, TERM_PROGRAM gone,
//       CHAT_TOKEN_FILE added (a 0600 file); agent show: origin continued, "created from a terminal session", move done,
//       Remote Control same; the token in no argv, record or --json
//  AF6  (AD5) kept: killed, the keeper restarts it — the same conversation, FOO and the token file back
//  AF7  (AD9) --no-wait (an agent moving itself: claude:self from its tool shell): accepted at once; the daemon finishes it
//  AF8  (AD8) the resumed copy refuses a flag: exit 1, the last line, the hand command, the conversation file unchanged
//  AF9  (AD13) --from onto an existing agent binds it: the same token fingerprint
//  AF10 (792 AD-F1) idle with a background task (its record says "shell"): moved at once, not waited to the timeout (a
//       live child of its own: AgentFromPlanTests.testAnIdleClaudeWithALiveBackgroundChildIsIdle)
//  AF11 (792 AD-F4) a NEW agent whose move is cancelled (busy past --timeout): the agent made for it is gone again (no
//       agent show, no participant); the retry's plan makes it, never "binds"
//  AF12 (792 AD-F3) an agent moving itself with --wait and no terminal: accepted at once, and said
//  AF13 (805 D-F20) a move with no --keep is KEPT (recorded as who asked); --no-keep is not
//  AF14 (805 D-F19) a workspace whose manager is the moved agent binds to its session: nothing new started (no session of
//       the workspace's name), the same pid; manager stop ends it; the next start resumes it — the same conversation
func cliHostAgentFromRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    print("cli: an agent from a conversation you already run (doz agent new --from)")
    let fm = FileManager.default
    let real = { (p: String) -> String in
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }
    let bin = root.appendingPathComponent("move-bin")
    try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let claude = bin.appendingPathComponent("claude").path
    let me = real(URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path)
    try? fm.removeItem(atPath: claude)
    try? fm.createSymbolicLink(atPath: claude, withDestinationPath: me)
    let projects = root.appendingPathComponent("af-claude/projects").resolvingSymlinksInPath()
    let sessions = projects.deletingLastPathComponent().appendingPathComponent("sessions")
    try? fm.createDirectory(at: projects, withIntermediateDirectories: true)
    try? fm.createDirectory(at: sessions, withIntermediateDirectories: true)
    let savedProjects = t.env["DOZ_TEST_CLAUDE_PROJECTS"]
    t.env["DOZ_TEST_CLAUDE_PROJECTS"] = projects.path
    t.env["DOZ_TEST_PROCESS_ROOT"] = real(root.path)
    t.env["DOZ_TEST_KEEP_BACKOFF"] = "0.2,0.4,0.6,0.8"
    var copies: [Process] = []
    defer {
        for p in copies where p.isRunning { kill(p.processIdentifier, SIGTERM) }
        t.env["DOZ_TEST_CLAUDE_PROJECTS"] = savedProjects
    }
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent("af-" + s).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    /// The "terminal copy": our own fake Claude, started as a person would (a terminal's variables included).
    func terminalCopy(_ dir: URL, _ args: [String]) -> Process? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": root.path, "FOO": "bar", "TERM_PROGRAM": "iTerm.app", "SHLVL": "2",
                         "FAKE_CLAUDE_SESSIONS": sessions.path, "FAKE_CLAUDE_PROJECTS": projects.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        copies.append(p)
        return p
    }
    func view(_ dir: URL, _ pid: Int32) -> [String: Any]? {
        (try? Data(contentsOf: dir.appendingPathComponent("view-\(pid).json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    func held(_ s: String) -> Int32? {
        (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == s && !$0.ended }?.pid.map(Int32.init)
    }
    func recordOf(_ pid: Int32) -> [String: Any]? {
        (try? Data(contentsOf: sessions.appendingPathComponent("\(pid).json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
    func conversation(_ p: Process) -> String? {
        var id: String?
        _ = t.waitFor(5) { id = recordOf(p.processIdentifier)?["sessionId"] as? String; return id != nil }
        return id
    }
    func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return Int(UInt16(bigEndian: a.sin_port))
    }
    t.run(["config", "set", "chat.page_port", String(freePort())])
    t.run(["config", "set", "chat.line_port", String(freePort())])
    var r = t.run(["chat", "on", "--name", "ada"], timeout: 60)
    check(r.code == 0, "AF0 chat on (\(r.code) \(r.err.prefix(200)))")

    // AF1 — the plan.
    let town = folder("town")
    guard let copy = terminalCopy(town, ["--remote-control", "gm", "--name", "gm"]), let id = conversation(copy) else {
        check(false, "AF1 the fake terminal Claude started and recorded its conversation"); return
    }
    r = t.run(["agent", "new", "gm", "--from", "claude:" + id, "--no-fence", "--dry-run", "--json"], timeout: 60)
    let plan = try? HostWire.decoder.decode(AgentFromPlan.self, from: r.outData)
    check(r.code == 0 && plan?.running == true && plan?.source?.pid == Int(copy.processIdentifier) && plan?.folder == real(town.path)
          && plan?.command.contains("--resume") == true && plan?.command.contains(id) == true,
          "AF1 --dry-run: the running copy (pid \(copy.processIdentifier)), its folder, the held command with --resume ID (\(r.code) \(r.err.prefix(200)) \(plan.map { "\($0.source?.pid ?? 0) \($0.folder) \($0.command)" } ?? r.out.prefix(300).description) vs \(real(town.path)))")
    check(plan?.carried.contains("FOO") == true && plan?.dropped.contains("TERM_PROGRAM") == true && plan?.dropped.contains("SHLVL") == true
          && !r.out.contains("\"bar\""), "AF1 …FOO carried, the terminal's own TERM_PROGRAM and SHLVL dropped, no value in it")
    check(plan?.remoteSession == "session_" + id.prefix(8), "AF1 …its Remote Control session read from its record")

    // AF2 — refused, saying why.
    r = t.run(["agent", "new", "gm", "--from", "claude:" + id, "--dry-run"], timeout: 60)
    check(r.code == 6 && r.err.contains("No fence now"), "AF2 without --no-fence: exit 6, why (\(r.code))")
    r = t.run(["agent", "new", "gm", "--from", "claude:" + id, "--no-fence", "--where", "sandbox", "--dry-run"], timeout: 60)
    check(r.code == 6, "AF2 --where sandbox: exit 6 (\(r.code))")
    r = t.run(["agent", "new", "gm", "--from", "codex:" + id, "--no-fence", "--dry-run"], timeout: 60)
    check(r.code == 6 && r.err.contains("not supported yet for codex"), "AF2 codex: exit 6, not supported yet (\(r.code))")

    // AF3 — busy, --now.
    fm.createFile(atPath: town.appendingPathComponent("busy").path, contents: nil)
    usleep(700_000)
    r = t.run(["agent", "new", "gm", "--from", "claude:" + id, "--no-fence", "--now", "--yes"], timeout: 60)
    check(r.code == 3 && r.err.contains("isn't idle now") && copy.isRunning, "AF3 busy with --now: exit 3, the copy untouched (\(r.code) \(r.err.prefix(160)))")
    try? fm.removeItem(at: town.appendingPathComponent("busy"))

    // AF4 — two holders.
    let twin = folder("twin")
    if let a = terminalCopy(twin, ["--session-id", "5a5a5a5a-0000-4000-8000-000000000001"]),
       let b = terminalCopy(twin, ["--session-id", "5a5a5a5a-0000-4000-8000-000000000001"]) {
        usleep(700_000)
        r = t.run(["agent", "new", "tw", "--from", "claude:5a5a5a5a-0000-4000-8000-000000000001", "--no-fence", "--dry-run"], timeout: 60)
        check(r.code == 3 && r.err.contains("pid \(a.processIdentifier)") && r.err.contains("pid \(b.processIdentifier)"),
              "AF4 two copies: exit 3, both pids named (\(r.code) \(r.err.prefix(200)))")
        kill(a.processIdentifier, SIGTERM); kill(b.processIdentifier, SIGTERM)
    }

    // AF5 — the move.
    let oldPid = copy.processIdentifier
    r = t.run(["agent", "new", "gm", "--from", "claude:" + id, "--no-fence", "--keep", "--yes", "--wait", "--timeout", "20s"], timeout: 120)
    check(r.code == 0 && r.out.contains("gm runs in Dozable now"), "AF5 the move: exit 0, done (\(r.code) \(r.out.suffix(200)) \(r.err.prefix(300)))")
    started("gm")
    check(t.waitFor(5) { !copy.isRunning } && fm.fileExists(atPath: town.appendingPathComponent("ended-\(oldPid)").path),
          "AF5 the terminal copy ended cleanly (a hang-up)")
    var newPid: Int32?
    check(t.waitFor(10) { newPid = held("gm"); return newPid != nil && recordOf(newPid!)?["sessionId"] as? String == id },
          "AF5 @mac/gm runs and holds the SAME conversation (\(newPid.map(String.init) ?? "none"))")
    if let p = newPid, let v = view(town, p), let before = view(town, oldPid) {
        let env = v["env"] as? [String: String] ?? [:], argv = v["argv"] as? [String] ?? []
        let was = before["argv"] as? [String] ?? []
        check(argv.filter { $0 != "--resume" && $0 != id } == was, "AF5 its argv: the same but the resume swap (\(argv))")
        check(v["cwd"] as? String == before["cwd"] as? String && before["cwd"] != nil, "AF5 its folder: the same as the terminal copy's")
        check(env["FOO"] == "bar" && env["TERM_PROGRAM"] == nil && env["SHLVL"] == nil, "AF5 its environment: FOO carried, the terminal's own gone")
        let tokenFile = env["CHAT_TOKEN_FILE"] ?? ""
        var st = stat()
        check(!tokenFile.isEmpty && stat(tokenFile, &st) == 0 && (st.st_mode & 0o777) == 0o600, "AF5 CHAT_TOKEN_FILE added, a 0600 file")
        if let token = try? String(contentsOfFile: tokenFile, encoding: .utf8), !token.isEmpty {
            let show = t.run(["agent", "show", "gm", "--json"])
            let records = (try? String(contentsOf: root.appendingPathComponent("mac-sessions/sessions.json"), encoding: .utf8)) ?? ""
            let moves = (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent("mac-sessions/moves").path)) ?? []
            let moveText = moves.compactMap { try? String(contentsOf: root.appendingPathComponent("mac-sessions/moves/" + $0), encoding: .utf8) }.joined()
            check(!argv.joined().contains(token) && !show.out.contains(token) && !records.contains(token) && !moveText.contains(token) && !records.contains("\"bar\""),
                  "AF5 the token (and FOO's value) in no argv, --json, session record or move record")
        }
    }
    r = t.run(["agent", "show", "gm", "--json"])
    let d = try? HostWire.decoder.decode(BotDetail.self, from: r.outData)
    check(d?.origin == "continued" && d?.continuedFrom?.conversation == id && d?.move?.state == .done && d?.move?.outcome?.remoteControl == "same",
          "AF5 agent show: origin continued, the move done, Remote Control the same (\(d?.move?.outcome?.remoteControl ?? "?"))")
    r = t.run(["agent", "show", "gm"])
    check(r.out.contains("created from a terminal session by"), "AF5 agent show says where it came from")

    // AF6 — kept: the keeper brings it back as itself.
    if let p = newPid {
        kill(p, SIGKILL)
        var again: Int32?
        check(t.waitFor(20) { again = held("gm"); return again != nil && again != p && recordOf(again!)?["sessionId"] as? String == id },
              "AF6 killed: the keeper restarted it, the same conversation (\(again.map(String.init) ?? "none"))")
        if let q = again, let v = view(town, q) {
            let env = v["env"] as? [String: String] ?? [:]
            check(env["FOO"] == "bar" && env["CHAT_TOKEN_FILE"] != nil, "AF6 …FOO and the token file back")
        }
    }

    // AF7 — an agent moving itself: no terminal, claude:self, accepted at once; the daemon finishes after its turn.
    let self7 = folder("self")
    if let c7 = terminalCopy(self7, ["--name", "selfie"]), let id7 = conversation(c7) {
        fm.createFile(atPath: self7.appendingPathComponent("busy").path, contents: nil)
        usleep(700_000)
        t.env["CLAUDE_CODE_SESSION_ID"] = id7
        r = t.run(["agent", "new", "selfie", "--from", "claude:self", "--no-fence", "--yes", "--timeout", "30s", "--wait"], timeout: 60)
        t.env["CLAUDE_CODE_SESSION_ID"] = nil
        check(r.code == 0 && r.out.contains("Accepted") && r.err.contains("isn't idle"), "AF7 claude:self with no terminal: accepted at once, the warning said (\(r.code) \(r.err.prefix(200)))")
        check(r.err.contains("an agent moving itself returns once the move is accepted"), "AF12 --wait while moving itself: accepted at once, and said (\(r.err.prefix(300)))")
        check(c7.isRunning, "AF7 …its turn is not cut")
        try? fm.removeItem(at: self7.appendingPathComponent("busy"))
        started("selfie")
        var m: AgentMove?
        check(t.waitFor(30) { m = t.json(["agent", "show", "selfie"], BotDetail.self)?.move; return m?.state == .done },
              "AF7 the turn ended: the daemon finished the move (\(m?.state.rawValue ?? "?"))")
        check(m?.by.hasPrefix("itself") == true, "AF7 …recorded as done by itself (\(m?.by ?? "?"))")
    }

    // AF8 — the resumed copy refuses a flag: the last line, the hand command, the conversation unchanged.
    let bad = folder("bad")
    if let c8 = terminalCopy(bad, ["--bad"]), let id8 = conversation(c8) {
        let tfile = projects.appendingPathComponent(String(real(bad.path).unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }) + "/\(id8).jsonl")
        let before = try? Data(contentsOf: tfile)
        r = t.run(["agent", "new", "bd", "--from", "claude:" + id8, "--no-fence", "--yes", "--wait"], timeout: 120)
        check(r.code == 1 && (r.out + r.err).contains("unknown option '--bad'") && r.out.contains("To run it by hand: cd "),
              "AF8 a start that fails: exit 1, its last line, the hand command (\(r.code) \(r.out.suffix(300)))")
        check(before != nil && (try? Data(contentsOf: tfile)) == before, "AF8 …the conversation file unchanged")
        t.run(["sessions", "@mac", "--forget", "bd", "--yes"], timeout: 30)
    }

    // AF9 — onto an existing agent: bound, its token kept.
    let fp = t.json(["agent", "show", "gm"], BotDetail.self)?.token.fingerprint
    t.run(["sessions", "end", "@mac", "gm", "--yes"], timeout: 30)
    t.run(["sessions", "@mac", "--forget", "gm", "--yes"], timeout: 30)
    let again9 = folder("again")
    if let c9 = terminalCopy(again9, ["--name", "gm"]), let id9 = conversation(c9) {
        r = t.run(["agent", "new", "gm", "--from", "claude:" + id9, "--no-fence", "--yes", "--wait"], timeout: 120)
        let d9 = t.json(["agent", "show", "gm"], BotDetail.self)
        check(r.code == 0 && d9?.token.fingerprint == fp && d9?.continuedFrom?.conversation == id9,
              "AF9 --from onto an existing agent binds it: the same token (\(r.code) \(r.err.prefix(200)))")
    }

    // AF10 — idle at its prompt with a background task: moved at once.
    let bg = folder("bg")
    fm.createFile(atPath: bg.appendingPathComponent("shell").path, contents: nil)
    if let c10 = terminalCopy(bg, ["--name", "bgg"]), let id10 = conversation(c10) {
        let t0 = Date()
        r = t.run(["agent", "new", "bgg", "--from", "claude:" + id10, "--no-fence", "--yes", "--wait", "--timeout", "40s"], timeout: 120)
        started("bgg")
        check(r.code == 0 && r.out.contains("bgg runs in Dozable now") && Date().timeIntervalSince(t0) < 30,
              "AF10 idle with a background task (status shell): moved at once, not waited out (\(r.code) \(Int(Date().timeIntervalSince(t0))) s \(r.err.prefix(200)))")
        let row = (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == "bgg" }
        // The harness's doz runs as a Claude Code agent (CLAUDECODE=1, which acts as you by default): the keep is recorded as its.
        check(row?.keep != nil && row?.keep?.keptBy?.contains("for you") == true,
              "AF13 no --keep: kept by default, recorded as who asked (\(row?.keep.map { "\($0.state) \($0.keptBy ?? "?")" } ?? "not kept"))")
        t.run(["sessions", "end", "@mac", "bgg", "--yes"], timeout: 30)
    }

    // AF11 — a NEW agent's move cancelled: the agent made for it goes again; the retry makes it afresh.
    let nw = folder("new11")
    fm.createFile(atPath: nw.appendingPathComponent("busy").path, contents: nil)
    if let c11 = terminalCopy(nw, ["--name", "nova"]), let id11 = conversation(c11) {
        r = t.run(["agent", "new", "nova", "--from", "claude:" + id11, "--no-fence", "--yes", "--wait", "--timeout", "3s", "--quiet-wait"], timeout: 120)
        check(r.code == 3 && c11.isRunning, "AF11 busy past --timeout: cancelled (exit 3), the copy untouched (\(r.code) \(r.out.suffix(160)))")
        check(t.waitFor(10) { t.run(["agent", "show", "nova"]).code != 0 }, "AF11 …the agent made for it is gone again")
        check(!t.run(["chat", "who"]).out.contains("nova"), "AF11 …and its chat participant")
        let p11 = t.json(["agent", "new", "nova", "--from", "claude:" + id11, "--no-fence", "--dry-run", "--json"], AgentFromPlan.self)
        check(p11?.binds == false, "AF11 …the retry's plan makes it afresh, never binds (\(p11.map { String($0.binds) } ?? "no plan"))")
        try? fm.removeItem(at: nw.appendingPathComponent("busy"))
    }

    // AF13 — --no-keep: moved, not kept.
    let nk = folder("nokeep")
    if let c13 = terminalCopy(nk, ["--name", "nk"]), let id13 = conversation(c13) {
        r = t.run(["agent", "new", "nk", "--from", "claude:" + id13, "--no-fence", "--no-keep", "--yes", "--wait", "--timeout", "20s"], timeout: 120)
        started("nk")
        let row = (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == "nk" }
        check(r.code == 0 && row != nil && row?.keep == nil, "AF13 --no-keep: moved, not kept (\(r.code) \(row?.keep != nil ? "kept" : "not kept"))")
        t.run(["sessions", "end", "@mac", "nk", "--yes"], timeout: 30)
    }

    // AF14 — a workspace whose manager is the moved agent (gm, moved again in AF9) takes its seat in gm's own session.
    if let before14 = held("gm"), let id14 = recordOf(before14)?["sessionId"] as? String {
        r = t.run(["workspace", "new", "peerws", "--folder", again9.path, "--brief", "Say hello in the room.",
                   "--manager", "gm", "--manager-isolation", "unfenced"], timeout: 60)
        check(r.code == 0, "AF14 workspace new with the moved agent as its manager (\(r.code) \(r.err.prefix(200)))")
        r = t.run(["workspace", "start", "peerws"], timeout: 90)
        let rows = t.json(["sessions", "@mac"], [SessionRow].self) ?? []
        check(r.code == 0 && !rows.contains { $0.name == "peerws" } && held("gm") == before14,
              "AF14 start binds: no session of the workspace's name, gm's own the same pid (\(r.code) \(r.out.suffix(200)) \(r.err.prefix(200)))")
        let w = t.json(["workspace", "show", "peerws"], WorkspaceDetail.self)
        check(w?.agents.first { $0.role == "manager" }?.place == "@mac/gm", "AF14 …its manager's place is @mac/gm (\(w?.agents.first?.place ?? "?"))")
        check(t.json(["agent", "show", "gm"], BotDetail.self)?.session == "gm", "AF14 …its inbox still names gm")
        r = t.run(["workspace", "manager", "stop", "peerws"], timeout: 60)
        check(r.code == 0 && t.waitFor(10) { held("gm") == nil }, "AF14 manager stop ends gm's own session (\(r.code) \(r.err.prefix(200)))")
        r = t.run(["workspace", "start", "peerws"], timeout: 90)
        var back: Int32?
        check(r.code == 0 && t.waitFor(15) { back = held("gm"); return back != nil && recordOf(back!)?["sessionId"] as? String == id14 }
              && !(t.json(["sessions", "@mac"], [SessionRow].self) ?? []).contains { $0.name == "peerws" },
              "AF14 the next start resumes gm — the same conversation, no fresh program (\(r.code) \(r.err.prefix(200)))")
        t.run(["workspace", "manager", "stop", "peerws"], timeout: 60)
    } else {
        check(false, "AF14 gm runs after AF9")
    }
}
