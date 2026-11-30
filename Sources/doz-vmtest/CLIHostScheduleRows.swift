import Darwin
import Foundation
import DozableKit
import DozableHost

// `make test-cli-host`, 791f — schedules (`doz schedule`), typed into a FAKE claude (the 790c one: it draws its folder's
// `show` file, a fixture of Tests/Fixtures/claude-screens/, and records every line typed into it in `typed.log`). The
// daemon's tick runs fast for the test (DOZ_TEST_SCHEDULE_TICK=0.5, guarded runs only — which also lets `--every` be
// seconds). Daylight saving, midnight and eight days are ScheduleTests' (an injected clock).
//
//  SC1. (T1) add --mac --to S --every 2s: typed into the idle agent, ls shows the zone (this Mac's) and the next time; --at
//       ":04,:19,:34,:49" --zone Australia/Sydney: its next time is one of those minutes there
//  SC2. (T2) quiet hours around now (UTC): nothing typed, skipped-quiet, said; edit --no-quiet-hours: typed at the next time
//  SC3. (T3) the agent working through three sends (run-now): nothing typed; idle: typed ONCE, collapsed, the skips recorded
//       schedule show lists every due time with its outcome (S-F2)
//  SC4. (T4) the agent restarted, and the daemon replaced: the schedule is still there and typed again
//  SC5. (T5) the agent ended: skipped, agent-down, in this Mac's Needs you; back: nothing caught up
//  SC6. (T7) its --prompt-file edited: the next send types the new text (nothing restarted)
//  SC7. pause: nothing typed; resume: typed again; rm: gone
//  SC9. (S-F1) Claude's prompt suggestion after a reply — the last command, drawn DIM in the empty box (the fixture
//       `suggestion-dim.ansi`, SGR 2): idle, typed; the same words in normal intensity (`draft-typed.ansi`): unsent
//       input, skipped-busy, nothing typed
//  SC8. refusals: --to a session that is not there, --every 0s, both --every and --at; a link given at the terminal is
//       taken as the file it names
func cliHostScheduleRows(_ t: CLIHarness, root: URL, binary: String, started: (String) -> Void) {
    print("cli: schedules (doz schedule, a fake claude)")
    let fm = FileManager.default
    let bin = root.appendingPathComponent("sched-bin")
    try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let claude = bin.appendingPathComponent("claude").path
    try? fakeClaudeScreen.write(toFile: claude, atomically: true, encoding: .utf8)
    chmod(claude, 0o755)
    let fixtures = URL(fileURLWithPath: "Tests/Fixtures/claude-screens").standardizedFileURL
    func folder(_ s: String) -> URL {
        let d = root.appendingPathComponent("sc-" + s).resolvingSymlinksInPath()
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func show(_ s: String, _ fixture: String) {
        try? fm.removeItem(at: folder(s).appendingPathComponent("show.new"))
        let file = fixture.contains(".") ? fixture : fixture + ".txt"
        try? fm.copyItem(at: fixtures.appendingPathComponent(file), to: folder(s).appendingPathComponent("show.new"))
        rename(folder(s).appendingPathComponent("show.new").path, folder(s).appendingPathComponent("show").path)
    }
    func typed(_ s: String) -> [String] {
        ((try? String(contentsOf: folder(s).appendingPathComponent("typed.log"), encoding: .utf8)) ?? "")
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map(String.init).filter { !$0.isEmpty }
    }
    func count(_ s: String, _ text: String) -> Int { typed(s).filter { $0 == text }.count }
    func start(_ s: String) -> CLIRun {
        show(s, "idle-bypass")
        let r = t.run(["run", "@mac", "-d", "--unfenced", "--session", s, "--folder", folder(s).path, "--", claude, s], timeout: 60)
        if r.code == 0 { started(s) }
        return r
    }
    func sched(_ n: String) -> ScheduleRow? { t.json(["schedule", "ls"], ScheduleList.self)?.schedules.first { $0.name == n } }
    func log() -> String { (try? String(contentsOf: DozableStore(root: root).logFile, encoding: .utf8)) ?? "" }

    // The daemon again, its tick fast; the watch fast too (the screen is read live).
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    t.env["DOZ_TEST_SCHEDULE_TICK"] = "0.5"
    defer { t.env["DOZ_TEST_SCHEDULE_TICK"] = nil }

    // SC1
    var r = start("sca")
    check(r.code == 0, "SC1 a fake claude on this Mac (\(r.code) \(r.err.prefix(160)))")
    r = t.run(["schedule", "add", "loop", "--mac", "--to", "sca", "--every", "2s", "--prompt", "review the loop"])
    check(r.code == 0, "SC1 schedule add (\(r.code) \(r.err.prefix(200)))")
    check(t.waitFor(10) { count("sca", "review the loop") >= 1 }, "SC1 typed into the idle agent (\(typed("sca")))")
    let row = sched("loop")
    check(row?.lastOutcome == "delivered" && row?.next != nil && row?.zoneIsMac == true && row?.zone == TimeZone.current.identifier,
          "SC1 ls: delivered, its next time, this Mac's zone (\(String(describing: row)))")
    check(t.run(["schedule", "ls"]).out.contains("(this Mac's)"), "SC1 …the zone said")
    r = t.run(["schedule", "add", "clock", "--mac", "--to", "sca", "--at", ":04,:19,:34,:49", "--zone", "Australia/Sydney", "--prompt", "on the clock"])
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Australia/Sydney")!
    let clockNext = sched("clock")?.next
    check(r.code == 0 && clockNext.map { [4, 19, 34, 49].contains(cal.component(.minute, from: $0)) && cal.component(.second, from: $0) == 0 } == true,
          "SC1 --at: its next time is one of those minutes in Australia/Sydney (\(String(describing: clockNext)) \(r.err.prefix(120)))")
    t.run(["schedule", "rm", "clock"])
    t.run(["schedule", "pause", "loop"])

    // SC2: quiet hours around now, in UTC.
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = TimeZone(identifier: "UTC")!
    let h = utc.component(.hour, from: Date())
    let quiet = String(format: "%02d:00-%02d:00", (h + 23) % 24, (h + 2) % 24)
    r = t.run(["schedule", "add", "night", "--mac", "--to", "sca", "--every", "2s", "--quiet-hours", quiet, "--zone", "UTC", "--prompt", "quiet one"])
    check(r.code == 0, "SC2 add with quiet hours \(quiet) UTC (\(r.err.prefix(160)))")
    check(t.waitFor(8) { sched("night")?.lastOutcome == "skipped-quiet" }, "SC2 skipped-quiet (\(String(describing: sched("night")?.lastOutcome)))")
    check(count("sca", "quiet one") == 0, "SC2 …nothing typed in quiet hours")
    check(log().contains("schedule night → sca: skipped: quiet hours"), "SC2 …and said")
    check(t.run(["schedule", "ls"]).out.contains("quiet \(quiet.replacingOccurrences(of: "-", with: "–"))  UTC"), "SC2 ls shows the quiet hours and their zone")
    r = t.run(["schedule", "edit", "night", "--no-quiet-hours"])
    check(r.code == 0 && t.waitFor(8) { count("sca", "quiet one") >= 1 }, "SC2 edit --no-quiet-hours: typed at its next time (\(r.err.prefix(120)))")
    t.run(["schedule", "rm", "night"])

    // SC3: working through three sends.
    r = t.run(["schedule", "add", "busy", "--mac", "--to", "sca", "--every", "1d", "--prompt", "one only"])
    show("sca", "working")
    Thread.sleep(forTimeInterval: 1)
    for _ in 0..<3 { t.run(["schedule", "run-now", "busy"]); Thread.sleep(forTimeInterval: 0.7) }
    check(r.code == 0 && count("sca", "one only") == 0 && sched("busy")?.state == "waiting", "SC3 working: nothing typed, one send waits (\(String(describing: sched("busy")?.state)))")
    show("sca", "idle-bypass")
    check(t.waitFor(8) { count("sca", "one only") == 1 }, "SC3 idle: typed (\(typed("sca").suffix(4)))")
    Thread.sleep(forTimeInterval: 2)
    let b = sched("busy")
    check(count("sca", "one only") == 1, "SC3 …ONCE: no queue")
    check(b?.lastOutcome == "collapsed" && (b?.history ?? []).filter { $0.outcome == "skipped-busy" }.count == 2,
          "SC3 …collapsed, the two it replaced recorded skipped-busy (\(b?.history?.map(\.outcome) ?? []))")
    // S-F2: schedule show lists every due time with its outcome — the two skipped and the collapsed one.
    let shown = t.run(["schedule", "show", "busy"]).out
    let dueRows = shown.split(separator: "\n").filter { $0.hasPrefix("    ") }
    check(shown.contains("due times:") && dueRows.filter { $0.contains("skipped-busy") }.count == 2 && dueRows.filter { $0.contains("collapsed") }.count == 1,
          "SC3 schedule show lists every due time with its outcome, collapsed included (\(dueRows.count) rows)")

    // SC4: the agent restarted, then the daemon replaced.
    r = t.run(["sessions", "restart", "@mac", "sca", "--yes", "-d"], timeout: 60)
    check(r.code == 0, "SC4 the agent restarted (\(r.err.prefix(160)))")
    Thread.sleep(forTimeInterval: 1.5)
    t.run(["schedule", "run-now", "busy"])
    check(t.waitFor(8) { count("sca", "one only") == 2 }, "SC4 …the schedule is the Mac's, not the session's: typed after the restart (\(typed("sca").suffix(3)))")
    t.run(["daemon", "stop"], timeout: 60)
    _ = t.waitFor(20) { !t.hostRunning }
    check(sched("busy") != nil, "SC4 a daemon stopped: the schedule is the store's (read with no daemon)")
    t.run(["schedule", "resume", "loop"])
    check(t.waitFor(10) { count("sca", "review the loop") >= 2 }, "SC4 a new daemon carries it on (\(typed("sca").suffix(3)))")
    t.run(["schedule", "pause", "loop"])

    // SC5: the agent ended.
    t.run(["sessions", "end", "@mac", "sca", "--yes"], timeout: 30)
    let before = count("sca", "one only")
    t.run(["schedule", "run-now", "busy"])
    let d = sched("busy")
    check(d?.lastOutcome == "agent-down" && count("sca", "one only") == before, "SC5 ended: skipped, agent-down (\(String(describing: d?.lastOutcome)) \(d?.lastNote ?? ""))")
    check(log().contains("schedule busy → sca: skipped: the agent was not running"), "SC5 …said")
    check((t.json(["daemon", "status"], HostStatus.self)?.needsYou ?? []).contains { $0.kind == "schedule.skipped" && $0.source == "this Mac · schedule busy" }, "SC5 …in this Mac's Needs you")
    r = t.run(["sessions", "restart", "@mac", "sca", "--yes", "-d"], timeout: 60)
    Thread.sleep(forTimeInterval: 2)
    check(r.code == 0 && count("sca", "one only") == before, "SC5 back: nothing caught up (never queued)")

    // SC6: the prompt file edited.
    // Outside the store (a prompt file is never one of the store's).
    let pf = URL(fileURLWithPath: root.path + "-sc-prompt.md")
    try? "first text\n".write(to: pf, atomically: true, encoding: .utf8)
    r = t.run(["schedule", "add", "fromfile", "--mac", "--to", "sca", "--every", "1d", "--prompt-file", pf.path])
    t.run(["schedule", "run-now", "fromfile"])
    check(r.code == 0 && t.waitFor(6) { count("sca", "first text") == 1 }, "SC6 the prompt file's text typed (\(r.err.prefix(120)) \(typed("sca").suffix(2)))")
    try? "second text\n".write(to: pf, atomically: true, encoding: .utf8)
    t.run(["schedule", "run-now", "fromfile"])
    check(t.waitFor(6) { count("sca", "second text") == 1 }, "SC6 edited: the next send uses the new text, nothing restarted")
    r = t.run(["schedule", "edit", "fromfile", "--prompt", "third text"])
    t.run(["schedule", "run-now", "fromfile"])
    check(r.code == 0 && t.waitFor(6) { count("sca", "third text") == 1 }, "SC6 schedule edit --prompt: used next")

    // SC7: pause, resume, rm.
    let n0 = count("sca", "review the loop")
    Thread.sleep(forTimeInterval: 3)
    check(count("sca", "review the loop") == n0 && sched("loop")?.state == "paused", "SC7 paused: nothing typed")
    t.run(["schedule", "resume", "loop"])
    check(t.waitFor(8) { count("sca", "review the loop") > n0 }, "SC7 resumed: typed again")
    r = t.run(["schedule", "rm", "loop"])
    check(r.code == 0 && sched("loop") == nil, "SC7 rm: gone")

    // SC9 (S-F1): a dim suggestion is an idle box; the same words typed are not.
    r = t.run(["schedule", "add", "suggest", "--mac", "--to", "sca", "--every", "1d", "--prompt", "after the suggestion"])
    show("sca", "suggestion-dim.ansi")
    Thread.sleep(forTimeInterval: 1)
    t.run(["schedule", "run-now", "suggest"])
    check(r.code == 0 && t.waitFor(8) { count("sca", "after the suggestion") == 1 },
          "SC9 a prompt suggestion in dim text: idle, typed (\(String(describing: sched("suggest")?.lastOutcome)) \(sched("suggest")?.lastNote ?? ""))")
    show("sca", "draft-typed.ansi")
    Thread.sleep(forTimeInterval: 1)
    t.run(["schedule", "run-now", "suggest"])
    Thread.sleep(forTimeInterval: 3)
    let sg = sched("suggest")
    check(count("sca", "after the suggestion") == 1 && sg?.state == "waiting",
          "SC9 the same words in normal intensity: unsent input, nothing typed (\(String(describing: sg?.state)) \(sg?.lastNote ?? ""))")
    show("sca", "idle-bypass")
    _ = t.waitFor(8) { count("sca", "after the suggestion") == 2 }
    t.run(["schedule", "rm", "suggest"])

    // SC8: refusals.
    r = t.run(["schedule", "add", "x", "--mac", "--to", "nobody", "--every", "1h", "--prompt", "p"])
    check(r.code != 0 && r.err.contains("no session nobody on this Mac"), "SC8 --to a session that is not there (\(r.err.prefix(120)))")
    r = t.run(["schedule", "add", "x", "--mac", "--to", "sca", "--every", "1h", "--at", ":04", "--prompt", "p"])
    check(r.code != 0 && r.err.contains("not both"), "SC8 --every and --at (\(r.err.prefix(120)))")
    r = t.run(["schedule", "add", "x", "--mac", "--to", "sca", "--every", "0s", "--prompt", "p"])
    check(r.code != 0, "SC8 --every 0s")
    let link = URL(fileURLWithPath: root.path + "-sc-link.md")
    try? fm.createSymbolicLink(at: link, withDestinationURL: pf)
    r = t.run(["schedule", "add", "x", "--mac", "--to", "sca", "--every", "1h", "--prompt-file", link.path])
    check(r.code == 0, "SC8 a link given at the terminal is taken as the file it names (the CLI resolves it)")
    t.run(["schedule", "rm", "x"])

    for s in ["busy", "fromfile"] { t.run(["schedule", "rm", s]) }
    try? fm.removeItem(at: pf)
    try? fm.removeItem(at: link)
    t.run(["sessions", "end", "@mac", "sca", "--yes"], timeout: 30)
}
