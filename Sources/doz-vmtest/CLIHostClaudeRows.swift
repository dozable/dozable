import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host`, 790c — Claude Code agents watched by their screens, with a FAKE claude (its own bin folder, named
// `claude`) that draws whatever its folder's `show` file holds (the fixtures in Tests/Fixtures/claude-screens/) and
// records every line typed into it (`typed.log`). The daemon's watch runs fast for the test: DOZ_TEST_CLAUDE_WATCH_GRACE=1,
// DOZ_TEST_CLAUDE_WATCH_INTERVAL=0.5 (guarded runs only).
//
//  CW1. its footer says "bypass permissions on", its command nothing: recorded "bypass: from its screen" (F6)
//  CW2. Remote Control disconnected, idle: /remote-control typed exactly once, and said; it stays one (10 minutes)
//  CW3. Remote Control disconnected but working, or with unsent text: nothing typed
//  CW4. mac.remote_control off: nothing typed; the mark still shows
//  CW5. the trust question: a mark, nothing typed
//  CW6. account trouble on screen (kept): waiting for you, in this Mac's Needs you; the error gone: it clears; again, then
//       killed: not restarted
//  CW7. F9: Claude's bypass question at its start (kept): waiting for you with why, in this Mac's Needs you, a mark,
//       nothing typed; answered (its screen moves on): it clears
//  CW8. 791m: Claude's first-run "Security notes … Press enter to continue" (kept): waiting for you with why, in this
//       Mac's Needs you, nothing typed; answered: it clears
//  CW9. 792 pre-trust: each No-fence claude's folder marked trusted in a SCRATCH .claude.json (DOZ_TEST_CLAUDE_JSON), its
//       other keys kept; in Done for you
//  CW10. agent.pre_trust false: not written; the trust question waits; `sessions answer @mac S trust` types its answer
//  CW11. an answer the screen does not ask for (bypass on the trust question): refused, nothing typed
//  CW12. 928: agent.claude_remote_control (on by default), a claude whose command has no --remote-control: the flag at
//        the end of its start, not in its saved command; Remote Control disconnected, idle: /remote-control typed (the
//        flag added at its start counts as asked)
//  CW13. agent.claude_remote_control false: not added; disconnected, idle: nothing typed (not asked)
let fakeClaudeScreen = #"""
#!/bin/sh
printf '%s\n' "$@" > argv.log
exec 3<&0
cat <&3 >> typed.log &
last=""
while :; do
  if [ -f show ]; then cur=$(cat show); if [ "$cur" != "$last" ]; then printf '\033[2J\033[H'; cat show; last="$cur"; fi; fi
  sleep 0.2
done
"""#

func cliHostClaudeRows(_ t: CLIHarness, root: URL, binary: String, started: (String) -> Void) {
    print("cli: Claude Code agents watched by their screens (a fake claude)")
    let fm = FileManager.default
    let bin = root.appendingPathComponent("screen-bin")
    try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let claude = bin.appendingPathComponent("claude").path
    try? fakeClaudeScreen.write(toFile: claude, atomically: true, encoding: .utf8)
    chmod(claude, 0o755)
    let fixtures = URL(fileURLWithPath: "Tests/Fixtures/claude-screens").standardizedFileURL
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent("cw-" + s).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func show(_ s: String, _ fixture: String) {
        try? fm.removeItem(at: folder(s).appendingPathComponent("show.new"))
        try? fm.copyItem(at: fixtures.appendingPathComponent(fixture + ".txt"), to: folder(s).appendingPathComponent("show.new"))
        rename(folder(s).appendingPathComponent("show.new").path, folder(s).appendingPathComponent("show").path)
    }
    func typed(_ s: String) -> [String] {
        ((try? String(contentsOf: folder(s).appendingPathComponent("typed.log"), encoding: .utf8)) ?? "")
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init).filter { !$0.isEmpty }
    }
    func rows() -> [SessionRow] { t.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }
    func run(_ s: String, fixture: String, keep: Bool = false) -> CLIRun {
        show(s, fixture)
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path] + (keep ? ["--keep"] : [])
                      + ["--", claude, "--remote-control", s], timeout: 60)
        if r.code == 0 { started(s) }
        return r
    }
    // The daemon again, its watch fast.
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    t.env["DOZ_TEST_CLAUDE_WATCH_GRACE"] = "1"
    t.env["DOZ_TEST_CLAUDE_WATCH_INTERVAL"] = "0.5"
    // 792: pre-trust writes only into this scratch file (a test never reaches ~/.claude.json).
    let claudeJSON = root.appendingPathComponent("scratch-claude.json").resolvingSymlinksInPath()
    try? #"{"numStartups": 3, "theme": "dark", "projects": {"/elsewhere": {"allowedTools": ["Bash"]}}}"#.write(to: claudeJSON, atomically: true, encoding: .utf8)
    t.env["DOZ_TEST_CLAUDE_JSON"] = claudeJSON.path
    defer { t.env["DOZ_TEST_CLAUDE_WATCH_GRACE"] = nil; t.env["DOZ_TEST_CLAUDE_WATCH_INTERVAL"] = nil; t.env["DOZ_TEST_CLAUDE_JSON"] = nil }

    // CW1
    var r = run("cwa", fixture: "idle-bypass")
    check(r.code == 0 && t.waitFor(12) { row("cwa")?.bypassFrom == "bypass: from its screen" },
          "CW1 the footer's bypass is recorded: \(row("cwa")?.bypassFrom ?? "nil") (\(r.code) \(r.err.prefix(120)))")
    check(t.run(["sessions", "@mac"]).out.contains("bypass: from its screen"), "CW1 …and shown")

    // CW2
    show("cwa", "rc-disconnected")
    check(t.waitFor(12) { typed("cwa").contains("/remote-control") }, "CW2 Remote Control disconnected, idle: /remote-control typed (\(typed("cwa")))")
    let log = (try? String(contentsOf: DozableStore(root: root).logFile, encoding: .utf8)) ?? ""
    check(log.contains("session cwa on this Mac: Remote Control disconnected — /remote-control typed"), "CW2 …and said")
    check(t.waitFor(6) { row("cwa")?.claudeMarks?.contains { $0.hasPrefix("Remote Control turned back on") } == true }, "CW2 …a mark (\(row("cwa")?.claudeMarks ?? []))")
    Thread.sleep(forTimeInterval: 3)
    check(typed("cwa").filter { $0 == "/remote-control" }.count == 1, "CW2 …once: the next waits 10 minutes (\(typed("cwa")))")

    // CW3
    r = run("cwb", fixture: "working")
    Thread.sleep(forTimeInterval: 1)
    let working = try? String(contentsOf: fixtures.appendingPathComponent("working.txt"), encoding: .utf8)
    try? (working ?? "").replacingOccurrences(of: "⏺ Reading the tests", with: "Remote Control disconnected.")
        .write(to: folder("cwb").appendingPathComponent("show"), atomically: true, encoding: .utf8)
    Thread.sleep(forTimeInterval: 4)
    check(r.code == 0 && typed("cwb").isEmpty, "CW3 Remote Control disconnected while it works: nothing typed (\(typed("cwb")))")
    let unsent = try? String(contentsOf: fixtures.appendingPathComponent("unsent-input.txt"), encoding: .utf8)
    try? ("Remote Control disconnected.\n" + (unsent ?? "")).write(to: folder("cwb").appendingPathComponent("show"), atomically: true, encoding: .utf8)
    Thread.sleep(forTimeInterval: 4)
    check(typed("cwb").isEmpty, "CW3 …nor with unsent text in its prompt (\(typed("cwb")))")

    // CW4
    t.run(["config", "set", "mac.remote_control", "off"])
    r = run("cwc", fixture: "rc-disconnected")
    Thread.sleep(forTimeInterval: 5)
    check(r.code == 0 && typed("cwc").isEmpty, "CW4 mac.remote_control off: nothing typed (\(typed("cwc")))")
    check(row("cwc")?.claudeMarks?.contains("Remote Control disconnected") == true, "CW4 …the mark still shows (\(row("cwc")?.claudeMarks ?? []))")

    // CW5 (the screen changed first: once it no longer says disconnected, reconnect is the default again)
    show("cwc", "trust")
    check(t.waitFor(8) { row("cwc")?.claudeMarks?.contains { $0.contains("trust its folder") } == true }, "CW5 the trust question is a mark")
    t.run(["config", "unset", "mac.remote_control"])
    Thread.sleep(forTimeInterval: 2)
    check(typed("cwc").isEmpty, "CW5 …never answered (\(typed("cwc")))")

    // CW12 (928): Remote Control added at its start by agent.claude_remote_control (the default) counts as asked.
    func argvOf(_ s: String) -> [String] {
        ((try? String(contentsOf: folder(s).appendingPathComponent("argv.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    func plain(_ s: String, fixture: String) -> CLIRun {
        show(s, fixture)
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path, "--", claude], timeout: 60)
        if r.code == 0 { started(s) }
        return r
    }
    r = plain("cwr", fixture: "idle-placeholder")
    check(r.code == 0 && t.waitFor(10) { argvOf("cwr").last == "--remote-control" }, "CW12 agent.claude_remote_control (the default): --remote-control at the end of its start (\(r.code) \(argvOf("cwr")))")
    check(row("cwr")?.argv?.contains("--remote-control") == false, "CW12 …not in its saved command (\(row("cwr")?.argv ?? []))")
    show("cwr", "rc-disconnected")
    check(t.waitFor(12) { typed("cwr").contains("/remote-control") }, "CW12 …Remote Control disconnected, idle: /remote-control typed — asked at its start (\(typed("cwr")))")
    t.run(["sessions", "end", "@mac", "cwr", "--yes"], timeout: 30)
    // CW13
    t.run(["config", "set", "agent.claude_remote_control", "false"])
    r = plain("cws", fixture: "rc-disconnected")
    check(r.code == 0 && t.waitFor(10) { fm.fileExists(atPath: folder("cws").appendingPathComponent("argv.log").path) } && !argvOf("cws").contains("--remote-control"),
          "CW13 agent.claude_remote_control false: not added (\(r.code) \(argvOf("cws")))")
    Thread.sleep(forTimeInterval: 5)
    check(typed("cws").isEmpty, "CW13 …disconnected, idle: nothing typed — not asked (\(typed("cws")))")
    t.run(["config", "unset", "agent.claude_remote_control"])
    t.run(["sessions", "end", "@mac", "cws", "--yes"], timeout: 30)

    // CW6
    r = run("cwd", fixture: "auth-expired", keep: true)
    check(r.code == 0 && t.waitFor(12) { row("cwd")?.keep?.waiting == "account" }, "CW6 account trouble on screen: a kept agent waits for you (\(row("cwd")?.keep?.waitingWhy ?? "nil"))")
    check((t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "account.trouble" && $0.source == "this Mac · cwd" },
          "CW6 …in this Mac's Needs you")
    check(typed("cwd").isEmpty, "CW6 …and nothing typed into it")
    show("cwd", "idle-bypass")
    check(t.waitFor(10) { row("cwd")?.keep?.waiting == nil }, "CW6 the error gone from its screen: it clears")
    show("cwd", "spent")
    check(t.waitFor(10) { row("cwd")?.keep?.waiting == "account" }, "CW6 a spent account: waiting again")
    let pid = row("cwd")?.pid
    if let p = pid { kill(pid_t(p), SIGKILL) }
    Thread.sleep(forTimeInterval: 4)
    check(row("cwd")?.ended == true, "CW6 …killed while waiting: not restarted (never retried)")

    // CW7
    r = run("cwe", fixture: "bypass-question", keep: true)
    check(r.code == 0 && t.waitFor(12) { row("cwe")?.keep?.waiting == "question" },
          "CW7 Claude's bypass question: a kept agent waits for you (\(row("cwe")?.keep?.waitingWhy ?? "nil"))")
    check(row("cwe")?.keep?.waitingWhy?.contains("Claude asks you to accept bypass permissions") == true, "CW7 …with why")
    check((t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "claude.question" && $0.source == "this Mac · cwe" },
          "CW7 …in this Mac's Needs you")
    check(row("cwe")?.claudeMarks?.contains { $0.contains("accept bypass permissions") } == true, "CW7 …a mark (\(row("cwe")?.claudeMarks ?? []))")
    Thread.sleep(forTimeInterval: 2)
    check(typed("cwe").isEmpty, "CW7 …never answered (\(typed("cwe")))")
    show("cwe", "idle-bypass")
    check(t.waitFor(10) { row("cwe")?.keep?.waiting == nil }, "CW7 answered in the agent: it clears")
    check(t.waitFor(5) { !(t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "claude.question" && $0.source == "this Mac · cwe" } },
          "CW7 …and leaves Needs you")

    // CW8
    r = run("cwf", fixture: "security-notes", keep: true)
    check(r.code == 0 && t.waitFor(12) { row("cwf")?.keep?.waiting == "question" },
          "CW8 the first-run security notes: a kept agent waits for you (\(row("cwf")?.keep?.waitingWhy ?? "nil"))")
    check(row("cwf")?.keep?.waitingWhy?.contains("security notes") == true, "CW8 …with why")
    check((t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "claude.question" && $0.source == "this Mac · cwf" },
          "CW8 …in this Mac's Needs you")
    Thread.sleep(forTimeInterval: 2)
    check(typed("cwf").isEmpty, "CW8 …never answered (\(typed("cwf")))")
    show("cwf", "idle-bypass")
    check(t.waitFor(10) { row("cwf")?.keep?.waiting == nil }, "CW8 answered in the agent: it clears")

    // CW9
    func claudeConfig() -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: claudeJSON))) as? [String: Any] ?? [:]
    }
    func trusted(_ s: String) -> Bool {
        let real = realpath(folder(s).path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? folder(s).path
        return (((claudeConfig()["projects"] as? [String: Any])?[real] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool) == true
    }
    let c9 = claudeConfig()
    check(trusted("cwa") && trusted("cwe") && c9["numStartups"] as? Int == 3 && c9["theme"] as? String == "dark"
          && ((c9["projects"] as? [String: Any])?["/elsewhere"] as? [String: Any])?["allowedTools"] as? [String] == ["Bash"],
          "CW9 pre-trust: each No-fence claude's folder trusted in the scratch .claude.json, every other key kept (\(c9.keys.sorted()))")
    let dfy = t.json(["daemon", "done-for-you"], DoneForYouList.self)?.entries ?? []
    check(dfy.contains { $0.act.hasPrefix("pre-trusted ") && $0.act.contains(" for Claude, for ") }, "CW9 …recorded in Done for you (\(dfy.map(\.act).prefix(3)))")

    // CW10
    t.run(["config", "set", "agent.pre_trust", "false"])
    r = run("cwg", fixture: "trust")
    check(r.code == 0 && !trusted("cwg"), "CW10 agent.pre_trust false: its folder is not written (\(r.code))")
    check(t.waitFor(8) { row("cwg")?.claudeMarks?.contains { $0.contains("trust its folder") } == true }, "CW10 …the trust question waits (a mark)")
    func typedRaw(_ s: String) -> String { (try? String(contentsOf: folder(s).appendingPathComponent("typed.log"), encoding: .utf8)) ?? "" }
    let before = typedRaw("cwg")
    r = t.run(["sessions", "answer", "@mac", "cwg", "trust", "--json"], timeout: 30)
    check(r.code == 0 && t.waitFor(5) { typedRaw("cwg").count > before.count },
          "CW10 …sessions answer @mac cwg trust types its answer (\(r.code) \(r.err.prefix(160)))")
    check((t.json(["daemon", "done-for-you"], DoneForYouList.self)?.entries ?? []).contains { $0.act.hasPrefix("answered trust to Claude in cwg") },
          "CW10 …recorded in Done for you")
    // CW11
    let typedBefore = typedRaw("cwg")
    r = t.run(["sessions", "answer", "@mac", "cwg", "bypass"], timeout: 30)
    Thread.sleep(forTimeInterval: 1)
    check(r.code != 0 && r.err.contains("it shows: Claude asks whether to trust the folder") && typedRaw("cwg") == typedBefore,
          "CW11 an answer the screen does not ask for: refused, nothing typed (\(r.code) \(r.err.prefix(160)))")
    t.run(["config", "unset", "agent.pre_trust"])

    for s in ["cwa", "cwb", "cwc", "cwd", "cwe", "cwf", "cwg"] {
        t.run(["sessions", "unkeep", "@mac", s], timeout: 30)
        t.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30)
    }
}
