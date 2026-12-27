import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host`, 861 — a terminal's handoff (`AGENT_HOST_HANDOFF`) with a FAKE handoff program (it logs its argv and
// prints the convention's JSON) and the suite's fake claude. The handoff's `path` names a folder holding a `claude` that
// records its environment and exec's the suite's fake claude — so the PATH prepend, the variables and the one prompt are
// all seen from the program itself. Never a real app, never the real claude.
//
//  HO1. doz hold claude -d from a terminal that hands off: prepare, then connect with the program's pid; the program gets
//       the variables, the folder first on its PATH, AGENT_HOST_HANDOFF_FILE, the injected mark, --model, ONE prompt
//  HO2. the record keeps the names, never a value; the file is 0600 and holds the values
//  HO3. a restart applies it again from the file (no prepare)
//  HO4. --fenced: not asked, said ("fenced: not connected")
//  HO5. the handoff fails: started all the same, said
//  HO6. a handoff naming PATH: refused whole, started without it, said
//  HO7. mac.terminal_handoff off: not asked
//  HO8. unhold: the file goes with the record
//  HO9. a plain re-open (the session ended, `doz run @mac` of its name from a terminal WITHOUT a handoff): none — no
//       record, no file, no variables (an earlier open's handoff is never carried)
//  HO10. held WITHOUT a handoff, attached from a terminal that hands off: the hint, and ONE connect with its pid (no
//        prepare) — the app shows it; its record stays without (no handoff, no file, startedWithHandoff false)
//  HO11. attached again: the hint again, connected again — nothing made it look handed off
//  HO12. Ctrl-] r there: restarted with this terminal's handoff, startedWithHandoff true (and HO2: true for ho1)
//  HO13. doz hold --list --json: startedWithHandoff on its rows (false for one held without)
//  HO14. doz hold claude --restart-connected -d from a terminal WITHOUT a handoff: not restarted, said; same pid
//  HO15. …from one that hands off: restarted with its handoff (prepare, then connect), startedWithHandoff true, the
//        program has AGENT_HOST_HANDOFF_FILE; again: not restarted ("already started with"), same pid
//  HO16. doz hold agy --restart-connected from one that hands off (a fake agy): restarted with its handoff, still full
//        screen ("altScreenMode":"always" in its ONE --settings), its conversation continued (-c), Remote Control again
let fakeHandoff = #"""
#!/bin/sh
printf '%s ' "$@" >> '@LOG@'; echo >> '@LOG@'
mode=$(cat '@MODE@' 2>/dev/null)
case "$mode" in fail) echo "not in one of its terminals" >&2; exit 1 ;; bad) printf '{"v":1,"label":"Bad","env":{"PATH":"/evil"}}'; exit 0 ;; esac
case "$1" in
  prepare) printf '{"v":1,"label":"Fake App · workspace \\"w\\"","env":{"FAKEAPP":"1","FAKEAPP_SOCKET":"/fake/socket-value"},"path":["@PATHDIR@"],"prompt":"FAKE BRIEFING\\nline 2","promptInjectedVariable":"FAKEAPP_INJECTED","argv":["--model","opus"],"connected":false}' ;;
  connect) printf '{"v":1,"label":"Fake App · workspace \\"w\\"","env":{"FAKEAPP":"1","FAKEAPP_SOCKET":"/fake/socket-value"},"path":["@PATHDIR@"],"prompt":"FAKE BRIEFING\\nline 2","promptInjectedVariable":"FAKEAPP_INJECTED","argv":[],"connected":true}' ;;
  *) exit 2 ;;
esac
"""#

let handoffClaudeShim = #"""
#!/bin/sh
env > env.log
printf '%s\n' "$@" > argv.log
exec '@REAL@' "$@"
"""#

func cliHostHandoffRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    print("cli: a terminal's handoff (AGENT_HOST_HANDOFF) — a fake handoff, the fake claude")
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: realPath(root.path)).appendingPathComponent("handoff")
    let pathDir = dir.appendingPathComponent("app-bin")
    try? fm.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let log = dir.appendingPathComponent("handoff.log").path
    let mode = dir.appendingPathComponent("mode").path
    let exe = dir.appendingPathComponent("app-handoff").path
    try? fakeHandoff.replacingOccurrences(of: "@LOG@", with: log).replacingOccurrences(of: "@MODE@", with: mode)
        .replacingOccurrences(of: "@PATHDIR@", with: pathDir.path).write(toFile: exe, atomically: true, encoding: .utf8)
    chmod(exe, 0o755)
    let realClaude = URL(fileURLWithPath: realPath(root.path)).appendingPathComponent("bin/claude").path
    try? handoffClaudeShim.replacingOccurrences(of: "@REAL@", with: realClaude)
        .write(toFile: pathDir.appendingPathComponent("claude").path, atomically: true, encoding: .utf8)
    chmod(pathDir.appendingPathComponent("claude").path, 0o755)
    func folder(_ s: String) -> URL {
        let d = dir.appendingPathComponent(s)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func read(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "" }
    func calls() -> [String] { read(log).split(separator: "\n").map(String.init) }
    func rows() -> [SessionRow] { t.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }
    func hold(_ f: String, _ extra: [String] = []) -> CLIRun {
        try? fm.removeItem(atPath: log)
        t.env["AGENT_HOST_HANDOFF"] = exe
        defer { t.env["AGENT_HOST_HANDOFF"] = nil }
        let r = t.run(["hold", "claude", "--in", folder(f).path, "-d"] + extra, timeout: 60)
        if r.code == 0 { started(f + "-claude") }
        return r
    }
    func envOf(_ f: String) -> [String: String] {
        var e: [String: String] = [:]
        for l in read(folder(f).appendingPathComponent("env.log").path).split(separator: "\n") {
            if let i = l.firstIndex(of: "=") { e[String(l[..<i])] = String(l[l.index(after: i)...]) }
        }
        return e
    }
    func argvOf(_ f: String) -> [String] { read(folder(f).appendingPathComponent("argv.log").path).components(separatedBy: "\n").dropLast().map { $0 } }
    let store = root
    func file(_ s: String) -> String { store.appendingPathComponent("mac-sessions/handoff/\(s).json").path }
    // No conversation id learned (the fake claude writes no pid file here): a restart starts it fresh, as asked.
    for f in ["ho1", "ho4", "ho5", "ho6", "ho7", "ho9"] { fm.createFile(atPath: folder(f).appendingPathComponent("no-pidfile").path, contents: Data()) }

    // HO1
    var r = hold("ho1")
    let s1 = "ho1-claude"
    check(r.code == 0 && t.waitFor(10) { !read(folder("ho1").appendingPathComponent("env.log").path).isEmpty }, "HO1 doz hold claude from a terminal that hands off: started (\(r.code) \(r.err.prefix(200)))")
    let c = calls()
    let pid = row(s1)?.pid
    check(c.first?.hasPrefix("prepare --session \(s1) --program claude --folder ") == true, "HO1 …prepare first (\(c))")
    check(c.count == 2 && pid != nil && c[1].hasPrefix("connect --session \(s1) --pid \(pid!)"), "HO1 …then connect with the program's pid (\(c), \(pid.map(String.init) ?? "-"))")
    check(r.err.contains("connected to Fake App"), "HO1 …said (\(r.err.prefix(300)))")
    let e = envOf("ho1")
    check(e["FAKEAPP"] == "1" && e["FAKEAPP_SOCKET"] == "/fake/socket-value", "HO1 …its variables")
    check(e["PATH"]?.hasPrefix(pathDir.path + ":") == true, "HO1 …the app's folder first on its PATH (\(e["PATH"] ?? "-"))")
    check(e["AGENT_HOST_HANDOFF_FILE"] == file(s1), "HO1 …AGENT_HOST_HANDOFF_FILE (\(e["AGENT_HOST_HANDOFF_FILE"] ?? "-"))")
    check(e["FAKEAPP_INJECTED"] == "1", "HO1 …the injected mark")
    check(e["AGENT_HOST_HANDOFF"] == nil && e["CLAUDECODE"] == nil, "HO1 …never the terminal's own handoff variable, never CLAUDECODE")
    let a = argvOf("ho1")
    // argv.log is one argument a line: the prompt's own newline splits it.
    check(a.filter { $0 == "--append-system-prompt" }.count == 1 && a.firstIndex(of: "--append-system-prompt").map { a[$0 + 1] == "FAKE BRIEFING" && a[$0 + 2] == "line 2" } == true,
          "HO1 …ONE prompt with the briefing (\(a))")
    check(a.firstIndex(of: "--model").map { a[$0 + 1] == "opus" } == true, "HO1 …--model opus")
    // HO2
    let records = read(store.appendingPathComponent("mac-sessions/sessions.json").path)
    check(row(s1)?.handoff?.names == ["FAKEAPP", "FAKEAPP_SOCKET"] && row(s1)?.handoff?.label.hasPrefix("Fake App") == true, "HO2 the record keeps the names (\(row(s1)?.handoff?.names ?? []))")
    check(!records.contains("socket-value") && !records.contains("FAKE BRIEFING"), "HO2 …never a value, never the prompt")
    check(row(s1)?.argv?.contains("--model") == false, "HO2 …the recorded command is the person's (\(row(s1)?.argv ?? []))")
    check(row(s1)?.startedWithHandoff == true, "HO2 …startedWithHandoff true (\(row(s1)?.startedWithHandoff.map(String.init) ?? "-"))")
    var st = stat()
    check(stat(file(s1), &st) == 0 && (st.st_mode & 0o777) == 0o600 && read(file(s1)).contains("socket-value"), "HO2 the file: 0600, the values")
    // HO3
    try? fm.removeItem(at: folder("ho1").appendingPathComponent("env.log"))
    try? fm.removeItem(atPath: log)
    r = t.run(["sessions", "restart", "@mac", s1, "-d", "--yes"], timeout: 60)
    check(r.code == 0 && t.waitFor(10) { envOf("ho1")["FAKEAPP_SOCKET"] == "/fake/socket-value" }, "HO3 a restart applies it again from its file (\(r.code) \(r.err.prefix(200)))")
    check(calls().isEmpty, "HO3 …the terminal's program is not asked (\(calls()))")
    check(argvOf("ho1").filter { $0 == "--append-system-prompt" }.count == 1, "HO3 …still one prompt")
    // HO4
    r = hold("ho4", ["--fenced"])
    check(r.err.contains("fenced: not connected") && calls().isEmpty, "HO4 --fenced: not asked, said (\(r.code) \(r.err.prefix(300)))")
    // HO5
    try? "fail".write(toFile: mode, atomically: true, encoding: .utf8)
    r = hold("ho5")
    check(r.code == 0 && r.err.contains("not connected") && r.err.contains("not in one of its terminals"), "HO5 the handoff fails: started all the same, said (\(r.code) \(r.err.prefix(300)))")
    // Without the handoff its folder is not on the PATH: the suite's fake claude runs, not the recording one.
    check(t.waitFor(10) { row("ho5-claude").map { !$0.ended } == true } && row("ho5-claude")?.handoff == nil && envOf("ho5").isEmpty, "HO5 …without it")
    // HO6
    try? "bad".write(toFile: mode, atomically: true, encoding: .utf8)
    r = hold("ho6")
    check(r.code == 0 && r.err.contains("PATH"), "HO6 a handoff naming PATH: refused whole, said (\(r.code) \(r.err.prefix(300)))")
    check(row("ho6-claude")?.handoff == nil, "HO6 …started without it")
    try? fm.removeItem(atPath: mode)
    // HO7
    t.run(["config", "set", "mac.terminal_handoff", "off"])
    r = hold("ho7")
    check(r.code == 0 && calls().isEmpty && row("ho7-claude")?.handoff == nil, "HO7 mac.terminal_handoff off: not asked (\(calls()))")
    t.run(["config", "unset", "mac.terminal_handoff"])
    // HO8
    r = t.run(["unhold", "claude", "--in", folder("ho1").path, "--yes"], timeout: 60)
    check(r.code == 0 && !fm.fileExists(atPath: file(s1)) && row(s1) == nil, "HO8 unhold: the file goes with the record (\(r.code) \(r.err.prefix(200)))")
    // HO9
    let s9 = "ho9-claude"
    r = hold("ho9")
    check(r.code == 0 && row(s9)?.handoff != nil && fm.fileExists(atPath: file(s9)), "HO9 held with a handoff (\(r.code) \(r.err.prefix(200)))")
    r = t.run(["sessions", "end", "@mac", s9, "--yes"], timeout: 30)
    check(r.code == 0 && t.waitFor(10) { row(s9)?.ended == true } && fm.fileExists(atPath: file(s9)),
          "HO9 ended: its record and file kept (\(r.code) \(r.err.prefix(200)) \(row(s9).map { "\($0.ended)" } ?? "no row"))")
    try? fm.removeItem(at: folder("ho9").appendingPathComponent("env.log")); try? fm.removeItem(atPath: log)
    // `doz run @mac` under the same name, from a terminal without a handoff (the claude found first records its env).
    r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s9, "--folder", folder("ho9").path, "--", pathDir.appendingPathComponent("claude").path],
              timeout: 60)
    check(r.code == 0 && t.waitFor(10) { !envOf("ho9").isEmpty }, "HO9 re-opened without a handoff (\(r.code) \(r.err.prefix(300)))")
    check(row(s9)?.handoff == nil, "HO9 …no handoff on its record (\(row(s9)?.handoff?.label ?? "none"))")
    check(!fm.fileExists(atPath: file(s9)), "HO9 …its old file removed")
    check(envOf("ho9")["FAKEAPP_SOCKET"] == nil && envOf("ho9")["AGENT_HOST_HANDOFF_FILE"] == nil && calls().isEmpty,
          "HO9 …no variables from the earlier open, no AGENT_HOST_HANDOFF_FILE, nothing asked")
    // HO10
    let s10 = "ho10-claude"
    fm.createFile(atPath: folder("ho10").appendingPathComponent("no-pidfile").path, contents: Data())
    r = t.run(["hold", "claude", "--in", folder("ho10").path, "-d"], timeout: 60)
    if r.code == 0 { started(s10) }
    check(r.code == 0 && t.waitFor(10) { row(s10).map { !$0.ended } == true } && row(s10)?.handoff == nil && row(s10)?.startedWithHandoff == false,
          "HO10 held without a handoff: startedWithHandoff false (\(r.code) \(r.err.prefix(200)) \(row(s10)?.startedWithHandoff.map(String.init) ?? "-"))")
    func attachFromApp(_ label: String, then: ((PTYClient) -> Void)? = nil) -> (calls: [String], text: String) {
        try? fm.removeItem(atPath: log)
        t.env["AGENT_HOST_HANDOFF"] = exe
        defer { t.env["AGENT_HOST_HANDOFF"] = nil }
        guard let c = try? PTYClient(t, ["attach", "@mac", s10]) else { check(false, "\(label) attach did not start"); return ([], "") }
        _ = t.waitFor(10) { calls().contains { $0.hasPrefix("connect ") } }
        _ = c.wait(5) { $0.text.contains("started without") }
        if let then { then(c) } else {
            c.type(byte: 0x1D); c.type(byte: 0x1D)
            _ = c.exited(within: 5)
        }
        let text = c.text
        c.close()
        return (calls(), text)
    }
    let pid10 = row(s10)?.pid
    var seen = attachFromApp("HO10")
    check(seen.text.contains("started without this terminal's handoff"), "HO10 attached from a terminal that hands off: the hint (\(seen.text.suffix(300)))")
    check(seen.calls.count == 1 && pid10 != nil && seen.calls[0].hasPrefix("connect --session \(s10) --pid \(pid10!)"),
          "HO10 …ONE connect with its pid, no prepare (\(seen.calls))")
    check(row(s10)?.handoff == nil && row(s10)?.startedWithHandoff == false && !fm.fileExists(atPath: file(s10)),
          "HO10 …its record stays without: no handoff, no file, startedWithHandoff false")
    check(envOf("ho10").isEmpty, "HO10 …nothing reached the running program (its own claude, not the recording one)")
    // HO11
    seen = attachFromApp("HO11")
    check(seen.text.contains("started without this terminal's handoff") && seen.calls.count == 1 && seen.calls[0].hasPrefix("connect --session \(s10) "),
          "HO11 attached again: the hint again, connected again (\(seen.calls))")
    // HO12
    seen = attachFromApp("HO12") { c in
        c.type(byte: 0x1D); usleep(500_000); c.type("r"); usleep(300_000); c.type("y")     // r asks; y restarts
        _ = t.waitFor(15) { row(s10)?.startedWithHandoff == true }
        c.type(byte: 0x1D); c.type(byte: 0x1D)
        _ = c.exited(within: 5)
    }
    check(row(s10)?.startedWithHandoff == true && row(s10)?.handoff?.label.hasPrefix("Fake App") == true && fm.fileExists(atPath: file(s10)),
          "HO12 Ctrl-] r: restarted with this terminal's handoff, startedWithHandoff true (\(seen.calls), \(row(s10)?.startedWithHandoff.map(String.init) ?? "-"))")
    check(t.waitFor(10) { envOf("ho10")["AGENT_HOST_HANDOFF_FILE"] == file(s10) }, "HO12 …its program has AGENT_HOST_HANDOFF_FILE")
    // HO13
    let s13 = "ho13-claude"
    fm.createFile(atPath: folder("ho13").appendingPathComponent("no-pidfile").path, contents: Data())
    r = t.run(["hold", "claude", "--in", folder("ho13").path, "-d"], timeout: 60)
    if r.code == 0 { started(s13) }
    _ = t.waitFor(10) { row(s13).map { !$0.ended } == true }
    r = t.run(["hold", "--list", "--json", "--in", folder("ho13").path])
    let listed = (try? JSONSerialization.jsonObject(with: Data(r.out.utf8))) as? [[String: Any]]
    check(r.code == 0 && listed?.first { $0["session"] as? String == s13 }?["startedWithHandoff"] as? Bool == false,
          "HO13 doz hold --list --json: startedWithHandoff on its rows (\(r.code) \(r.out.prefix(300)))")
    // HO14
    let pid13 = row(s13)?.pid
    r = t.run(["hold", "claude", "--in", folder("ho13").path, "--restart-connected", "-d"], timeout: 60)
    check(r.code == 0 && r.err.contains("not restarted") && row(s13)?.pid == pid13 && row(s13)?.startedWithHandoff == false,
          "HO14 --restart-connected without a handoff: not restarted, said, same pid (\(r.code) \(r.err.prefix(300)))")
    // HO15
    r = hold("ho13", ["--restart-connected"])
    let c15 = calls()
    check(r.code == 0 && t.waitFor(15) { row(s13)?.startedWithHandoff == true } && row(s13)?.pid != pid13,
          "HO15 --restart-connected from a terminal that hands off: restarted, startedWithHandoff true (\(r.code) \(r.err.prefix(300)))")
    check(c15.first?.hasPrefix("prepare --session \(s13) ") == true && c15.contains { $0.hasPrefix("connect --session \(s13) ") },
          "HO15 …prepare, then connect (\(c15))")
    check(t.waitFor(10) { envOf("ho13")["AGENT_HOST_HANDOFF_FILE"] == file(s13) }, "HO15 …its program has AGENT_HOST_HANDOFF_FILE")
    let pid15 = row(s13)?.pid
    r = hold("ho13", ["--restart-connected"])
    check(r.code == 0 && r.err.contains("already started with") && row(s13)?.pid == pid15,
          "HO15 …again: not restarted, said, same pid (\(r.code) \(r.err.prefix(300)))")
    // HO16 (928): agy restarted connected keeps full screen.
    let agyBin = URL(fileURLWithPath: realPath(root.path)).appendingPathComponent("bin/agy").path
    if !fm.fileExists(atPath: agyBin) {
        try? fakeAgy.write(toFile: agyBin, atomically: true, encoding: .utf8)
        chmod(agyBin, 0o755)
    }
    let s16 = "ho16-agy"
    r = t.run(["hold", "agy", "--in", folder("ho16").path, "-d"], timeout: 60)
    if r.code == 0 { started(s16) }
    _ = t.waitFor(10) { row(s16)?.status?.state == .idle }
    let pid16 = row(s16)?.pid
    try? fm.removeItem(atPath: log)
    t.env["AGENT_HOST_HANDOFF"] = exe
    r = t.run(["hold", "agy", "--in", folder("ho16").path, "--restart-connected", "-d"], timeout: 60)
    t.env["AGENT_HOST_HANDOFF"] = nil
    let agyStarts = read(folder("ho16").appendingPathComponent("starts.log").path).components(separatedBy: "---\n").filter { !$0.isEmpty }
        .map { $0.split(separator: "\n").map(String.init) }
    let last16 = agyStarts.last ?? []
    check(r.code == 0 && t.waitFor(15) { row(s16)?.startedWithHandoff == true } && row(s16)?.pid != pid16 && agyStarts.count == 2,
          "HO16 doz hold agy --restart-connected: restarted with this terminal's handoff (\(r.code) \(r.err.prefix(300)))")
    check(last16.contains { $0.contains(#""altScreenMode":"always""#) } && last16.filter { $0 == "--settings" }.count == 1 && last16.contains("-c"),
          "HO16 …still full screen, one --settings, its conversation continued (\(last16))")
    check(last16.last == "--remote-control", "HO16 …and Remote Control added again (agent.agy_remote_control, the default) (\(last16))")
    for s in ["ho4-claude", "ho5-claude", "ho6-claude", "ho7-claude", "ho9-claude", "ho10-claude", "ho13-claude", s16] {
        t.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30)
    }
}
