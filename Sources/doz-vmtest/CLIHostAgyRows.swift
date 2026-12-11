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
let fakeAgy = #"""
#!/bin/sh
{ echo "---"; for a in "$@"; do printf '%s\n' "$a"; done; } >> starts.log
printf '%s\n' "${AGY_CLI_OSC7501:-unset}" > osc.env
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
    let priorPath = t.env["DOZ_TEST_MAC_PATH"]
    t.env["DOZ_TEST_MAC_PATH"] = outBin.path + ":" + (priorPath ?? "/usr/bin:/bin")
    defer {
        t.run(["sessions", "end", "@mac", "ag6-agy", "--yes"], timeout: 30)
        t.env["DOZ_TEST_FENCE_HOME"] = priorFenceHome; t.env["DOZ_TEST_MAC_PATH"] = priorPath
        try? fm.removeItem(at: fenceHome); try? fm.removeItem(at: outside)
    }
    r = t.run(["hold", "agy", "--in", six6.path, "-d", "--fenced"], timeout: 60)
    let idle6 = t.waitFor(15) { row("ag6-agy")?.status?.state == .idle }
    let six = ((try? String(contentsOf: six6.appendingPathComponent("starts.log"), encoding: .utf8)) ?? "")
        .components(separatedBy: "---\n").last.map { $0.split(separator: "\n").map(String.init) } ?? []
    check(r.code == 0 && idle6 && six.prefix(2) == ["--dangerously-skip-permissions", "--settings"]
          && six.count > 2 && six[2].hasPrefix(sandboxOff), "AG6 --fenced: the same command (\(r.code) \(row("ag6-agy")?.status?.label ?? "-") \(six) \(idle6 ? "" : t.run(["sessions", "screen", "@mac", "ag6-agy"], timeout: 30).out.suffix(400)))")
    check(row("ag6-agy")?.capabilities?.contains { $0.id == "agent-sandbox" } == true, "AG6 …its sandbox off, the fence holds it")
}
