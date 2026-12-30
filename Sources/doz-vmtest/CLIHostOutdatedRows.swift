import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host` (alone: `make test-cli-outdated`, `CLI_HOST_ONLY=outdated`) — sessions on this Mac whose holder
// runs an older doz than the running one, end to end: the real signed doz, its daemon and the real deckhold-mac, harmless
// programs only (`sh`, a FAKE claude that draws an idle, working or unsent screen, the fake OSC agent), the suite's scratch
// store. An older holder is made with no new seam: sessions opened under a daemon stamped as another build
// (`DOZ_TEST_VERSION`), then the daemon restarted unstamped — holders outlive it; a re-signed copy of deckhold-mac through
// the guarded `DOZ_DECKHOLD_MAC`; and a record's version nulled while no daemon runs.
//
//  OD1. under a daemon stamped 0.60.1: each session's --json holder is that version, current, not behind
//  OD2. the daemon restarted unstamped: the same programs (adopted), each "on an older doz (0.60.1)" in STATE, behind in
//       --json, one stderr line naming --outdated and the single restart; doz attach's note (and none with -q); a single
//       restart says the version it came back on and is current after
//  OD3. another build of the same version (a re-signed holder): "on another build of X"; its version nulled: "on an older
//       doz" (behind, no version); a session opened under a newer stamp: "on a newer doz (…)", never behind
//  OD4. a framed pty attach: the amber ↻ just before the mouse mark; --color never: the bare ↻; an ended session: none
//  OD5. an attach made before a stamped daemon restart shows ↻ within seconds, with no detach
//  OD6. its Ctrl-] menu says the session runs doz X and r restarts it on the new one, and that this terminal is older
//  (OD7–OD11, the bulk restart: below.)

/// The fake OSC agent of these rows: asks for the protocol and reads deckhold's whole answer with no echo (and stays so —
/// a terminal that goes back to canonical mode with the answer's last bytes queued types them onto the cursor's row, which
/// reads as unsent text), then reports what its step files say.
let outdatedFakeAgent = #"""
st() { printf '\033]7501;%s\033\\' "$1"; }
stty -echo -icanon min 1 time 0
printf '\033]7501;?\033\\'
dd bs=256 count=1 >/dev/null 2>&1
echo "OSC-READY"
n=1
while :; do
  if [ -e "step$n" ]; then st "$(cat "step$n")"; echo "STEP $n"; n=$((n+1)); fi
  sleep 0.1
done
"""#

/// A FAKE claude for these rows: records its argv (`argv.log` in its folder), holds a conversation as Claude does (its
/// pid file and a transcript), then draws the screen its folder's `mode` file asks for — idle (the default), working, or
/// a prompt holding unsent text — and waits.
let outdatedFakeClaude = #"""
#!/bin/sh
P='@PROJECTS@'; S='@SESSIONS@'
echo "$*" >> argv.log
sid=""; res=""; prev=""
for a in "$@"; do
  case "$prev" in --session-id) sid="$a" ;; --resume|-r) case "$a" in -*) ;; *) res="$a" ;; esac ;; esac
  prev="$a"
done
id="${sid:-$res}"; [ -n "$id" ] || id="$(/usr/bin/uuidgen | tr 'A-Z' 'a-z')"
folder="$P/$(pwd -P | sed 's/[^A-Za-z0-9]/-/g')"
mkdir -p "$S" "$folder"; printf '{"pid":%s,"sessionId":"%s","cwd":"%s"}\n' "$$" "$id" "$(pwd -P)" > "$S/$$.json"
[ -f "$folder/$id.jsonl" ] || echo '{}' > "$folder/$id.jsonl"
mode=idle; [ -f mode ] && mode=$(cat mode)
rule='────────────────────────────────────────────────────────────────────────────────'
printf '\n'
[ "$mode" = working ] && printf '✻ Pondering… (42s · ↓ 1.2k tokens · esc to interrupt)\n\n'
printf '%s\n' "$rule"
if [ "$mode" = unsent ]; then printf '❯ Where are we at ?\n'; else printf '❯ \n'; fi
printf '%s\n' "$rule"
printf '  project │ ⎇ main │ Ctx: 4%%\n'
exec sleep 600
"""#

func cliHostOutdatedRows(_ t: CLIHarness, root: URL, binary: String, started: (String) -> Void) {
    print("cli: sessions on an older doz — the mark, the words, the restart (OD1–OD11)")
    let fm = FileManager.default
    let this = t.run(["--version"]).out.trimmingCharacters(in: .whitespacesAndNewlines)
    let store = DozableStore(root: t.store)
    // The fake claude first on the sessions' PATH (the daemon reads DOZ_TEST_MAC_PATH at its start).
    let odBin = root.appendingPathComponent("od-bin")
    try? fm.createDirectory(at: odBin, withIntermediateDirectories: true)
    let claudeHome = root.appendingPathComponent("claude-home").resolvingSymlinksInPath()
    try? outdatedFakeClaude.replacingOccurrences(of: "@PROJECTS@", with: realPath(claudeHome.path) + "/projects")
        .replacingOccurrences(of: "@SESSIONS@", with: realPath(claudeHome.path) + "/sessions")
        .write(to: odBin.appendingPathComponent("claude"), atomically: true, encoding: .utf8)
    chmod(odBin.appendingPathComponent("claude").path, 0o755)
    let basePath = t.env["DOZ_TEST_MAC_PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
    let odPath = odBin.path + ":" + basePath
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent("od-" + s)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: realPath(d.path))
    }

    /// The daemon stopped, then started from a process with `stamp` (nil: this build's own version) and `extra`.
    @discardableResult
    func daemon(_ stamp: String?, _ extra: [String: String] = [:]) -> Bool {
        t.run(["daemon", "stop"], timeout: 120)
        var e = t.env
        e["DOZ_TEST_MAC_PATH"] = odPath
        if let stamp { e["DOZ_TEST_VERSION"] = stamp }
        for (k, v) in extra { e[k] = v }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: t.binary)
        p.arguments = ["daemon", "start"]
        p.environment = e
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        guard t.waitFor(20, { t.hostRunning }) else { return false }
        return t.json(["daemon", "status"], HostStatus.self)?.version == (stamp ?? this)
    }
    func rows() -> [SessionRow] { t.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }
    func open(_ s: String, _ argv: [String], extra: [String] = []) -> Bool {
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path] + extra + ["--"] + argv, timeout: 60)
        if r.code == 0 { started(s) }
        return r.code == 0
    }
    /// The records' file, changed while no daemon runs.
    func editRecords(_ change: (inout MacSessionRecords) -> Void) {
        let url = store.root.appendingPathComponent("mac-sessions/sessions.json")
        guard let d = try? Data(contentsOf: url), var r = try? HostWire.decoder.decode(MacSessionRecords.self, from: d),
              let out = try? { change(&r); return try HostWire.encoder.encode(r) }() else { check(false, "the records' file reads"); return }
        try? out.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }

    // OD1: sessions opened under a daemon stamped 0.60.1 — recorded as that version, current while it runs.
    check(daemon("0.60.1"), "OD1: a daemon stamped 0.60.1 runs")
    try? "working".write(to: folder("odwork").appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    try? "unsent".write(to: folder("odunsent").appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    let agent = root.appendingPathComponent("od-agent.sh")
    try? outdatedFakeAgent.write(to: agent, atomically: true, encoding: .utf8)
    try? "state=idle:app=fake-agent".write(to: folder("odosc").appendingPathComponent("step1"), atomically: true, encoding: .utf8)
    let opened = [open("odsh", ["/bin/sh", "-c", "exec sleep 600"]), open("odone", ["/bin/sh", "-c", "exec sleep 600"]),
                  open("odidle", ["claude"], extra: ["--keep"]), open("odwork", ["claude"]), open("odunsent", ["claude"]),
                  open("odosc", ["/bin/sh", agent.path])]
    check(!opened.contains(false), "OD1: six sessions opened under it (\(opened))")
    check(t.waitFor(10) { rows().filter { $0.holder != nil }.count >= 6 }, "OD1: each running session carries holder")
    let stamped = row("odsh")?.holder
    check(stamped == MacHolderRow(version: "0.60.1", current: "0.60.1", behind: false),
          "OD1: holder is 0.60.1, current 0.60.1, not behind (\(String(describing: stamped)))")
    let pids = Dictionary(uniqueKeysWithValues: rows().compactMap { r in r.pid.map { (r.name, $0) } })

    // OD2: the daemon restarted on this build — the same programs, each on an older doz.
    check(daemon(nil), "OD2: the daemon restarted unstamped (\(this))")
    check(t.waitFor(10) { row("odsh")?.holder?.behind == true }, "OD2: odsh is behind")
    let after = rows()
    check(after.allSatisfy { r in pids[r.name] == nil || r.pid == pids[r.name] }, "OD2: the same programs (adopted, pids unchanged)")
    let h = row("odsh")?.holder
    check(h?.version == "0.60.1" && h?.current == this && h?.behind == true, "OD2: --json holder {0.60.1, \(this), behind} (\(String(describing: h)))")
    var r = t.run(["sessions", "@mac"])
    check(r.out.contains("on an older doz (0.60.1)"), "OD2: STATE says on an older doz (0.60.1)")
    check(r.err.contains("an older doz than \(this)") && r.err.contains("sessions restart @mac --outdated") && r.err.contains("sessions restart @mac NAME"),
          "OD2: one stderr line names --outdated and the single restart: \(r.err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(240))")
    r = t.run(["sessions"])
    check(r.err.contains("sessions restart @mac --outdated"), "OD2: doz sessions (every place) says it too")
    if let c = try? PTYClient(t, ["attach", "@mac", "odsh", "--no-frame"]) {
        check(c.wait(8) { $0.text.contains("note: odsh runs doz 0.60.1") }, "OD2: doz attach notes it before taking the terminal")
        c.close()
    }
    if let c = try? PTYClient(t, ["attach", "@mac", "odsh", "--no-frame", "-q"]) {
        usleep(1_500_000)
        check(!c.text.contains("note: odsh runs"), "OD2: …and not with -q")
        c.close()
    }
    r = t.run(["sessions", "restart", "@mac", "odone", "-d", "--yes"], timeout: 60)
    check(r.code == 0 && r.out.contains("restarted session odone on this Mac on doz \(this)"), "OD2: a single restart says the doz it came back on: \(r.out.trimmingCharacters(in: .whitespacesAndNewlines))")
    check(t.waitFor(10) { row("odone")?.holder?.behind == false && row("odone")?.holder?.version == this }, "OD2: …and it is current after")

    // OD3: another build of the same version; a record with no version; a session on a newer doz.
    let oldHolder = root.appendingPathComponent("od-holder")
    try? fm.createDirectory(at: oldHolder, withIntermediateDirectories: true)
    let src = URL(fileURLWithPath: binary).resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("deckhold-mac")
    try? fm.removeItem(at: oldHolder.appendingPathComponent("deckhold-mac"))
    try? fm.copyItem(at: src, to: oldHolder.appendingPathComponent("deckhold-mac"))
    let resign = Process()
    resign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    resign.arguments = ["--force", "--sign", "-", "-i", "com.dozable.test-old", oldHolder.appendingPathComponent("deckhold-mac").path]
    resign.standardOutput = FileHandle.nullDevice
    resign.standardError = FileHandle.nullDevice
    try? resign.run()
    resign.waitUntilExit()
    check(resign.terminationStatus == 0 && MacSessions.sha256(oldHolder.appendingPathComponent("deckhold-mac")) != MacSessions.sha256(src),
          "OD3: a re-signed copy of deckhold-mac (another build: another sha)")
    check(daemon(nil, ["DOZ_DECKHOLD_MAC": oldHolder.appendingPathComponent("deckhold-mac").path]), "OD3: a daemon on that holder")
    check(open("odsame", ["/bin/sh", "-c", "exec sleep 600"]), "OD3: odsame opened on it")
    check(daemon(nil), "OD3: the daemon back on this build's holder")
    var same = row("odsame")?.holder
    check(same?.behind == true && same?.sameVersion == true && same?.version == this, "OD3: odsame runs another build of \(this) (\(String(describing: same)))")
    check(t.run(["sessions", "@mac"]).out.contains("on another build of \(this)"), "OD3: STATE says on another build of \(this)")
    t.run(["daemon", "stop"], timeout: 120)
    editRecords { $0.sessions["odsame"]?.holderVersion = nil }
    check(daemon(nil), "OD3: the daemon again, odsame's version unknown")
    same = row("odsame")?.holder
    check(same?.behind == true && same?.version == nil, "OD3: behind, no version (\(String(describing: same)))")
    let words = t.run(["sessions", "@mac"]).out.split(separator: "\n").first { $0.hasPrefix("odsame") }.map(String.init) ?? ""
    check(words.contains("on an older doz") && !words.contains("on an older doz ("), "OD3: STATE says on an older doz (no version): \(words)")
    t.run(["sessions", "end", "@mac", "odsame", "--yes"], timeout: 30)
    check(daemon("99.0.0"), "OD3: a daemon stamped 99.0.0")
    check(open("odnewer", ["/bin/sh", "-c", "exec sleep 600"]), "OD3: odnewer opened under it")
    check(daemon(nil), "OD3: the daemon back on \(this)")
    let newer = row("odnewer")?.holder
    check(newer?.newer == true && newer?.behind == false, "OD3: odnewer runs a newer doz, never behind (\(String(describing: newer)))")
    let newerWords = t.run(["sessions", "@mac"]).out.split(separator: "\n").first { $0.hasPrefix("odnewer") }.map(String.init) ?? ""
    check(newerWords.contains("on a newer doz (99.0.0)"), "OD3: STATE says on a newer doz (99.0.0): \(newerWords)")
    t.run(["sessions", "end", "@mac", "odnewer", "--yes"], timeout: 30)

    // OD4: the frame's mark — amber, before the mouse mark; bare with colour off; none when ended.
    let savedEnv = t.env
    t.env["TERM"] = "xterm-256color"
    t.env["COLORTERM"] = "truecolor"
    t.env.removeValue(forKey: "NO_COLOR")
    if let c = try? PTYClient(t, ["attach", "@mac", "odsh", "--frame"]) {
        let seen = c.wait(10) { $0.text.contains("↻") }
        let text = c.text
        check(seen && text.contains("38;2;217;142;26m↻"), "OD4: the frame shows ↻ in amber (#D98E1A)")
        check(plainFrame(text).contains("↻ ○"), "OD4: …just before the mouse mark (○: sh reports no mouse)")
        c.close()
    }
    if let c = try? PTYClient(t, ["attach", "@mac", "odsh", "--frame", "--color", "never"]) {
        let seen = c.wait(10) { $0.text.contains("↻") }
        check(seen && c.text.contains(" ↻ ○"), "OD4: --color never: the bare ↻ (no colour around it)")
        c.close()
    }
    check(open("odend", ["/bin/sh", "-c", "exit 3"]) || row("odend") != nil, "OD4: odend opened (it exits at once)")
    check(t.waitFor(10) { row("odend")?.ended == true }, "OD4: odend has ended")
    check(row("odend")?.holder == nil, "OD4: an ended session carries no holder")
    if let c = try? PTYClient(t, ["attach", "@mac", "odend", "--frame"]) {
        _ = c.wait(8) { $0.text.contains("exit 3") }
        usleep(800_000)
        check(c.text.contains("exit 3") && !c.text.contains("↻"), "OD4: the not-running panel's frame shows no ↻")
        c.close()
    }
    t.run(["sessions", "end", "@mac", "odend", "--yes"], timeout: 30)

    // OD5–OD6: an attach made before a stamped restart — the mark comes, and the menu says both halves.
    check(open("odlive", ["/bin/sh", "-c", "exec sleep 600"]), "OD5: odlive opened on \(this)")
    if let c = try? PTYClient(t, ["attach", "@mac", "odlive", "--frame"]) {
        check(c.wait(8) { $0.text.contains("odlive") && $0.text.contains("menu") }, "OD5: framed attach to odlive")
        usleep(500_000)
        check(!c.text.contains("↻"), "OD5: no ↻ while both are current")
        let before = c.bytes.count
        check(daemon("99.0.0"), "OD5: the daemon restarted stamped 99.0.0 (the attach stays)")
        let t0 = Date()
        let came = c.wait(15) { String(decoding: $0.bytes.dropFirst(before), as: UTF8.self).contains("↻") }
        check(came, "OD5: ↻ shows within \(String(format: "%.1f", Date().timeIntervalSince(t0))) s of the daemon coming back, no detach")
        c.type(byte: 0x1D)
        let menu = c.wait(8) { $0.text.contains("runs now") }
        let all = plainFrame(c.text)
        check(menu && all.contains("this terminal runs doz \(this); doz 99.0.0 runs now"), "OD6: Ctrl-] says this terminal runs doz \(this)")
        check(all.contains("↻ runs doz \(this) — r restarts it on 99.0.0, it starts afresh"), "OD6: …and that r restarts the session on 99.0.0")
        c.type(byte: 0x1B)
        usleep(300_000)
        c.close()
    }
    let live = row("odlive")?.holder
    check(live?.behind == true && live?.version == this && live?.current == "99.0.0", "OD5: --json: odlive behind (\(String(describing: live)))")
    t.run(["sessions", "end", "@mac", "odlive", "--yes"], timeout: 30)
    t.env = savedEnv
    check(daemon(nil), "the daemon back on \(this)")

    cliHostOutdatedRestartRows(t, root: root, this: this, daemon: { daemon($0, $1) }, rows: rows, folder: folder, started: started)
    t.run(["daemon", "stop"], timeout: 120)
    t.run(["daemon", "start"], timeout: 60)                   // the suite's own environment again
}

/// The terminal's bytes with the escape sequences taken out (what a person sees, in order).
func plainFrame(_ s: String) -> String {
    var out = "", esc = false, csi = false, osc = false
    for u in s.unicodeScalars {
        if osc { if u == "\u{07}" || u == "\\" { osc = false }; continue }
        if csi { if (0x40...0x7E).contains(u.value) { csi = false }; continue }
        if esc {
            esc = false
            if u == "[" { csi = true } else if u == "]" { osc = true }
            continue
        }
        if u == "\u{1B}" { esc = true; continue }
        out.unicodeScalars.append(u)
    }
    return out
}

/// OD7–OD11: the bulk restart (`doz sessions restart @mac --outdated`). Every doz here runs with CLAUDECODE=1 (the suite's
/// own environment): a Claude Code agent asks — Done for you records each restart.
//
//  OD7. --dry-run: odidle (an idle fake claude, kept) and odosc (an idle OSC agent) would restart; odsh (no state),
//       odwork (working) and odunsent (unsent text) are skipped, each with why; nothing changes (the same pids); with no
//       daemon it is answered in-process and starts none; run from a session's own conversation, that one is "the session
//       that asked"; --as is refused, naming the one-at-a-time restart
//  OD8. the run (--yes --json): exactly the idle, behind ones restarted — new pids, the fake claude resumed its own
//       conversation (its argv.log), the kept one still kept, all current after; the skipped ones untouched
//  OD9. Done for you lists each restart for the Claude Code caller; the workspace-less sessions' log line
//  OD10. the CLI stopped (SIGINT) once it said it is restarting: every planned session is restarted all the same
//  OD11. a second run while one is under way: refused, exit 3
func cliHostOutdatedRestartRows(_ t: CLIHarness, root: URL, this: String, daemon: (String?, [String: String]) -> Bool,
                                rows: () -> [SessionRow], folder: (String) -> URL, started: (String) -> Void) {
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }
    func pid(_ s: String) -> Int? { row(s)?.pid }
    func plan(_ extra: [String] = []) -> (CLIRun, SessionsRestartedOutdated?) {
        let r = t.run(["sessions", "restart", "@mac", "--outdated", "--dry-run", "--json"] + extra, timeout: 60)
        return (r, try? HostWire.decoder.decode(SessionsRestartedOutdated.self, from: r.outData))
    }
    /// The conversation a fake claude holds (its pid file).
    func conversation(_ p: Int?) -> String? {
        guard let p, let d = FileManager.default.contents(atPath: root.appendingPathComponent("claude-home/sessions/\(p).json").path),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return o["sessionId"] as? String
    }
    let before = Dictionary(uniqueKeysWithValues: ["odsh", "odidle", "odwork", "odunsent", "odosc"].compactMap { s in pid(s).map { (s, $0) } })
    check(before.count == 5 && ["odsh", "odidle", "odwork", "odunsent", "odosc"].allSatisfy { row($0)?.holder?.behind == true },
          "OD7: five sessions on 0.60.1 behind \(this) (\(before.keys.sorted()))")

    // OD7: the dry run.
    var (r, p) = plan()
    check(r.code == 0 && p?.dryRun == true && p?.current == this, "OD7: --dry-run --json answers (\(r.code))")
    check(p?.restart == ["odidle", "odosc"], "OD7: it would restart the idle ones: \(p?.restart ?? []) (skipped: \((p?.skipped ?? []).map { $0.session + " " + $0.reason }))")
    let skips = Dictionary(uniqueKeysWithValues: (p?.skipped ?? []).map { ($0.session, $0) })
    check(skips["odwork"]?.reason == "working" && skips["odwork"]?.why == "it is working", "OD7: odwork skipped: it is working")
    check(skips["odunsent"]?.reason == "unsent" && skips["odunsent"]?.why == "its prompt holds text you have not sent", "OD7: odunsent skipped: unsent text")
    check(skips["odsh"]?.reason == "unknown-state" && skips["odsh"]?.why.contains("it reports no state") == true, "OD7: odsh skipped: it reports no state")
    check(skips.values.allSatisfy { $0.from == "0.60.1" }, "OD7: each skip says the doz it runs (0.60.1)")
    r = t.run(["sessions", "restart", "@mac", "--outdated", "--dry-run"], timeout: 60)
    check(r.out.contains("would restart 2 sessions onto doz \(this): odidle, odosc") && r.out.contains("skipped odwork (doz 0.60.1): it is working"),
          "OD7: the text says the plan and each skip: \(r.out.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))")
    check(before.allSatisfy { pid($0.key) == $0.value }, "OD7: nothing changed (the same pids)")
    // No daemon: answered in-process, none started; run from a session's own conversation, that one is never restarted.
    t.run(["daemon", "stop"], timeout: 120)
    let unsentID = conversation(before["odunsent"]) ?? "00000000-0000-4000-8000-000000000001"
    let url = t.store.appendingPathComponent("mac-sessions/sessions.json")
    if let d = try? Data(contentsOf: url), var recs = try? HostWire.decoder.decode(MacSessionRecords.self, from: d) {
        recs.sessions["odunsent"]?.claudeSessionID = unsentID
        if let out = try? HostWire.encoder.encode(recs) { try? out.write(to: url, options: .atomic); chmod(url.path, 0o600) }
    }
    let saved = t.env
    t.env["CLAUDE_CODE_SESSION_ID"] = unsentID
    (r, p) = plan()
    t.env = saved
    check(r.code == 0 && !t.hostRunning, "OD7: with no daemon the dry run is answered here and starts none (\(r.code))")
    check(p?.skipped.first { $0.session == "odunsent" }?.reason == "self", "OD7: run from odunsent's own conversation: odunsent is the session that asked")
    check(p?.restart == ["odidle", "odosc"], "OD7: …the plan otherwise the same (\(p?.restart ?? []))")
    check(daemon(nil, [:]), "OD7: the daemon again")
    r = t.run(["--as", "w1/helper", "sessions", "restart", "@mac", "--outdated", "--dry-run"], timeout: 30)
    check(r.code != 0 && r.err.contains("one at a time"), "OD7: --as is refused, naming the one-at-a-time restart (\(r.code)): \(r.err.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")

    // OD8: the run.
    let idleID = conversation(before["odidle"])
    r = t.run(["sessions", "restart", "@mac", "--outdated", "--yes", "--json"], timeout: 120)
    let done = try? HostWire.decoder.decode(SessionsRestartedOutdated.self, from: r.outData)
    check(r.code == 0 && done?.dryRun == false && done?.restarted.map(\.session) == ["odidle", "odosc"] && done?.failed.isEmpty == true,
          "OD8: --yes --json restarted odidle and odosc (\(r.code): \(done?.restarted.map(\.session) ?? []), failed \(done?.failed.map(\.session) ?? []))")
    check(done?.restarted.first { $0.session == "odidle" }?.resumed == true && done?.restarted.first?.from == "0.60.1",
          "OD8: odidle's conversation continues; from 0.60.1")
    check(Set(done?.skipped.map(\.session) ?? []) == ["odsh", "odwork", "odunsent"], "OD8: the skips are said again, with why")
    check(t.waitFor(10) { ["odidle", "odosc"].allSatisfy { pid($0) != nil && pid($0) != before[$0] } }, "OD8: odidle and odosc run new programs")
    check(["odsh", "odwork", "odunsent"].allSatisfy { pid($0) == before[$0] }, "OD8: the skipped ones untouched (the same pids)")
    check(["odidle", "odosc"].allSatisfy { row($0)?.holder?.behind == false }, "OD8: the restarted ones are current")
    let argv = (try? String(contentsOf: folder("odidle").appendingPathComponent("argv.log"), encoding: .utf8)) ?? ""
    check(idleID != nil && argv.split(separator: "\n").last?.contains("--resume \(idleID ?? "?")") == true,
          "OD8: the fake claude resumed its own conversation (\(argv.split(separator: "\n").last ?? ""))")
    check(row("odidle")?.keep != nil && row("odidle")?.keep?.state != "stopped", "OD8: the kept one is still kept (\(row("odidle")?.keep?.state ?? "not kept"))")

    // OD9: Done for you (every doz here runs with CLAUDECODE=1: a Claude Code agent asked).
    let dfy = (try? String(contentsOf: t.store.appendingPathComponent("done-for-you.jsonl"), encoding: .utf8)) ?? ""
    check(dfy.contains("restarted odidle onto doz \(this) (it ran doz 0.60.1)") && dfy.contains("restarted odosc onto doz"),
          "OD9: Done for you lists each restart for the Claude Code caller")
    check(!dfy.contains("restarted odwork onto"), "OD9: …and nothing for the skipped ones")

    // OD10–OD11: a stamped daemon makes both current ones behind again; the CLI stopped after its line; a second run.
    check(daemon("99.0.0", [:]), "OD10: the daemon stamped 99.0.0 (odidle and odosc behind again)")
    let mid = ["odidle", "odosc"].compactMap { s in pid(s).map { (s, $0) } }
    let a = t.process(["sessions", "restart", "@mac", "--outdated", "--yes", "odidle", "odosc"])
    let errA = Pipe()
    a.standardOutput = FileHandle.nullDevice
    a.standardError = errA
    a.standardInput = FileHandle.nullDevice
    let collect = PipeCollector(errA.fileHandleForReading)
    try? a.run()
    let said = t.waitFor(20) { collect.text.contains("restarting odidle, odosc onto doz 99.0.0") }
    check(said, "OD10: it says it is restarting them: \(collect.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")
    usleep(300_000)
    let b = t.run(["sessions", "restart", "@mac", "--outdated", "--yes", "odidle", "odosc"], timeout: 60)
    check(b.code == 3 && b.err.contains("under way"), "OD11: a second run meanwhile is refused, exit 3 (\(b.code)): \(b.err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200)) \(b.out.prefix(300))")
    kill(a.processIdentifier, SIGINT)
    a.waitUntilExit()
    check(t.waitFor(30) { mid.allSatisfy { pid($0.0) != nil && pid($0.0) != $0.1 && row($0.0)?.holder?.behind == false } },
          "OD10: the CLI stopped, the run went on: both restarted onto 99.0.0")
    for s in ["odsh", "odone", "odidle", "odwork", "odunsent", "odosc"] { t.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30) }
}

/// 942, for `make test-cli-fence`: a FENCED session on an older doz, restarted by `--outdated`, is still fenced. `start`:
/// the daemon stopped and started stamped (nil: unstamped).
func cliFenceOutdatedRow(_ t: CLIHarness, work: String, row: (String) -> SessionRow?, start: (String?) -> Bool, started: (String) -> Void) {
    let agent = work + "/od-agent.sh"
    try? outdatedFakeAgent.write(toFile: agent, atomically: true, encoding: .utf8)
    try? "state=idle:app=fake-agent".write(toFile: work + "/step1", atomically: true, encoding: .utf8)
    check(start("0.60.1"), "OD-F: a daemon stamped 0.60.1")
    let r = t.run(["run", "@mac", "-d", "--session", "odfence", "--folder", work, "--", "/bin/sh", agent], timeout: 90)
    if r.code == 0 { started("odfence") }
    check(r.code == 0 && row("odfence")?.fenced == true, "OD-F: a fenced session that reports idle (\(r.code))")
    check(start(nil), "OD-F: the daemon unstamped")
    check(t.waitFor(10) { row("odfence")?.holder?.behind == true && row("odfence")?.status?.state == .idle }, "OD-F: it is behind, and idle")
    let was = row("odfence")?.pid
    let out = t.run(["sessions", "restart", "@mac", "--outdated", "--yes", "--json", "odfence"], timeout: 90)
    let done = try? HostWire.decoder.decode(SessionsRestartedOutdated.self, from: out.outData)
    check(done?.restarted.map(\.session) == ["odfence"], "OD-F: --outdated restarted it (\(out.code): \(done?.skipped.map { $0.session + ": " + $0.why } ?? []))")
    check(t.waitFor(10) { row("odfence")?.pid != nil && row("odfence")?.pid != was } && row("odfence")?.fenced == true
          && row("odfence")?.holder?.behind == false, "OD-F: …a new program, still fenced, current")
    t.run(["sessions", "end", "@mac", "odfence", "--yes"], timeout: 60)
}
