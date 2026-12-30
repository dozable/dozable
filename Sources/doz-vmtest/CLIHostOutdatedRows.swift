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
    try? attentionFakeAgent.write(to: agent, atomically: true, encoding: .utf8)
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

/// OD7–OD11: the bulk restart (`doz sessions restart @mac --outdated`).
func cliHostOutdatedRestartRows(_ t: CLIHarness, root: URL, this: String, daemon: (String?, [String: String]) -> Bool,
                                rows: () -> [SessionRow], folder: (String) -> URL, started: (String) -> Void) {
}
