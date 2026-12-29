import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host` — Antigravity (`agy`) held on this Mac, with a FAKE agy (the suite's bin folder, named `agy`): it
// records each start's argv (`starts.log`) and its AGY_CLI_OSC7501 (`osc.env`), asks the OSC 7501 query, reports
// `blocked:kind=auth` then — unless its argv's --settings trusts its folder — "Trust this folder?" as
// `blocked:kind=permission` and waits for Enter (`answers.log`), then idle; each line typed is a turn: working, then
// done (or `failed` for a line starting with "fail"), then idle. Never the real agy.
//
//  AG1. doz hold agy: bypassed (marked), its sandbox off, its folder trusted in the ONE --settings for that session (the
//       record keeps the command), AGY_CLI_OSC7501=on, the agent-sandbox capability; never blocked on its folder
//  AG2. a turn: wait --until done, then --until idle; `failed` is error
//  AG3. an attached terminal gets the program's text AND its OSC 7501 reports as written (a terminal host shows them)
//  AG1 also: full screen (altScreenMode always) in the one --settings; the record keeps the person's command.
//  AG4. agent.pre_trust false: blocked on "Trust this folder?"; answer bypass refused; answer trust types Enter; idle
//  AG7. agent.agy_full_screen false: no altScreenMode in the launch (inline)
//  AG5. restart adds -c; with a second agy running in the same folder it restarts fresh, said
//  AG6. --fenced keeps the same command (and the folder trusted)
//  928 — the built-in's own flags for an older plain-agy session, full screen on every start, Remote Control:
//  AG8. an old plain session (doz hold --session S -- agy), then doz hold agy -d: one line naming --restart-built-in,
//       nothing restarted, the saved command still agy
//  AG9. --restart-built-in: the start has the bypass, ONE --settings (sandbox off, full screen, trusted) and -c; the saved
//       command is the built-in's, marked bypassed, its source "the built-in agy"; again: nothing restarted (same pid)
//  AG10. the same on an ended session
//  AG11. a kept old session: upgraded by you it stays kept by you; with CLAUDECODE=1 no longer kept, said in Needs you,
//        and in Done for you
//  AG12. full screen after a keeper restart (and, below, after a fenced restart)
//  AG13. -- --settings '{"model":"m"}': one --settings, full screen; -- --settings f.json: refused with the alternative;
//        run @mac -- agy --settings f.json: the note
//  AG14. agent.agy_remote_control on (the default): --remote-control at the end of the start, not in the saved command, the
//        capability row on, a restart and a keeper restart add it again; false: not added (AG1–AG13 run with it false); fenced (below): added too
//  AG15. a fenced agy without --any-local-port: refused before anything starts, naming it; with it: its HOME is its own
//        agy home (the session's folder), its installation id copied in from yours, your agy settings byte-identical, the
//        start says what it still lacks (--keychain, Google's hosts)
let fakeAgy = #"""
#!/bin/sh
{ echo "---"; for a in "$@"; do printf '%s\n' "$a"; done; } >> starts.log
printf '%s\n' "${AGY_CLI_OSC7501:-unset}" > osc.env
printf '%s\n' "$HOME" > home.env
cat "$HOME/.gemini/antigravity-cli/installation_id" > iid.txt 2>/dev/null || echo none > iid.txt
st() { printf '\033]7501;%s\007' "$1"; }
stty raw -echo
printf '\033]7501;?\033\\'
ans=$(dd bs=1 count=8 2>/dev/null | od -An -c | tr -d ' \n')
stty sane
here=$(pwd -P)
st "state=blocked:kind=auth:app=antigravity:msg=$(printf 'Sign in required' | base64)"
sleep 0.3
if ! printf '%s' "$*" | grep -qF "\"$here\""; then
  printf '\033[2J\033[HTrust this folder?\r\n> Yes, trust this folder\r\n  No, exit\r\n'
  st "state=blocked:kind=permission:app=antigravity:msg=$(printf 'Trust this folder?' | base64)"
  IFS= read -r x
  echo answered >> answers.log
  printf '\033[2J\033[H'
fi
st "state=idle:app=antigravity"
echo "agy ready"
while IFS= read -r line; do
  echo "$line" >> typed.log
  st "state=working:app=antigravity"
  sleep 1
  echo "reply: $line"
  case "$line" in fail*) st "state=failed:app=antigravity" ;; *) st "state=done:app=antigravity:msg=$(printf ok | base64)" ;; esac
  sleep 1
  st "state=idle:app=antigravity"
done
"""#

func cliHostAgyRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    print("cli: Antigravity (agy) held on this Mac (a fake agy)")
    let fm = FileManager.default
    let bin = root.appendingPathComponent("bin")
    try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
    try? fakeAgy.write(to: bin.appendingPathComponent("agy"), atomically: true, encoding: .utf8)
    chmod(bin.appendingPathComponent("agy").path, 0o755)
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent(s).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: realPath(d.path))
    }
    func read(_ f: String, _ name: String) -> String { (try? String(contentsOf: folder(f).appendingPathComponent(name), encoding: .utf8)) ?? "" }
    func starts(_ f: String) -> [[String]] {
        read(f, "starts.log").components(separatedBy: "---\n").filter { !$0.isEmpty }
            .map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty } }
    }
    func rows() -> [SessionRow] { t.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }
    func hold(_ f: String, _ extra: [String] = []) -> CLIRun {
        let r = t.run(["hold", "agy", "--in", folder(f).path, "-d"] + extra, timeout: 60)
        if r.code == 0 { started(f + "-agy") }
        return r
    }
    let sandboxOff = #"{"altScreenMode":"always","enableTerminalSandbox":false"#
    // 928: Remote Control is on by default — off for AG1–AG13 (their launches end with -c); AG14 turns it back to the default.
    t.run(["config", "set", "agent.agy_remote_control", "false"])

    // AG1
    var r = hold("ag1")
    let s1 = "ag1-agy"
    check(r.code == 0 && t.waitFor(10) { row(s1)?.status?.state == .idle }, "AG1 doz hold agy: started, idle (\(r.code) \(r.err.prefix(160)) \(row(s1)?.status?.label ?? "-"))")
    let first = starts("ag1").last ?? []
    let here = folder("ag1").path
    check(first.prefix(2) == ["--dangerously-skip-permissions", "--settings"], "AG1 …permissions bypassed by its own flag (\(first))")
    check(first.count > 2 && first[2] == sandboxOff + #","trustedWorkspaces":["\#(here)"]}"#, "AG1 …full screen (altScreenMode always), its sandbox off and its folder trusted in the one --settings")
    check(first.filter { $0 == "--settings" }.count == 1, "AG1 …never two --settings")
    check(row(s1)?.argv?.contains { $0.contains("altScreenMode") } == false, "AG1 …the record keeps the command, not the full screen (\(row(s1)?.argv ?? []))")
    check(row(s1)?.argv?.contains { $0.contains("trustedWorkspaces") } == false, "AG1 …the record keeps the command, not the trust (\(row(s1)?.argv ?? []))")
    check(row(s1)?.bypassed == true && t.run(["sessions", "@mac"]).out.contains("permissions bypassed"), "AG1 …marked bypassed")
    check(read("ag1", "osc.env").trimmingCharacters(in: .whitespacesAndNewlines) == "on", "AG1 …AGY_CLI_OSC7501=on (\(read("ag1", "osc.env")))")
    check(read("ag1", "answers.log").isEmpty, "AG1 …never asked about its folder")
    check(row(s1)?.capabilities?.contains { $0.id == "agent-sandbox" && $0.state == "off" } == true, "AG1 …its capabilities say its own sandbox is off")
    check(r.out.contains("pre-trusted") || r.err.contains("pre-trusted"), "AG1 …the pre-trust is said (\(r.err.prefix(200)))")

    // AG2
    r = t.run(["sessions", "send", "@mac", s1, "--text", "hello", "--enter"], timeout: 30)
    check(r.code == 0 && t.run(["sessions", "wait", "@mac", s1, "--until", "done", "--timeout", "15"], timeout: 30).code == 0, "AG2 a turn: wait --until done")
    check(t.run(["sessions", "wait", "@mac", s1, "--until", "idle", "--timeout", "15"], timeout: 30).code == 0, "AG2 …then --until idle")
    t.run(["sessions", "send", "@mac", s1, "--text", "fail now", "--enter"], timeout: 30)
    check(t.run(["sessions", "wait", "@mac", s1, "--until", "error", "--timeout", "15"], timeout: 30).code == 0, "AG2 its failed is error")
    _ = t.run(["sessions", "wait", "@mac", s1, "--until", "idle", "--timeout", "15"], timeout: 30)

    // AG3
    do {
        let c = try PTYClient(t, ["attach", "@mac", s1])
        Thread.sleep(forTimeInterval: 1.5)
        t.run(["sessions", "send", "@mac", s1, "--text", "viewer", "--enter"], timeout: 30)
        check(c.wait(15) { $0.text.contains("reply: viewer") }, "AG3 an attached terminal sees its text")
        Thread.sleep(forTimeInterval: 1.5)
        check(c.text.contains("\u{1B}]7501;state="), "AG3 …and its OSC 7501 reports, as written")
        c.type(byte: 0x1D); c.type(byte: 0x1D)
        _ = c.exited(within: 5)
        c.close()
    } catch { check(false, "AG3 attach: \(error)") }

    // AG4
    t.run(["config", "set", "agent.pre_trust", "false"])
    r = hold("ag4")
    let s4 = "ag4-agy"
    check(r.code == 0 && t.waitFor(10) { row(s4)?.status?.state == .blocked && row(s4)?.status?.kind == .permission },
          "AG4 agent.pre_trust false: blocked on its folder (\(row(s4)?.status?.label ?? "-"))")
    check(starts("ag4").last?.contains { $0.contains("trustedWorkspaces") } == false, "AG4 …no folder trusted for it")
    check(starts("ag4").last?.contains { $0.contains(#""altScreenMode":"always""#) } == true, "AG4 …still full screen (pre-trust off)")
    r = t.run(["sessions", "answer", "@mac", s4, "bypass"], timeout: 30)
    check(r.code != 0 && read("ag4", "answers.log").isEmpty, "AG4 answer bypass: refused, nothing typed (\(r.code))")
    r = t.run(["sessions", "answer", "@mac", s4, "trust"], timeout: 30)
    check(r.code == 0 && t.waitFor(5) { !read("ag4", "answers.log").isEmpty }, "AG4 answer trust: typed (\(r.code) \(r.err.prefix(160)))")
    check(t.waitFor(10) { row(s4)?.status?.state == .idle }, "AG4 …and it starts (\(row(s4)?.status?.label ?? "-"))")
    t.run(["config", "unset", "agent.pre_trust"])

    // AG7: agent.agy_full_screen false: inline — no altScreenMode at all, the rest of the one --settings as before.
    t.run(["config", "set", "agent.agy_full_screen", "false"])
    r = hold("ag7")
    let s7 = "ag7-agy"
    check(r.code == 0 && t.waitFor(10) { row(s7)?.status?.state == .idle }, "AG7 agent.agy_full_screen false: started, idle (\(r.code) \(row(s7)?.status?.label ?? "-"))")
    let seven = starts("ag7").last ?? []
    check(!seven.isEmpty && !seven.contains { $0.contains("altScreenMode") }, "AG7 …no altScreenMode in the launch (\(seven))")
    check(seven.count > 2 && seven[2].hasPrefix(sandboxOff.replacingOccurrences(of: #""altScreenMode":"always","#, with: "")) && seven.filter { $0 == "--settings" }.count == 1,
          "AG7 …its sandbox off and its folder trusted in the one --settings (\(seven))")
    t.run(["config", "unset", "agent.agy_full_screen"])
    t.run(["sessions", "end", "@mac", s7, "--yes"], timeout: 30)

    // AG5
    r = t.run(["sessions", "restart", "@mac", s1, "--yes", "-d"], timeout: 60)
    check(r.code == 0 && starts("ag1").last?.last == "-c", "AG5 restart continues the folder's conversation: -c (\(starts("ag1").last ?? []))")
    check(starts("ag1").last?.filter { $0 == "--settings" }.count == 1, "AG5 …its folder trusted again, one --settings")
    r = t.run(["run", "@mac", "-d", "--unfenced", "--session", "ag1-b", "--folder", here, "--", "agy"], timeout: 60)
    if r.code == 0 { started("ag1-b") }
    _ = t.waitFor(10) { row("ag1-b")?.status?.state == .idle }
    r = t.run(["sessions", "restart", "@mac", s1, "--yes", "-d"], timeout: 60)
    check(r.code == 0 && starts("ag1").last?.contains("-c") == false && (r.out + r.err).contains("started fresh"),
          "AG5 …with a second agy in the folder: fresh, said (\(r.out.prefix(200)) \(r.err.prefix(200)))")
    t.run(["sessions", "end", "@mac", "ag1-b", "--yes"], timeout: 30)
    check(starts("ag1").last?.contains { $0.contains(#""altScreenMode":"always""#) } == true, "AG5 …full screen on the restart too (\(starts("ag1").last ?? []))")
    check(first.contains("--remote-control") == false, "AG14 agent.agy_remote_control false: not added (\(first))")

    cliHostAgyBuiltInRows(t, folder: folder, starts: starts, row: row, hold: hold, started: started)

    // AG6 (a fenced session in a test needs a scratch home; the daemon reads it at its start)
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    let fenceHome = URL(fileURLWithPath: root.path + "-agy-home").resolvingSymlinksInPath()
    try? fm.createDirectory(at: fenceHome, withIntermediateDirectories: true)
    let priorFenceHome = t.env["DOZ_TEST_FENCE_HOME"]
    t.env["DOZ_TEST_FENCE_HOME"] = fenceHome.path
    // The store's folder is closed to a fenced session: its folder lives beside it.
    let outside = URL(fileURLWithPath: root.path + "-agy").resolvingSymlinksInPath()
    // Its tools folder is the (scratch) home's ~/.local/bin, which a fenced program reads, as in make test-cli-fence.
    let outBin = fenceHome.appendingPathComponent(".local/bin"), six6 = outside.appendingPathComponent("ag6")
    try? fm.createDirectory(at: outBin, withIntermediateDirectories: true)
    try? fm.createDirectory(at: six6, withIntermediateDirectories: true)
    try? fakeAgy.write(to: outBin.appendingPathComponent("agy"), atomically: true, encoding: .utf8)
    chmod(outBin.appendingPathComponent("agy").path, 0o755)
    // AG15: a twin of your agy folder — what a fenced agy gets copied in, and what must stay byte-identical.
    let twinAgy = fenceHome.appendingPathComponent(".gemini/antigravity-cli")
    try? fm.createDirectory(at: twinAgy, withIntermediateDirectories: true)
    try? "twin-installation-id\n".write(to: twinAgy.appendingPathComponent("installation_id"), atomically: true, encoding: .utf8)
    let twinSettings = #"{"colorScheme":"dark"}"#
    try? twinSettings.write(to: twinAgy.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
    let priorPath = t.env["DOZ_TEST_MAC_PATH"]
    t.env["DOZ_TEST_MAC_PATH"] = outBin.path + ":" + (priorPath ?? "/usr/bin:/bin")
    defer {
        t.run(["sessions", "end", "@mac", "ag6-agy", "--yes"], timeout: 30)
        t.env["DOZ_TEST_FENCE_HOME"] = priorFenceHome; t.env["DOZ_TEST_MAC_PATH"] = priorPath
        try? fm.removeItem(at: fenceHome); try? fm.removeItem(at: outside)
    }
    // AG15: without --any-local-port a fenced agy is refused before anything starts.
    r = t.run(["hold", "agy", "--in", six6.path, "-d", "--fenced"], timeout: 60)
    check(r.code != 0 && r.err.contains("needs --any-local-port") && row("ag6-agy") == nil
          && !fm.fileExists(atPath: six6.appendingPathComponent("starts.log").path),
          "AG15 a fenced agy without --any-local-port: refused, nothing started (\(r.code) \(r.err.prefix(300)))")
    r = t.run(["hold", "agy", "--in", six6.path, "-d", "--fenced", "--any-local-port"], timeout: 60)
    let idle6 = t.waitFor(15) { row("ag6-agy")?.status?.state == .idle }
    let six = ((try? String(contentsOf: six6.appendingPathComponent("starts.log"), encoding: .utf8)) ?? "")
        .components(separatedBy: "---\n").last.map { $0.split(separator: "\n").map(String.init) } ?? []
    check(r.code == 0 && idle6 && six.prefix(2) == ["--dangerously-skip-permissions", "--settings"]
          && six.count > 2 && six[2].hasPrefix(sandboxOff), "AG6 --fenced: the same command (\(r.code) \(row("ag6-agy")?.status?.label ?? "-") \(six) \(idle6 ? "" : t.run(["sessions", "screen", "@mac", "ag6-agy"], timeout: 30).out.suffix(400)))")
    check(row("ag6-agy")?.capabilities?.contains { $0.id == "agent-sandbox" } == true, "AG6 …its sandbox off, the fence holds it")
    let home6 = ((try? String(contentsOf: six6.appendingPathComponent("home.env"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let iid6 = ((try? String(contentsOf: six6.appendingPathComponent("iid.txt"), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    check(home6.hasSuffix("/ag6-agy/" + MacAgyHome.folderName) && iid6 == "twin-installation-id",
          "AG15 …its HOME is its own agy home, your installation id copied in (\(home6) \(iid6))")
    check((try? String(contentsOf: twinAgy.appendingPathComponent("settings.json"), encoding: .utf8)) == twinSettings,
          "AG15 …your agy settings byte-identical")
    check(r.err.contains("--keychain") && r.err.contains("site:daily-cloudcode-pa.googleapis.com"),
          "AG15 …the start says what it still lacks (\(r.err.suffix(500)))")
    func sixStarts() -> [[String]] {
        ((try? String(contentsOf: six6.appendingPathComponent("starts.log"), encoding: .utf8)) ?? "").components(separatedBy: "---\n").filter { !$0.isEmpty }
            .map { $0.split(separator: "\n").map(String.init) }
    }
    // AG12 (928): a fenced restart starts it full screen again.
    r = t.run(["sessions", "restart", "@mac", "ag6-agy", "--yes", "-d"], timeout: 60)
    check(r.code == 0 && t.waitFor(15) { sixStarts().count >= 2 } && sixStarts().last?.contains { $0.contains(#""altScreenMode":"always""#) } == true
          && sixStarts().last?.filter { $0 == "--settings" }.count == 1,
          "AG12 a fenced restart: full screen again, one --settings (\(r.code) \(r.err.prefix(200)) \(sixStarts().last ?? []))")
    // AG14 (928): fenced — Remote Control added too (the owner), by default.
    t.run(["config", "unset", "agent.agy_remote_control"])
    let f14 = outside.appendingPathComponent("ag14f")
    try? fm.createDirectory(at: f14, withIntermediateDirectories: true)
    r = t.run(["hold", "agy", "--in", f14.path, "-d", "--fenced", "--any-local-port"], timeout: 60)
    _ = t.waitFor(15) { row("ag14f-agy")?.status?.state == .idle }
    let fourteenF = ((try? String(contentsOf: f14.appendingPathComponent("starts.log"), encoding: .utf8)) ?? "").components(separatedBy: "---\n").last ?? ""
    check(r.code == 0 && fourteenF.split(separator: "\n").last == "--remote-control",
          "AG14 fenced: Remote Control added too (\(r.code) \(r.err.prefix(300)) \(fourteenF.prefix(300)))")
    check(row("ag14f-agy")?.capabilities?.first { $0.id == "remote-control" }?.state == "on", "AG14 …its capability row says on")
    t.run(["sessions", "end", "@mac", "ag14f-agy", "--yes"], timeout: 30)
}

/// 928: AG8–AG11, AG12 (a keeper restart), AG13 and AG14 (No fence) — the built-in's own flags for an older plain-agy
/// session, the one --settings, Remote Control. The fake agy, its folders and the session rows are the caller's.
func cliHostAgyBuiltInRows(_ t: CLIHarness, folder: (String) -> URL, starts: (String) -> [[String]], row: (String) -> SessionRow?,
                           hold: (String, [String]) -> CLIRun, started: (String) -> Void) {
    let builtIn = ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false}"#]
    func plain(_ f: String, _ extra: [String] = []) -> CLIRun {
        let r = t.run(["hold", "--session", f + "-agy", "--in", folder(f).path, "-d"] + extra + ["--", "agy"], timeout: 60)
        if r.code == 0 { started(f + "-agy") }
        _ = t.waitFor(10) { row(f + "-agy")?.status?.state == .idle }
        return r
    }
    func fullStart(_ f: String) -> Bool {
        guard let l = starts(f).last, l.count > 2 else { return false }
        let here = folder(f).path
        return l.prefix(2) == ["--dangerously-skip-permissions", "--settings"]
            && l[2] == #"{"altScreenMode":"always","enableTerminalSandbox":false,"trustedWorkspaces":["\#(here)"]}"#
            && l.filter { $0 == "--settings" }.count == 1 && l.last == "-c"
    }
    /// As a person (no Claude Code marker) — the harness runs every doz with CLAUDECODE=1.
    func asYou<T>(_ body: () -> T) -> T {
        let marker = (t.env["CLAUDECODE"], t.env["CLAUDE_CODE_SESSION_ID"])
        t.env["CLAUDECODE"] = nil
        t.env["CLAUDE_CODE_SESSION_ID"] = nil
        defer { t.env["CLAUDECODE"] = marker.0; t.env["CLAUDE_CODE_SESSION_ID"] = marker.1 }
        return body()
    }

    // AG8
    var r = plain("ag8")
    let s8 = "ag8-agy"
    check(r.code == 0 && row(s8)?.argv == ["agy"] && row(s8)?.bypassed == nil, "AG8 an old plain session: agy, not bypassed (\(r.code) \(r.err.prefix(160)) \(row(s8)?.argv ?? []))")
    let pid8 = row(s8)?.pid
    r = hold("ag8", [])
    check(r.code == 0 && (r.out + r.err).contains("doz hold agy --restart-built-in") && (r.out + r.err).contains("its permissions are asked"),
          "AG8 doz hold agy: one line naming --restart-built-in (\(r.code) \(r.err.prefix(300)))")
    check(row(s8)?.pid == pid8 && starts("ag8").count == 1 && row(s8)?.argv == ["agy"], "AG8 …nothing restarted, the saved command still agy (\(starts("ag8").count))")

    // AG9
    r = hold("ag8", ["--restart-built-in"])
    check(r.code == 0 && t.waitFor(10) { row(s8)?.pid != nil && row(s8)?.pid != pid8 }, "AG9 --restart-built-in: restarted (\(r.code) \(r.err.prefix(300)))")
    check(fullStart("ag8"), "AG9 …the bypass, ONE --settings (sandbox off, full screen, trusted) and -c (\(starts("ag8").last ?? []))")
    check(row(s8)?.argv == builtIn && row(s8)?.bypassed == true, "AG9 …the saved command is the built-in's, marked bypassed (\(row(s8)?.argv ?? []))")
    check(row(s8)?.hold?.source == "the built-in agy" && t.run(["hold", "--list", "--in", folder("ag8").path]).out.contains("hold (the built-in agy)"),
          "AG9 …its source is the built-in agy (\(row(s8)?.hold?.source ?? "-"))")
    check(r.err.contains("now runs agy --dangerously-skip-permissions") && r.err.contains("permissions bypassed (marked)"), "AG9 …said (\(r.err.prefix(400)))")
    _ = t.waitFor(10) { row(s8)?.status?.state == .idle }
    let pid9 = row(s8)?.pid
    r = hold("ag8", ["--restart-built-in"])
    check(r.code == 0 && (r.out + r.err).contains("nothing restarted") && row(s8)?.pid == pid9, "AG9 …again: nothing restarted, same pid (\(r.code) \(r.err.prefix(200)))")
    r = hold("ag8", [])
    check(r.code == 0 && !(r.out + r.err).contains("--restart-built-in"), "AG9 …and doz hold agy no longer offers it")
    t.run(["sessions", "end", "@mac", s8, "--yes"], timeout: 30)

    // AG10
    r = plain("ag10")
    let s10 = "ag10-agy"
    t.run(["sessions", "end", "@mac", s10, "--yes"], timeout: 30)
    _ = t.waitFor(10) { row(s10)?.ended == true }
    r = hold("ag10", [])
    check(r.code == 0 && (r.out + r.err).contains("--restart-built-in") && row(s10)?.ended == true, "AG10 an ended old session: offered, not restarted (\(r.code) \(r.err.prefix(200)))")
    r = hold("ag10", ["--restart-built-in"])
    check(r.code == 0 && t.waitFor(10) { row(s10)?.ended == false } && fullStart("ag10") && row(s10)?.argv == builtIn && row(s10)?.hold?.source == "the built-in agy",
          "AG10 --restart-built-in on an ended one: running with them (\(r.code) \(r.err.prefix(300)) \(starts("ag10").last ?? []))")
    t.run(["sessions", "end", "@mac", s10, "--yes"], timeout: 30)

    // AG11 — a kept old session, upgraded by you (stays kept by you) …
    r = asYou { plain("ag11", ["--keep"]) }
    let s11 = "ag11-agy"
    check(r.code == 0 && row(s11)?.keep?.keptBy == "you", "AG11 a kept old session, kept by you (\(r.code) \(r.err.prefix(160)) \(row(s11)?.keep?.keptBy ?? "-"))")
    r = asYou { hold("ag11", ["--restart-built-in"]) }
    check(r.code == 0 && t.waitFor(10) { row(s11)?.argv == builtIn && row(s11)?.ended == false }, "AG11 …upgraded by you (\(r.code) \(r.err.prefix(300)))")
    Thread.sleep(forTimeInterval: 1)
    check(row(s11)?.keep != nil && row(s11)?.keep?.keptBy == "you", "AG11 …it stays kept by you (\(row(s11)?.keep?.keptBy ?? "not kept"))")
    // AG12 — the keeper's restart starts it full screen.
    _ = t.waitFor(10) { row(s11)?.status?.state == .idle }
    let before12 = starts("ag11").count
    if let p = row(s11)?.pid { kill(pid_t(p), SIGKILL) }
    check(t.waitFor(20) { starts("ag11").count > before12 && row(s11)?.ended == false } && fullStart("ag11"),
          "AG12 a keeper restart (killed while kept): full screen again (\(starts("ag11").last ?? []))")
    t.run(["sessions", "unkeep", "@mac", s11], timeout: 30)
    t.run(["sessions", "end", "@mac", s11, "--yes"], timeout: 30)
    // … and by a Claude Code agent (CLAUDECODE=1): no longer kept, said in Needs you, in Done for you.
    r = asYou { plain("ag11b", ["--keep"]) }
    let s11b = "ag11b-agy"
    check(r.code == 0 && row(s11b)?.keep != nil, "AG11 another kept old session (\(r.code) \(r.err.prefix(160)))")
    t.env["CLAUDECODE"] = "1"
    r = hold("ag11b", ["--restart-built-in"])
    check(r.code == 0 && t.waitFor(10) { row(s11b)?.argv == builtIn && row(s11b)?.keep == nil }, "AG11 …upgraded by a Claude Code agent: no longer kept (\(r.code) \(r.err.prefix(300)) \(row(s11b)?.keep?.keptBy ?? "not kept"))")
    check((t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "health.keep-voided" && $0.source == "this Mac · " + s11b },
          "AG11 …said in Needs you")
    let dfy = t.json(["daemon", "done-for-you"], DoneForYouList.self)?.entries.first { $0.subject == "@mac/" + s11b && $0.act.contains("own flags") }
    check(dfy != nil && dfy?.by.hasPrefix("a Claude Code agent") == true, "AG11 …in Done for you (\(dfy?.act ?? "none"))")
    t.run(["sessions", "end", "@mac", s11b, "--yes"], timeout: 30)

    // AG13
    r = hold("ag13", ["--", "--settings", #"{"model":"m"}"#])
    let s13 = "ag13-agy"
    let l13 = starts("ag13").last ?? []
    check(r.code == 0 && l13.filter { $0 == "--settings" }.count == 1 && l13.contains { $0.contains(#""altScreenMode":"always""#) && $0.contains(#""model":"m""#) },
          "AG13 -- --settings JSON: one --settings, full screen, your key (\(r.code) \(r.err.prefix(200)) \(l13))")
    check(row(s13)?.argv == ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false,"model":"m"}"#],
          "AG13 …the saved command holds one --settings (\(row(s13)?.argv ?? []))")
    t.run(["sessions", "end", "@mac", s13, "--yes"], timeout: 30)
    r = t.run(["hold", "agy", "--in", folder("ag13b").path, "-d", "--", "--settings", "f.json"], timeout: 60)
    check(r.code != 0 && r.err.contains("doz hold NAME -- agy --settings FILE") && row("ag13b-agy") == nil,
          "AG13 -- --settings FILE: refused, with the alternative (\(r.code) \(r.err.prefix(300)))")
    r = t.run(["run", "@mac", "-d", "--unfenced", "--session", "ag13c", "--folder", folder("ag13c").path, "--", "agy", "--settings", "f.json"], timeout: 60)
    if r.code == 0 { started("ag13c") }
    check(r.code == 0 && r.err.contains("not full screen: its --settings is a file"), "AG13 run @mac -- agy --settings FILE: the note (\(r.code) \(r.err.prefix(300)))")
    t.run(["sessions", "end", "@mac", "ag13c", "--yes"], timeout: 30)

    // AG14 — No fence; the default (on).
    t.run(["config", "unset", "agent.agy_remote_control"])
    r = hold("ag14", [])
    let s14 = "ag14-agy"
    _ = t.waitFor(10) { row(s14)?.status?.state == .idle }
    check(r.code == 0 && starts("ag14").last?.last == "--remote-control", "AG14 on by default: --remote-control at the end of the start (\(r.code) \(starts("ag14").last ?? []))")
    check(row(s14)?.argv == builtIn, "AG14 …not in the saved command (\(row(s14)?.argv ?? []))")
    check(row(s14)?.capabilities?.first { $0.id == "remote-control" }?.state == "on", "AG14 …its capability row says on")
    r = t.run(["sessions", "restart", "@mac", s14, "--yes", "-d"], timeout: 60)
    check(r.code == 0 && starts("ag14").count == 2 && starts("ag14").last?.suffix(2) == ["-c", "--remote-control"],
          "AG14 …a restart adds it again (\(starts("ag14").last ?? []))")
    t.run(["sessions", "end", "@mac", s14, "--yes"], timeout: 30)
    // …and the keeper's restart adds it again (agy's flag does not survive a restart by itself — probed on 1.6.4).
    r = asYou { hold("ag14k", ["--keep"]) }
    _ = t.waitFor(10) { row("ag14k-agy")?.status?.state == .idle }
    let before14k = starts("ag14k").count
    if let p = row("ag14k-agy")?.pid { kill(pid_t(p), SIGKILL) }
    check(r.code == 0 && t.waitFor(20) { starts("ag14k").count > before14k && row("ag14k-agy")?.ended == false }
          && starts("ag14k").last?.suffix(2) == ["-c", "--remote-control"],
          "AG14 …a keeper restart adds it again (\(r.code) \(starts("ag14k").last ?? []))")
    t.run(["sessions", "unkeep", "@mac", "ag14k-agy"], timeout: 30)
    t.run(["sessions", "end", "@mac", "ag14k-agy", "--yes"], timeout: 30)
    t.run(["config", "set", "agent.agy_remote_control", "false"])
    r = hold("ag14off", [])
    _ = t.waitFor(10) { row("ag14off-agy")?.status?.state == .idle }
    check(r.code == 0 && starts("ag14off").last?.contains("--remote-control") == false
          && row("ag14off-agy")?.capabilities?.first { $0.id == "remote-control" }?.state == "off",
          "AG14 false: not added, its capability row says off (\(starts("ag14off").last ?? []))")
    t.run(["sessions", "end", "@mac", "ag14off-agy", "--yes"], timeout: 30)
}
