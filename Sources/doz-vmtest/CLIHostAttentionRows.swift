import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host` (alone: `make test-cli-attention`, `CLI_HOST_ONLY=attention`) — what the agent needs from you, end to
// end on this Mac: the real signed doz, its daemon and deckhold-mac, a FAKE agent that asks for OSC 7501 and then reports
// what the suite writes into its step files (`step1`, `step2`, … — each one report, in order). Never a real claude or agy.
//
//  AT1. working → ATTENTION "working"
//  AT2. blocked:permission → "waiting on you" once half a second has passed, and not before
//  AT3. a sign-in block at the start for 2 s, then idle: never waiting; one held 6 s is
//  AT4. done → "your turn"; a pty --watch attach and its detach → idle
//  AT5. a typed key and a focus-in (CSI I) each count as a look; doz sessions send does not
//  AT6. a framed pty attach shows "◆ waiting on you"; the waiting word's look alternates, then holds lit (the name's never
//       changes); DOZ_MOTION=reduced: steady
//  AT7. the title's "● waiting · " by default, no bell and no OSC 9; with both turned on exactly one of each
//  AT8. a done message "SECRET-ANSWER" is nowhere: --json, daemon.log, the attached terminal's bytes
//  AT9. a program that reports nothing shows no attention
//  AT10. Ctrl-] then Shift-Q quits with no question: the program ends and the terminal is back (q asks first)
//  AT11. working: a framed attach shows the spinner's frames changing — one cell a step, a few hundred bytes a second,
//        none of it reaching the program; it stops when working ends; DOZ_MOTION=reduced: a still "⠿ working"
let attentionFakeAgent = #"""
st() { printf '\033]7501;%s\033\\' "$1"; }
stty raw -echo
printf '\033]7501;?\033\\'
ans=$(dd bs=1 count=8 2>/dev/null | od -An -c | tr -d ' \n')
stty sane
echo "ATT-READY"
n=1
while :; do
  if [ -e "step$n" ]; then st "$(cat "step$n")"; echo "STEP $n"; n=$((n+1)); fi
  sleep 0.05
done
"""#

/// AT11's agent: reports what the step files say (as the other), and records every byte that reaches it (`typed.bin`).
let attentionSpinAgent = #"""
st() { printf '\033]7501;%s\033\\' "$1"; }
stty raw -echo
printf '\033]7501;?\033\\'
ans=$(dd bs=1 count=8 2>/dev/null | od -An -c | tr -d ' \n')
echo "SPIN-READY"
( n=1; while :; do if [ -e "step$n" ]; then st "$(cat "step$n")"; n=$((n+1)); fi; sleep 0.05; done ) &
exec cat > typed.bin
"""#

func cliHostAttentionRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    print("cli: attention — what the agent needs from you (a fake agent)")
    let fm = FileManager.default
    let agent = root.appendingPathComponent("attention-agent.sh")
    try? attentionFakeAgent.write(to: agent, atomically: true, encoding: .utf8)
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent("att-" + s).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: realPath(d.path))
    }
    var steps: [String: Int] = [:]
    /// The session's next report (written as its next step file).
    func report(_ s: String, _ body: String) {
        let n = (steps[s] ?? 0) + 1
        steps[s] = n
        try? body.write(to: folder(s).appendingPathComponent("step\(n)"), atomically: true, encoding: .utf8)
    }
    func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") }
    func start(_ s: String, first: String? = nil) -> Bool {
        if let first { report(s, first) }
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path, "--", "/bin/sh", agent.path], timeout: 60)
        if r.code == 0 { started(s) }
        return r.code == 0
    }
    func status(_ s: String) -> SessionStatus? { (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == s }?.status }
    func attention(_ s: String) -> SessionAttention? { status(s)?.attention }
    @discardableResult
    func until(_ s: String, _ seconds: Double = 8, _ pred: (SessionAttention?) -> Bool) -> SessionAttention? {
        let deadline = Date().addingTimeInterval(seconds)
        var a: SessionAttention?
        repeat {
            a = attention(s)
            if pred(a) { return a }
            usleep(100_000)
        } while Date() < deadline
        return a
    }

    // AT1
    check(start("at1"), "AT1: the fake agent starts on this Mac")
    report("at1", "state=working:app=fake-agent")
    var a = until("at1") { $0?.state == .working }
    check(a?.state == .working, "AT1: working gives ATTENTION working (\(a.map { $0.state.rawValue } ?? "none"))")
    let table = t.run(["sessions", "@mac"]).out
    check(table.contains("ATTENTION") && table.contains("AGENT"), "AT1: doz sessions @mac has an ATTENTION column beside AGENT")

    // AT2: the debounce is the daemon's — not waiting until half a second after the report.
    report("at1", "state=blocked:app=fake-agent:kind=permission:msg=\(b64("approve Write: x.txt"))")
    var early: SessionAttention?, earlyAge: Double = 0, sawWaiting: SessionAttention?
    let t2 = Date().addingTimeInterval(4)
    while Date() < t2 {
        if let st = status("at1"), st.state == .blocked {
            let age = Date().timeIntervalSince(st.updatedAt)
            if early == nil, age < 0.4 { early = st.attention; earlyAge = age }
            if st.attention?.state == .waiting { sawWaiting = st.attention; break }
        }
        usleep(30_000)
    }
    check(early == nil || early?.state == .working,
          "AT2: blocked \(String(format: "%.2f", earlyAge)) s ago is not waiting yet (\(early.map { $0.state.rawValue } ?? "not seen that early"))")
    check(sawWaiting?.state == .waiting && sawWaiting?.reason == .permission, "AT2: then waiting on you · permission")
    check(t.run(["sessions", "@mac"]).out.contains("waiting on you · permission"), "AT2: the table says waiting on you · permission")

    // AT3: agy's sign-in blip at the start never waits; a sign-in held past 4 s does.
    check(start("at3", first: "state=blocked:app=fake-agent:kind=auth:msg=\(b64("Sign in required"))"), "AT3: started blocked on a sign-in")
    var blipWaited = false
    let t3 = Date().addingTimeInterval(2)
    while Date() < t3 { if attention("at3")?.state == .waiting { blipWaited = true }; usleep(150_000) }
    report("at3", "state=idle:app=fake-agent")
    a = until("at3") { $0?.state == .idle }
    let t3b = Date().addingTimeInterval(4)
    while Date() < t3b { if attention("at3")?.state == .waiting { blipWaited = true }; usleep(250_000) }
    check(!blipWaited && a?.state == .idle, "AT3: a 2 s sign-in at the start, then idle: never waiting")
    report("at3", "state=blocked:app=fake-agent:kind=auth")
    usleep(2_500_000)
    check(attention("at3")?.state != .waiting, "AT3: a sign-in held 2.5 s is not waiting yet")
    a = until("at3", 6) { $0?.state == .waiting }
    check(a?.state == .waiting && a?.reason == .auth, "AT3: held past 4 s it is waiting on you · sign-in")
    let wait = t.run(["sessions", "wait", "@mac", "at3", "--until", "waiting", "--timeout", "5"], timeout: 20)
    check(wait.code == 0 && wait.out.contains("waiting on you"), "AT3: doz sessions wait --until waiting returns (\(wait.code)): \(wait.out.trimmingCharacters(in: .whitespacesAndNewlines))")

    // AT4: done is your turn until a person looks — a watcher's attach is one.
    check(start("at4"), "AT4: started")
    report("at4", "state=working:app=fake-agent")
    report("at4", "state=done:app=fake-agent")
    a = until("at4") { $0?.state == .yourTurn }
    check(a?.state == .yourTurn, "AT4: done gives your turn")
    let w = t.run(["sessions", "wait", "@mac", "at4", "--until", "your-turn", "--timeout", "5"], timeout: 20)
    check(w.code == 0 && w.out.contains("your turn"), "AT4: doz sessions wait --until your-turn returns")
    if let c = try? PTYClient(t, ["attach", "@mac", "at4", "--watch"]) {
        _ = c.wait(5) { $0.text.contains("ATT-READY") || $0.text.contains("STEP") }
        usleep(800_000)
        c.close()
        a = until("at4") { $0?.state == .idle }
        check(a?.state == .idle, "AT4: a --watch attach then detach: idle (\(a.map { $0.state.rawValue } ?? "none"))")
    } else { check(false, "AT4: a pty") }

    // AT5: a key and a focus-in count; a send does not.
    check(start("at5"), "AT5: started")
    report("at5", "state=idle:app=fake-agent")
    _ = until("at5") { $0?.state == .idle }
    if let c = try? PTYClient(t, ["attach", "@mac", "at5", "--no-frame"]) {
        _ = c.wait(5) { $0.text.contains("ATT-READY") || $0.text.contains("STEP") }
        report("at5", "state=working:app=fake-agent")
        report("at5", "state=done:app=fake-agent")
        a = until("at5") { $0?.state == .yourTurn }
        check(a?.state == .yourTurn, "AT5: done while attached is your turn (the attach came before it)")
        usleep(1_100_000)                                 // a look is recorded at most once a second per terminal
        c.type("k")
        a = until("at5") { $0?.state == .idle }
        check(a?.state == .idle, "AT5: a typed key is a look: idle")
        report("at5", "state=working:app=fake-agent")
        report("at5", "state=done:app=fake-agent")
        a = until("at5") { $0?.state == .yourTurn }
        usleep(1_100_000)
        c.type("\u{1B}[I")
        a = until("at5") { $0?.state == .idle }
        check(a?.state == .idle, "AT5: a focus-in (CSI I) is a look: idle")
        c.close()
    } else { check(false, "AT5: a pty") }
    report("at5", "state=working:app=fake-agent")
    report("at5", "state=done:app=fake-agent")
    _ = until("at5") { $0?.state == .yourTurn }
    let sent = t.run(["sessions", "send", "@mac", "at5", "--text", "hello", "--enter"], timeout: 30)
    usleep(1_000_000)
    check(sent.code == 0 && attention("at5")?.state == .yourTurn, "AT5: doz sessions send is no look: still your turn")

    // AT6: the frame says it, and the waiting word flashes — then holds lit; the name keeps its look; DOZ_MOTION=reduced:
    // steady. Lit: amber; off: the bar's plain words (#A8A8A8). The name is always #D0D0D0.
    let lit = "38;2;217;142;26m", unlit = "38;2;168;168;168m", word = "◆ waiting on you"
    func draws(_ text: String, _ sgr: String, _ what: String) -> Int { text.components(separatedBy: sgr + what).count - 1 }
    for reduced in [false, true] {
        let s = reduced ? "at6r" : "at6"
        check(start(s), "AT6: started \(s)")
        report(s, "state=working:app=fake-agent")
        _ = until(s) { $0?.state == .working }
        let saved = t.env
        t.env["COLORTERM"] = "truecolor"
        t.env["TERM"] = "xterm-256color"
        t.env["DOZ_TEST_ATTENTION_BLINK_SECONDS"] = "3"
        if reduced { t.env["DOZ_MOTION"] = "reduced" }
        let client = try? PTYClient(t, ["attach", "@mac", s, "--frame"])
        t.env = saved
        guard let c = client else { check(false, "AT6: a pty"); continue }
        _ = c.wait(5) { $0.text.contains("Ctrl-]") }
        let before = c.bytes.count
        report(s, "state=blocked:app=fake-agent:kind=question:msg=\(b64("red or blue?"))")
        _ = c.wait(5) { $0.text.contains("◆ waiting on you") }
        check(c.text.contains("◆ waiting on you"), "AT6: the frame says ◆ waiting on you (\(s))")
        usleep(3_500_000)                                 // the blink (3 s in this run), then steady
        // From its first lit draw: the words changed before it (working inside the debounce) drew the name plainly.
        let since = String(decoding: c.bytes[before...], as: UTF8.self)
        let during = since.range(of: lit + word).map { String(since[$0.lowerBound...]) } ?? since
        let mark = c.bytes.count
        usleep(1_500_000)
        let after = String(decoding: c.bytes[mark...], as: UTF8.self)
        let litN = draws(during, lit, word), unlitN = draws(during, unlit, word)
        check(draws(during, lit, s) == 0, "AT6: the name is never drawn amber (\(s))")
        if reduced {
            check(litN >= 1 && unlitN == 0, "AT6: DOZ_MOTION=reduced — lit at once, never unlit (lit \(litN), unlit \(unlitN))")
        } else {
            check(litN >= 2 && unlitN >= 2, "AT6: the waiting word's look alternates while it starts waiting (lit \(litN), unlit \(unlitN))")
            check(draws(after, unlit, word) == 0, "AT6: then it holds lit (no unlit draw after the window)")
        }
        c.close()
    }

    // AT7: what reaches the terminal app.
    func bareBells(_ b: [UInt8]) -> Int {
        var n = 0, inOSC = false, i = 0
        while i < b.count {
            if !inOSC, b[i] == 0x1B, i + 1 < b.count, b[i + 1] == 0x5D { inOSC = true; i += 2; continue }
            if inOSC, b[i] == 0x07 { inOSC = false; i += 1; continue }
            if inOSC, b[i] == 0x1B, i + 1 < b.count, b[i + 1] == 0x5C { inOSC = false; i += 2; continue }
            if !inOSC, b[i] == 0x07 { n += 1 }
            i += 1
        }
        return n
    }
    for on in [false, true] {
        let s = on ? "at7on" : "at7"
        check(start(s), "AT7: started \(s)")
        report(s, "state=working:app=fake-agent")
        _ = until(s) { $0?.state == .working }
        let saved = t.env
        if on { t.env["DOZ_ATTENTION_BELL"] = "on"; t.env["DOZ_ATTENTION_NOTIFY"] = "on" }
        let client = try? PTYClient(t, ["attach", "@mac", s, "--frame"])
        t.env = saved
        guard let c = client else { check(false, "AT7: a pty"); continue }
        _ = c.wait(5) { $0.text.contains("Ctrl-]") }
        let before = c.bytes.count
        report(s, "state=blocked:app=fake-agent:kind=permission")
        _ = c.wait(5) { $0.text.contains("◆ waiting on you") }
        usleep(800_000)
        let got = Array(c.bytes[before...])
        let text = String(decoding: got, as: UTF8.self)
        check(text.contains("\u{1B}]2;● waiting · "), "AT7: the title starts with ● waiting · (\(s))")
        let osc9 = text.components(separatedBy: "\u{1B}]9;").count - 1
        if on {
            check(bareBells(got) == 1 && osc9 == 1, "AT7: turned on — exactly one bell and one OSC 9 (bells \(bareBells(got)), OSC 9 \(osc9))")
            check(text.contains("\u{1B}]9;\(s) on @mac is waiting on you"), "AT7: the notification is words only")
        } else {
            check(bareBells(got) == 0 && osc9 == 0, "AT7: by default no bell and no OSC 9 (bells \(bareBells(got)), OSC 9 \(osc9))")
        }
        c.close()
    }

    // AT8: the answer is private.
    check(start("at8"), "AT8: started")
    var pty = try? PTYClient(t, ["attach", "@mac", "at8", "--frame"])
    _ = pty?.wait(5) { $0.text.contains("ATT-READY") || $0.text.contains("STEP") }
    report("at8", "state=working:app=fake-agent:msg=\(b64("SECRET-WORKING"))")
    report("at8", "state=done:app=fake-agent:msg=\(b64("SECRET-ANSWER"))")
    _ = until("at8") { $0 != nil && status("at8")?.state == .done }
    usleep(600_000)
    let json = t.run(["sessions", "@mac", "--json"]).out + t.run(["sessions", "--json"]).out + t.run(["sessions", "status", "@mac", "at8", "--json"]).out
    let log = (try? String(contentsOf: root.appendingPathComponent("daemon.log"), encoding: .utf8)) ?? ""
    check(!json.contains("SECRET-ANSWER"), "AT8: the done message is not in --json")
    check(!log.contains("SECRET-ANSWER") && !log.contains("SECRET-WORKING"), "AT8: nor in daemon.log")
    check(pty.map { !$0.text.contains("SECRET-ANSWER") } ?? false, "AT8: nor in the attached terminal's bytes (the notice carries kinds only)")
    pty?.close()
    pty = nil

    // AT9: nothing reported, nothing shown.
    let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", "at9", "--folder", folder("at9").path, "--", "/bin/sleep", "600"], timeout: 60)
    if r.code == 0 { started("at9") }
    usleep(1_000_000)
    let row = (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == "at9" }
    check(r.code == 0 && row != nil && row?.status?.attention == nil, "AT9: a program without OSC 7501 has no attention")
    let line = t.run(["sessions", "@mac"]).out.split(separator: "\n").first { $0.hasPrefix("at9 ") }.map(String.init) ?? ""
    check(line.contains("—"), "AT9: its ATTENTION is —: \(line)")

    // AT10: Shift-Q in the Ctrl-] menu — q's quit with its question answered: no y/n, the program ended, the client gone.
    let q = t.run(["run", "@mac", "-d", "--unfenced", "--session", "atq", "--folder", folder("atq").path, "--", "/bin/sleep", "600"], timeout: 60)
    if q.code == 0 { started("atq") }
    if let c = try? PTYClient(t, ["attach", "@mac", "atq", "--frame"]) {
        _ = c.wait(10) { $0.text.contains("Ctrl-]") }
        Thread.sleep(forTimeInterval: 1)
        c.type(byte: 0x1D)
        check(c.wait(10) { $0.text.contains("again detaches") }, "AT10: Ctrl-] opens the menu")
        let before = c.bytes.count
        c.type("Q")
        let code = c.exited(within: 15)
        let after = String(decoding: c.bytes[before...], as: UTF8.self)
        check(code != nil, "AT10: Shift-Q leaves the attach (exit \(code.map(String.init) ?? "still running"))")
        check(!after.contains("y quit"), "AT10: …with no question")
        let row = (t.json(["sessions", "@mac"], [SessionRow].self) ?? []).first { $0.name == "atq" }
        check(row == nil || row?.ended == true, "AT10: …and the session's program ended (\(row.map { $0.ended ? "ended" : "running" } ?? "gone"))")
        c.close()
    } else { check(false, "AT10: a pty") }

    // AT11: the working spinner — its frames change, one cell a step; it stops with working; reduced: still.
    let spinAgent = root.appendingPathComponent("attention-spin.sh")
    try? attentionSpinAgent.write(to: spinAgent, atomically: true, encoding: .utf8)
    let braille = Set("⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
    for reduced in [false, true] {
        let s = reduced ? "atspr" : "atsp"
        report(s, "state=working:app=fake-agent")
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path, "--", "/bin/sh", spinAgent.path], timeout: 60)
        if r.code == 0 { started(s) }
        _ = until(s) { $0?.state == .working }
        let saved = t.env
        t.env["COLORTERM"] = "truecolor"
        t.env["TERM"] = "xterm-256color"
        if reduced { t.env["DOZ_MOTION"] = "reduced" }
        let client = try? PTYClient(t, ["attach", "@mac", s, "--frame"])
        t.env = saved
        guard let c = client else { check(false, "AT11: a pty"); continue }
        _ = c.wait(10) { $0.text.contains("working") }
        Thread.sleep(forTimeInterval: 1)
        // What the program had read before (the rest of the 7501 answer its 8-byte read left): the baseline.
        func typedCount() -> Int { (try? Data(contentsOf: folder(s).appendingPathComponent("typed.bin")))?.count ?? -1 }
        let typedBefore = typedCount()
        let from = c.bytes.count
        let t0 = Date()
        Thread.sleep(forTimeInterval: 3)
        let window = Array(c.bytes[from...])
        let seconds = Date().timeIntervalSince(t0)
        let text = String(decoding: window, as: UTF8.self)
        let glyphs = text.filter { braille.contains($0) }
        if reduced {
            check(glyphs.isEmpty && c.text.contains("⠿ working"), "AT11: DOZ_MOTION=reduced — a still ⠿ working (\(glyphs.count) spinner frames drawn)")
        } else {
            let perSecond = Double(window.count) / seconds
            check(Set(glyphs).count >= 5, "AT11: the spinner's frames change while working (\(Set(glyphs).count) different in 3 s)")
            check(!text.contains("◆") && !text.contains(" · @mac"), "AT11: one cell a step — never the whole row")
            check(perSecond < 600, "AT11: the frame's redraws while working: \(Int(perSecond)) bytes a second (\(window.count) in \(String(format: "%.1f", seconds)) s)")
            info("AT11 measured: \(Int(perSecond)) B/s for the spinner, \(window.count) bytes in \(String(format: "%.1f", seconds)) s")
            report(s, "state=done:app=fake-agent")
            _ = c.wait(5) { $0.text.contains("your turn") }
            Thread.sleep(forTimeInterval: 0.6)
            let after = c.bytes.count
            Thread.sleep(forTimeInterval: 1.5)
            let later = String(decoding: c.bytes[after...], as: UTF8.self).filter { braille.contains($0) }
            check(later.isEmpty, "AT11: the spinner stops when working ends (\(later.count) frames after)")
        }
        let typed = typedCount()
        check(typed >= 0 && typed == typedBefore, "AT11: no byte reached the program while it spun (\(typed - typedBefore))")
        c.close()
    }
}
