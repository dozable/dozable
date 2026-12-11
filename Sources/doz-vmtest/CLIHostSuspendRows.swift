import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host` (alone: `make test-cli-suspend`, `CLI_HOST_ONLY=suspend`) — Ctrl-Z in a held session, end to end on
// this Mac: the real signed doz, its daemon and deckhold-mac, FAKE programs only (a perl script that suspends itself as
// Claude Code does, a shell, an undo-on-Ctrl-Z one). Never a real claude or agy. Every session a row starts is ended by the
// row itself (and again by the suite's end); every process it signals is one of those sessions' own.
//
//  SZ1. the fake held and attached (a framed pty): Ctrl-Z → "back" on screen, the "continued" notice, the same pid, never
//       state T
//  SZ2. a held `sh -i` running `sleep 300`: Ctrl-Z stops the job (T), the shell says so, no notice, and the shell's `fg`
//       resumes it; Ctrl-Z at the prompt does nothing
//  SZ3. a program whose Ctrl-Z is undo (as agy's prompt): never continued, no notice
//  SZ4. a program that SIGSTOPs itself after the same words: not continued automatically; Ctrl-] z and `doz sessions fg`
//       continue it
//  SZ5. a fenced session stopped for a git config change: Ctrl-Z and `sessions fg` leave it stopped, and the refusal names
//       `doz sessions resume`
//  SZ6. `doz sessions send --keys ctrl-z` with nobody attached → continued; daemon.log has the line, not the screen's text

/// The fake: raw mode; on 0x1A it says it is suspended, asks for `fg`, and sends itself SIGTSTP (SIGSTOP with FAKE_STOP=1);
/// on SIGCONT it says "back N"; with FAKE_UNDO=1 its Ctrl-Z is "undo" (it never suspends).
let suspendFake = #"""
$| = 1;
system("stty raw -echo");
my $backs = 0;
$SIG{CONT} = sub { $backs++; print "back $backs pid=$$\r\n"; };
print "SZ-READY pid=$$\r\n";
while (1) {
  my $n = sysread(STDIN, my $c, 1);
  next if !defined $n && $!{EINTR};
  last if !$n;
  if ($c eq "\x1a") {
    if ($ENV{FAKE_UNDO}) { print "undo\r\n"; next; }
    print "\r\nfake is suspended. Run `fg` to bring it back.\r\n";
    kill(($ENV{FAKE_STOP} ? 'STOP' : 'TSTP'), $$);
  }
}
"""#

func cliHostSuspendRows(_ t: CLIHarness, root: URL, started: (String) -> Void) {
    print("cli: Ctrl-Z in a held session (fake programs)")
    let fm = FileManager.default
    let fake = root.appendingPathComponent("suspend-fake.pl")
    try? suspendFake.write(to: fake, atomically: true, encoding: .utf8)
    // A fenced session (SZ5) needs a scratch home: the daemon reads it at its start, so it is started again with it.
    // Outside the store (here the suite's root IS the store, and the fence closes it to the session's own folder).
    let home = URL(fileURLWithPath: "/private/tmp/dzo-\(getpid())-sz-home")
    try? fm.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: home) }
    let savedHome = t.env["DOZ_TEST_FENCE_HOME"]
    t.env["DOZ_TEST_FENCE_HOME"] = realPath(home.path)
    t.run(["daemon", "stop"], timeout: 60)
    var mine: [String] = []
    /// A session's folder — a fenced one's outside the store (the fence closes the store to its programs).
    func folder(_ s: String, outside: Bool = false) -> URL {
        let d = (outside ? URL(fileURLWithPath: "/private/tmp/dzo-\(getpid())-sz-" + s) : root.appendingPathComponent("sz-" + s)).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return URL(fileURLWithPath: realPath(d.path))
    }
    func rows() -> [SessionRow] { t.json(["sessions", "@mac"], [SessionRow].self) ?? [] }
    func row(_ s: String) -> SessionRow? { rows().first { $0.name == s } }
    func start(_ s: String, _ argv: [String], env: [String] = [], fenced: Bool = false) -> Bool {
        let r = t.run(["run", "@mac", "-d", fenced ? "--fenced" : "--unfenced", "--session", s, "--folder", folder(s, outside: fenced).path]
                      + env.flatMap { ["-e", $0] } + ["--"] + argv, timeout: 90)
        if r.code == 0 { started(s); mine.append(s) }
        else { print("     run \(s): \(r.code) \(r.err.suffix(300))") }
        return r.code == 0
    }
    /// Ended by doz (a fenced session stopped for git is continued by the daemon first — never by the test).
    func end(_ s: String) {
        t.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30)
        mine.removeAll { $0 == s }
    }
    defer {
        for s in mine { t.run(["sessions", "end", "@mac", s, "--yes"], timeout: 30) }
        t.run(["daemon", "stop"], timeout: 60)
        t.env["DOZ_TEST_FENCE_HOME"] = savedHome
    }
    func screen(_ s: String) -> String { t.run(["sessions", "screen", "@mac", s], timeout: 30).out }
    func screenUntil(_ s: String, _ seconds: Double, _ want: String) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat { if screen(s).contains(want) { return true }; usleep(200_000) } while Date() < deadline
        return false
    }
    func stopped(_ pid: Int) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid_t(pid), PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == UInt32(SSTOP)
    }
    func children(_ pid: Int, named: String) -> [Int] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", String(pid), named]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int($0) }
    }
    func daemonLog() -> String { (try? String(contentsOf: root.appendingPathComponent("daemon.log"), encoding: .utf8)) ?? "" }
    func continuedLines(_ s: String) -> Int {
        daemonLog().split(separator: "\n").filter { $0.contains("session \(s): ") && $0.contains("continued; nothing here can fg it") }.count
    }
    func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;:?<>=]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }
    let perl = ["/usr/bin/perl", fake.path]

    // SZ1: attached, framed; Ctrl-Z → continued, told, the same pid, never stopped.
    if start("sz1", perl) {
        let pid = row("sz1")?.pid ?? 0
        check(screenUntil("sz1", 8, "SZ-READY"), "SZ1: the fake runs (pid \(pid))")
        let saved = t.env
        t.env["COLORTERM"] = "truecolor"
        t.env["TERM"] = "xterm-256color"
        let client = try? PTYClient(t, ["attach", "@mac", "sz1", "--frame"])
        t.env = saved
        if let c = client {
            _ = c.wait(8) { $0.text.contains("SZ-READY") }
            usleep(500_000)
            c.type(byte: 0x1A)
            var everStopped = false
            let back = c.wait(7) { c in
                if pid > 0, stopped(pid) { everStopped = true }
                return c.text.contains("back 1 pid=")
            }
            check(back, "SZ1: Ctrl-Z — the fake said it was suspended, then \"back\" on screen (continued)")
            let told = c.wait(5) { plain($0.text).contains("continued; nothing here can fg it") }
            check(told, "SZ1: the frame says it was continued (\"… was suspended (Ctrl-Z) — continued; nothing here can fg it\")")
            check(pid > 0 && row("sz1")?.pid == pid && !everStopped && !stopped(pid), "SZ1: the same pid, never state T")
            c.close()
        } else { check(false, "SZ1: a pty") }
        check(continuedLines("sz1") == 1, "SZ1: one line in daemon.log (\(continuedLines("sz1")))")
        end("sz1")
    } else { check(false, "SZ1: the fake starts") }

    // SZ2: a held shell's own job control is untouched.
    if start("sz2", ["/bin/sh", "-i"]) {
        let sh = row("sz2")?.pid ?? 0
        usleep(800_000)
        t.run(["sessions", "send", "@mac", "sz2", "--text", "sleep 300", "--enter"], timeout: 30)
        var job = 0
        _ = t.waitFor(5) { job = children(sh, named: "sleep").first ?? 0; return job > 0 }
        check(job > 0, "SZ2: the shell runs sleep 300 (pid \(job))")
        t.run(["sessions", "send", "@mac", "sz2", "--keys", "ctrl-z"], timeout: 30)
        check(t.waitFor(5) { job > 0 && stopped(job) }, "SZ2: Ctrl-Z stops the shell's job (state T)")
        check(screenUntil("sz2", 5, "Stopped"), "SZ2: …the shell says so")
        usleep(4_500_000)
        check(job > 0 && stopped(job) && continuedLines("sz2") == 0, "SZ2: Dozable does nothing and says nothing (4.5 s later still T, no line)")
        t.run(["sessions", "send", "@mac", "sz2", "--text", "fg", "--enter"], timeout: 30)
        check(t.waitFor(5) { job > 0 && !stopped(job) }, "SZ2: the shell's fg resumes it")
        kill(pid_t(job), SIGINT)
        t.run(["sessions", "send", "@mac", "sz2", "--keys", "ctrl-c"], timeout: 30)
        usleep(500_000)
        t.run(["sessions", "send", "@mac", "sz2", "--keys", "ctrl-z"], timeout: 30)
        usleep(5_000_000)
        check(row("sz2")?.pid == sh && !stopped(sh) && continuedLines("sz2") == 0, "SZ2: Ctrl-Z at the prompt does nothing")
        if job > 0 { kill(pid_t(job), SIGCONT); kill(pid_t(job), SIGKILL) }
        end("sz2")
    } else { check(false, "SZ2: the shell starts") }

    // SZ3: Ctrl-Z is the program's own key (undo): never continued, no notice.
    if start("sz3", perl, env: ["FAKE_UNDO=1"]) {
        check(screenUntil("sz3", 8, "SZ-READY"), "SZ3: the undo fake runs")
        t.run(["sessions", "send", "@mac", "sz3", "--keys", "ctrl-z"], timeout: 30)
        check(screenUntil("sz3", 5, "undo"), "SZ3: its Ctrl-Z is its own (undo)")
        usleep(4_500_000)
        check(!screen("sz3").contains("back 1") && continuedLines("sz3") == 0, "SZ3: never continued, no notice")
        end("sz3")
    } else { check(false, "SZ3: the undo fake starts") }

    // SZ4: a program that STOPs itself: never continued automatically; Ctrl-] z and doz sessions fg do it.
    if start("sz4", perl, env: ["FAKE_STOP=1"]) {
        let pid = row("sz4")?.pid ?? 0
        check(screenUntil("sz4", 8, "SZ-READY"), "SZ4: the fake that stops itself runs")
        t.run(["sessions", "send", "@mac", "sz4", "--keys", "ctrl-z"], timeout: 30)
        check(t.waitFor(5) { pid > 0 && stopped(pid) }, "SZ4: it stopped itself (SIGSTOP, state T)")
        usleep(4_500_000)
        check(pid > 0 && stopped(pid) && continuedLines("sz4") == 0, "SZ4: not continued automatically (4.5 s later still T, no notice)")
        if let c = try? PTYClient(t, ["attach", "@mac", "sz4", "--frame"]) {
            _ = c.wait(8) { $0.text.contains("suspended") }
            usleep(400_000)
            c.type(byte: 0x1D)                            // Ctrl-]
            let panel = c.wait(5) { plain($0.text).contains("continue") }
            c.type("z")
            check(panel && t.waitFor(5) { !stopped(pid) }, "SZ4: Ctrl-] z continues it")
            check(c.wait(5) { $0.text.contains("back 1 pid=") }, "SZ4: …it says back")
            c.close()
        } else { check(false, "SZ4: a pty") }
        kill(pid_t(pid), SIGSTOP)
        _ = t.waitFor(3) { stopped(pid) }
        let r = t.run(["sessions", "fg", "@mac", "sz4"], timeout: 30)
        check(r.code == 0 && r.out.contains("continued perl (pid \(pid))") && t.waitFor(5) { !stopped(pid) },
              "SZ4: doz sessions fg @mac sz4 continues it (\(r.code): \(r.out.trimmingCharacters(in: .whitespacesAndNewlines))\(r.err.suffix(200)))")
        let j = t.json(["sessions", "fg", "@mac", "sz4"], SessionContinued.self)
        check(j?.how == "holder" && j?.pid == pid, "SZ4: --json says how (its holder's CONTINUE: \(j?.how ?? "none"))")
        end("sz4")
    } else { check(false, "SZ4: the fake that stops itself starts") }

    // SZ5: a fenced session stopped for a git config change stays stopped; fg names resume.
    let gw = folder("sz5", outside: true)
    defer { try? fm.removeItem(at: gw) }
    for args in [["init", "-q"]] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", gw.path] + args
        p.environment = ["HOME": realPath(home.path), "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
    try? "git config core.fsmonitor 'touch PWNED'\nexec /usr/bin/perl fake.pl\n".write(to: gw.appendingPathComponent("bad.sh"), atomically: true, encoding: .utf8)
    try? fm.copyItem(at: fake, to: gw.appendingPathComponent("fake.pl"))
    if start("sz5", ["/bin/sh", "bad.sh"], fenced: true) {
        let stoppedForGit = t.waitFor(15) { row("sz5")?.fence?.stoppedForGit != nil }
        check(stoppedForGit, "SZ5: the fenced session is stopped for a git config change")
        if !stoppedForGit {
            print("     sz5 screen: \(screen("sz5").suffix(600))")
            print("     sz5 .git/config: \((try? String(contentsOf: gw.appendingPathComponent(".git/config"), encoding: .utf8)) ?? "none")")
            print("     sz5 row: \(String(describing: row("sz5")?.fence))".prefix(600))
        }
        let pid = row("sz5")?.pid ?? 0
        t.run(["sessions", "send", "@mac", "sz5", "--keys", "ctrl-z"], timeout: 30)
        usleep(4_500_000)
        check(row("sz5")?.fence?.stoppedForGit != nil && (pid == 0 || stopped(pid)) && continuedLines("sz5") == 0,
              "SZ5: Ctrl-Z leaves it stopped (no notice)")
        let r = t.run(["sessions", "fg", "@mac", "sz5"], timeout: 30)
        check(r.code != 0 && r.err.contains("doz sessions resume @mac sz5"), "SZ5: doz sessions fg refuses, naming resume (\(r.code): \(r.err.trimmingCharacters(in: .whitespacesAndNewlines).suffix(200)))")
        check(row("sz5")?.fence?.stoppedForGit != nil && (pid == 0 || stopped(pid)), "SZ5: …and it stays stopped")
        end("sz5")
    } else { check(false, "SZ5: the fenced session starts") }

    // SZ6: typed by doz sessions send with nobody attached: continued; the log has the line, never the screen's text.
    if start("sz6", perl) {
        check(screenUntil("sz6", 8, "SZ-READY"), "SZ6: the fake runs, nobody attached")
        t.run(["sessions", "send", "@mac", "sz6", "--keys", "ctrl-z"], timeout: 30)
        check(screenUntil("sz6", 7, "back 1 pid="), "SZ6: sessions send --keys ctrl-z → continued (back)")
        check(t.waitFor(3) { continuedLines("sz6") == 1 }, "SZ6: daemon.log has the line")
        let log = daemonLog()
        check(!log.contains("fake is suspended") && !log.contains("SZ-READY") && !log.contains("bring it back"), "SZ6: …never the screen's text")
        end("sz6")
    } else { check(false, "SZ6: the fake starts") }

    let left = rows().filter { $0.name.hasPrefix("sz") && !$0.ended }
    check(left.isEmpty, "every Ctrl-Z session ended (\(left.map(\.name).joined(separator: ", ")))")
}
