import XCTest
import DozableTUI
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 818: a terminal that stays attached to a session on this Mac whose program is not running — the state from every record
/// shape (pure), the `not-running` notice through every viewer's stream, the panel's rows and its keys' HostOps.
final class NotRunningTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let utc = TimeZone(identifier: "UTC")!

    func record(_ argv: [String] = ["claude"], pid: Int? = 50, keep: MacKeep? = nil) -> MacSessionRecord {
        var r = MacSessionRecord(argv: argv, workdir: "/tmp", openedAt: t0, pid: pid)
        r.keep = keep
        return r
    }

    func state(_ r: MacSessionRecord?, code: Int32? = 0, byYou: Bool = false, restarting: Bool = false) -> NotRunning {
        NotRunning.state(session: "s", record: r, endedPid: 50, exitCode: code, endedAt: t0, endedByYou: byYou, restartInProgress: restarting)
    }

    func testNotKept() {
        let n = state(record())
        XCTAssertEqual(n.state, "ended")
        XCTAssertFalse(n.kept)
        XCTAssertEqual(n.program, "Claude Code")
        XCTAssertEqual(n.exitCode, 0)
        XCTAssertEqual(n.actions, ["restart", "keep", "detach"], "not kept: restart, keep, detach — no end")
        let w = n.words(now: t0, timeZone: utc)
        XCTAssertTrue(w.lines[0].contains("Claude Code exited (exit 0) at "), w.lines[0])
        XCTAssertTrue(w.lines[1].contains("Not kept"), w.lines[1])
        XCTAssertEqual(w.keys, "r restart    k keep running    d detach")
        XCTAssertEqual(w.title, "s · not running")
    }

    func testNotKeptEndedByYouAndARestartUnderWay() {
        XCTAssertEqual(state(record(), byYou: true).state, "ended-by-you")
        XCTAssertTrue(state(record(), byYou: true).words(now: t0).lines[1].contains("Ended by you"))
        let r = state(record(), restarting: true)
        XCTAssertEqual(r.state, "restarting")
        XCTAssertEqual(r.actions, ["detach"])
        XCTAssertTrue(r.words(now: t0).lines[1].hasPrefix("Restarting now"), r.words(now: t0).lines[1])
    }

    func testAnotherProgramIsNamedByItsFile() {
        let n = state(record(["/bin/sh", "-c", "exit 3"]), code: 3)
        XCTAssertEqual(n.program, "sh")
        XCTAssertTrue(n.words(now: t0).lines[0].hasPrefix("sh exited (exit 3)"))
        XCTAssertFalse(n.words(now: t0).lines[1].contains("conversation"), "only Claude Code carries its conversation")
        let gone = state(record(["/bin/sh"]), code: nil)
        XCTAssertTrue(gone.words(now: t0).lines[0].contains("its holder is gone"), gone.words(now: t0).lines[0])
    }

    func testRemoved() {
        let n = state(nil)
        XCTAssertEqual(n.state, "removed")
        XCTAssertEqual(n.actions, ["detach"])
        XCTAssertTrue(n.words(now: t0).lines[1].contains("run @mac --session s"))
    }

    func testKeptDecidingThenDueThenUnderWay() {
        let k = MacKeep(since: t0).startedNow(t0)
        XCTAssertEqual(state(record(keep: k)).state, "deciding", "the keeper has not decided this exit")
        let (after, d) = KeepPolicy.onExit(k, pid: 50, code: 0, now: t0)
        XCTAssertEqual(d, .restart(after: 2))
        let due = state(record(keep: after), code: nil)
        XCTAssertEqual(due.state, "restarting")
        XCTAssertTrue(due.kept)
        XCTAssertEqual(due.dueAt, t0.addingTimeInterval(2))
        XCTAssertEqual(due.exitCode, 0, "the keeper's record of the exit")
        XCTAssertEqual(due.actions, ["restart", "end", "detach"])
        XCTAssertEqual(due.words(now: t0).lines[1], "Kept: restarting in 2 s — the same conversation.")
        XCTAssertEqual(due.words(now: t0.addingTimeInterval(1.2)).lines[1], "Kept: restarting in 1 s — the same conversation.")
        XCTAssertTrue(due.words(now: t0).keys.contains("r restart now") && due.words(now: t0).keys.contains("e end (no restart)"))
        var underWay = after
        underWay.nextAt = nil
        let u = state(record(keep: underWay))
        XCTAssertEqual(u.state, "restarting")
        XCTAssertNil(u.dueAt)
        XCTAssertTrue(u.words(now: t0).lines[1].hasPrefix("Kept: restarting now"))
        XCTAssertEqual(state(record(keep: after), restarting: true).actions, ["end", "detach"], "a person's restart under way")
        var other = record(keep: after)
        other.keep?.handledPid = 49
        XCTAssertEqual(state(other).state, "deciding", "another program's exit was decided, not this one")
    }

    func testKeptEveryOtherShape() {
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 137, now: t0)
        let byYou = state(record(keep: KeepPolicy.endedByYou(after, now: t0)))
        XCTAssertEqual(byYou.state, "ended-by-you")
        XCTAssertEqual(byYou.actions, ["restart", "detach"])
        var stopped = after
        stopped.stoppedAt = t0
        stopped.stoppedWhy = "stopped restarting after 5 restarts in 3 min"
        let s = state(record(keep: stopped))
        XCTAssertEqual(s.state, "stopped")
        XCTAssertEqual(s.actions, ["restart", "detach"], "nothing pending: no end")
        XCTAssertTrue(s.words(now: t0).lines[1].contains("stopped restarting after 5"))
        var waiting = after
        waiting.nextAt = nil
        waiting.waiting = "consent"
        waiting.waitingWhy = "restarting it needs your consent"
        let w = state(record(keep: waiting))
        XCTAssertEqual(w.state, "waiting")
        XCTAssertEqual(w.why, "restarting it needs your consent")
        XCTAssertEqual(w.actions, ["restart", "end", "detach"])
        var clean = MacKeep(since: t0).startedNow(t0)
        clean.restart = "on-failure"
        let (exited, _) = KeepPolicy.onExit(clean, pid: 50, code: 0, now: t0)
        XCTAssertEqual(state(record(keep: exited)).state, "exited-cleanly")
        var suspended = after
        suspended.suspendedAt = t0
        suspended.suspendedWhy = "the agent that kept it is no longer trusted"
        XCTAssertEqual(state(record(keep: suspended)).state, "suspended")
        var long = stopped
        long.stoppedWhy = String(repeating: "x", count: 1000)
        XCTAssertEqual(state(record(keep: long)).why?.count, NotRunning.whyLimit, "a long why is cut")
    }

    // MARK: the notice, through every viewer's stream

    func testTheNoticeRoundTripsWholeWhereverAReadCutsIt() {
        var stopped = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 137, now: t0).0
        stopped.stoppedAt = t0
        stopped.stoppedWhy = "stopped: it can't start (exit 3 twice) — its last line: " + String(repeating: "é;\u{07}\u{1B}", count: 200)
        let n = state(record(keep: stopped))
        let frame = Array(ClientWire.notRunningNotice(n))
        XCTAssertLessThanOrEqual(frame.count, ClientWire.notRunningLimit, "well under the 1 KiB a viewer holds back")
        XCTAssertEqual(frame.filter { $0 == 0x07 }.count, 1, "one BEL: its end")
        // The frame's own words were cut to fit: what it carries is the state with a shorter why.
        var once = ClientWire.ViewerStream()
        guard let sent = once.feed(frame).notices.first.flatMap(ClientWire.notRunning) else { return XCTFail("the frame decodes") }
        XCTAssertEqual(sent.state, n.state)
        XCTAssertEqual(sent.actions, n.actions)
        XCTAssertTrue(sent.why.map { $0.hasSuffix("…") && n.why!.hasPrefix(String($0.dropLast())) } == true, sent.why ?? "none")
        let screen = Array("last screen\r\n".utf8)
        let stream = screen + frame
        for cut in 1..<stream.count {
            var v = ClientWire.ViewerStream()
            let a = v.feed(stream[..<cut]), b = v.feed(stream[cut...])
            XCTAssertEqual(a.screen + b.screen, screen, "cut at \(cut): nothing of the notice drawn")
            let notices = a.notices + b.notices
            XCTAssertEqual(notices.count, 1, "cut at \(cut)")
            XCTAssertEqual(notices.first.flatMap(ClientWire.notRunning), sent, "cut at \(cut): the state, whole")
            XCTAssertNil(a.ending ?? b.ending)
        }
        var v = ClientWire.ViewerStream()
        var got: [BridgeNotice] = []
        for byte in stream { got += v.feed([byte]).notices }
        XCTAssertEqual(got.compactMap(ClientWire.notRunning), [sent], "one byte per read")
        let short = state(record(keep: KeepPolicy.endedByYou(stopped, now: t0)))
        XCTAssertEqual(ClientWire.notRunning(BridgeNotice(NotRunning.kind, String(decoding: Array(ClientWire.notRunningNotice(short)).dropFirst(ClientWire.noticePrefix.utf8.count + NotRunning.kind.utf8.count + 1).dropLast(), as: UTF8.self))), short,
                       "a short state goes whole")
        XCTAssertNil(ClientWire.notRunning(BridgeNotice("open", "{}")), "another kind is not the panel")
        XCTAssertNil(ClientWire.notRunning(BridgeNotice(NotRunning.kind, "not json")))
    }

    // MARK: the panel

    func testThePanelsRowsFitTheTerminal() {
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 0, now: t0)
        let n = state(record(keep: after))
        for cols in [20, 40, 80, 200] {
            let rows = NotRunningPanel.rows(n, note: "restarting…", cols: cols, now: t0)
            XCTAssertEqual(rows.count >= 7, true, "a rule, two lines (wrapped when narrow), a blank, the keys, the note, a rule")
            if cols >= 80 { XCTAssertEqual(rows.count, 7) }
            for r in rows {
                let plain = r.replacingOccurrences(of: "\u{1B}[1m", with: "").replacingOccurrences(of: "\u{1B}[2m", with: "").replacingOccurrences(of: "\u{1B}[0m", with: "")
                XCTAssertLessThanOrEqual(plain.count, max(20, cols - 1), "cols \(cols): \(plain)")
            }
        }
        XCTAssertEqual(NotRunningPanel.rows(n, note: nil, cols: 80, now: t0).count, 6, "no note: no row for it")
        XCTAssertTrue(NotRunningPanel.rows(n, note: nil, cols: 80, now: t0)[0].contains("s · not running"))
    }

    /// The owner (2026-12-08): the panel in full colour, in the style of Charm's Crush, in Dozable's colours — a gradient DOZABLE wordmark under its name and version between
    /// diagonal fields, a rounded frame, the state in its colour, Crush-style help. The header only where it fits, nothing
    /// wider than the terminal at any depth, and no escape at all when colour is off (NO_COLOR, a dumb terminal).
    func testThePanelsColourAndWordmark() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 0, now: t0)
        let n = state(record(keep: after))
        let wide = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 24, depth: .truecolor, version: "0.60.32", now: t0)
        XCTAssertTrue(Style.strip(wide[NotRunningPanel.wordmark.count + 1]).hasPrefix("╭"), "the meta row, the wordmark, then the panel")
        XCTAssertTrue(Style.strip(wide[0]).contains("Dozable™") && Style.strip(wide[0]).contains("v0.60.32"), Style.strip(wide[0]))
        XCTAssertTrue(Style.strip(wide[1]).contains("█▀▀▄ ▄▀▀▄ ▀▀▀█"), Style.strip(wide[1]))
        XCTAssertTrue(wide[1].contains("38;2;36;83;201"), "the gradient starts at the dashboard's accent")
        XCTAssertTrue(wide.contains { $0.contains("38;2;18;168;126") }, "restarting is the success green")
        let small = NotRunningPanel.rows(n, note: nil, cols: 50, termRows: 18, depth: .truecolor, version: "0.60.32", now: t0)
        XCTAssertTrue(Style.strip(small[small.count - 2]).contains("r restart now • e end"), "no room to explain: one line of keys, as Crush writes its help")
        for d in [NotRunningPanel.Depth.none, .basic, .c256, .truecolor] {
            for cols in [20, 48, 80, 200] {
                for r in NotRunningPanel.rows(n, note: "restarting…", cols: cols, termRows: 40, depth: d, version: "0.60.32", now: t0) {
                    XCTAssertLessThanOrEqual(Style.visibleWidth(r), max(20, cols - 1), "\(d) cols \(cols): \(Style.strip(r))")
                }
            }
        }
        XCTAssertTrue(Style.strip(NotRunningPanel.rows(n, note: nil, cols: 47, termRows: 40, depth: .truecolor, now: t0)[0]).hasPrefix("╭"), "too narrow: no wordmark")
        let short = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 17, depth: .truecolor, version: "0.60.32", now: t0).map { Style.strip($0) }
        XCTAssertFalse(short.contains { $0.contains("█▀▀▄") }, "too short: no wordmark")
        XCTAssertTrue(short[0].hasPrefix("╭") && short[0].contains("Dozable™ v0.60.32"), "…the name and version go into the border: \(short)")
        let plain = NotRunningPanel.rows(n, note: "x", cols: 80, termRows: 24, depth: .none, now: t0)
        XCTAssertFalse(plain.contains { $0.contains("\u{1B}") }, "colour off: no escape at all")
        XCTAssertEqual(NotRunningPanel.depth(colour: false, environment: ["COLORTERM": "truecolor"]), .none)
        XCTAssertEqual(NotRunningPanel.depth(colour: true, environment: ["COLORTERM": "truecolor"]), .truecolor)
        XCTAssertEqual(NotRunningPanel.depth(colour: true, environment: ["TERM": "xterm-256color"]), .c256)
        XCTAssertEqual(NotRunningPanel.depth(colour: true, environment: ["TERM": "xterm"]), .basic)
        XCTAssertEqual(NotRunningPanel.stateColour(n), NotRunningPanel.success)
        // A narrow terminal wraps the state's lines; nothing is cut.
        let narrow = NotRunningPanel.rows(n, note: nil, cols: 30, depth: .none, now: t0).map { Style.strip($0) }
        XCTAssertFalse(narrow.dropLast(2).contains { $0.contains("…") }, "the state's lines are whole: \(narrow)")
        XCTAssertTrue(narrow.joined().contains("the same conversation"), "\(narrow)")
        XCTAssertEqual(NotRunningPanel.wrapped("one two three", 7), ["one two", "three"])
    }

    /// The owner (2026-12-08): "the 1st line repeats when the content adjusts" — the panel got shorter (an action's note
    /// went, or keys did) and the row its taller self started on kept the old meta row. Drawn on an emulated screen, each
    /// row of the header appears once, whatever the heights in between.
    func testAShorterPanelLeavesNoRowOfTheTallerOneBehind() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 0, now: t0)
        let n = state(record(keep: after))
        var cells = Array(repeating: [Character](), count: 24)
        var screen: [String] { cells.map { String($0) } }
        var row = 0, col = 0
        func apply(_ out: String) {
            var i = out.startIndex
            while i < out.endIndex {
                // ESC 7 / ESC 8 (save, restore) end at once; a CSI ("ESC [ … letter") at its letter. Characters overwrite
                // from the cursor (840: rows are written over, then the rest of the line erased with ESC[K).
                let next = out.index(after: i)
                if out[i] == "\u{1B}", next < out.endIndex, out[next] == "7" || out[next] == "8" { i = out.index(after: next); continue }
                if out[i] == "\u{1B}", let end = out[next...].firstIndex(where: { $0.isLetter }) {
                    let seq = String(out[out.index(after: i)...end])
                    if seq.hasSuffix("H"), let r = Int(seq.dropFirst().split(separator: ";").first ?? "") { row = r - 1; col = 0 }
                    else if seq == "[2K" { cells[row] = [] }
                    else if seq == "[K" { cells[row] = Array(cells[row].prefix(col)) }
                    else if seq == "[2J" { cells = Array(repeating: [], count: 24) }
                    i = out.index(after: end)
                } else {
                    if col < cells[row].count { cells[row][col] = out[i] } else { cells[row].append(out[i]) }
                    col += 1; i = out.index(after: i)
                }
            }
        }
        var top: Int?
        for note in ["ending…", nil, "restarting…", nil] as [String?] {
            let rows = NotRunningPanel.rows(n, note: note, cols: 80, termRows: 24, depth: .none, version: "0.60.32", now: t0)
            let (out, t) = NotRunningPanel.frame(rows, termRows: 24, previousTop: top)
            apply(out)
            top = t
            XCTAssertEqual(screen.filter { $0.contains("Dozable™") }.count, 1, "note \(note ?? "none"): \(screen)")
            XCTAssertEqual(screen.filter { $0.contains("╭─") }.count, 1, "\(screen)")
        }
    }

    /// The owner (2026-12-08): "detach by itself needs explanation" — where there is room, each key on its own line with
    /// exactly what it does in this state. Detach never ends a session: during a kept countdown it still restarts.
    func testEachKeyIsExplainedWhereThereIsRoom() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 0, now: t0)
        let kept = state(record(keep: after))
        let ex = NotRunningPanel.explained(kept)
        XCTAssertEqual(ex.map(\.key), ["r", "e", "d"])
        XCTAssertTrue(ex.last!.what.contains("still restarts, in the background"), ex.last!.what)
        XCTAssertTrue(ex[1].what.contains("cancel the restart"), ex[1].what)
        let ended = state(record(keep: nil))
        let e2 = NotRunningPanel.explained(ended)
        XCTAssertTrue(e2.contains { $0.key == "k" && $0.what.contains("whenever it exits") }, "\(e2)")
        XCTAssertTrue(e2.contains { $0.key == "d" && $0.what.contains("the session stays ended") }, "\(e2)")
        for cols in [60, 80, 120] {
            let rows = NotRunningPanel.rows(kept, note: "x", cols: cols, termRows: 24, depth: .truecolor, version: "0.60.32", now: t0)
            let plain = rows.map { Style.strip($0) }
            XCTAssertTrue(plain.contains { $0.contains("d  detach") }, "\(cols): \(plain)")
            XCTAssertFalse(plain.contains { $0.contains(" • ") }, "explained, not the one line")
            for r in rows { XCTAssertLessThanOrEqual(Style.visibleWidth(r), cols - 1, "\(cols): \(Style.strip(r))") }
        }
        let tight = NotRunningPanel.rows(kept, note: nil, cols: 59, termRows: 40, depth: .none, now: t0)
        XCTAssertTrue(tight.contains { $0.contains(" • ") }, "under 60 columns: the one line")
    }

    /// The owner (2026-12-08) on a terminal losing rows: the wordmark (with its "Dozable™ … version" row) goes first, the
    /// name and version straight into the frame's top border (right-aligned), then the frame goes, then 5, 4, 3, 2 and 1
    /// lines — the terminal's top row always kept blank. Every size fits its rows and its width, and never grows as rows go.
    func testThePanelShrinksStepByStepAsRowsGo() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let n = state(record(keep: nil))
        var last = Int.max
        var stages: [String] = []
        for rows in stride(from: 30, through: 1, by: -1) {
            let out = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: rows, depth: .truecolor, version: "0.60.32", now: t0)
            let plain = out.map { Style.strip($0) }
            XCTAssertLessThanOrEqual(out.count, max(1, rows - 1), "\(rows) rows, the top one kept blank (but in a one-row terminal): \(plain)")
            XCTAssertLessThanOrEqual(out.count, last, "never grows as rows go")
            last = out.count
            for r in out { XCTAssertLessThanOrEqual(Style.visibleWidth(r), 79, "\(rows): \(Style.strip(r))") }
            let stage: String
            if plain.contains(where: { $0.contains("█▀▀▄") }) { stage = "wordmark" }
            else if plain.first?.contains("Dozable™") == true && !(plain.first?.hasPrefix("╭") ?? false) { stage = "meta" }
            else if plain.first?.hasPrefix("╭") == true { stage = plain.first!.contains("Dozable™ v0.60.32") ? "border" : "frame" }
            else { stage = "lines\(out.count)" }
            if stages.last != stage { stages.append(stage) }
        }
        XCTAssertEqual(stages, ["wordmark", "border", "lines5", "lines4", "lines3", "lines2", "lines1"])
        // The top row is cleared at every draw and never drawn on.
        let (drawn, top) = NotRunningPanel.frame(["x"], termRows: 2, previousTop: nil)
        XCTAssertEqual(top, 2)
        XCTAssertTrue(drawn.contains("\u{1B}[1;1H\u{1B}[2K") && !drawn.contains("\u{1B}[1;1H\u{1B}[2Kx"))
        let one = Style.strip(NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 2, depth: .truecolor, now: t0)[0])
        XCTAssertTrue(one.hasPrefix("s · Claude Code exited (exit 0)") && one.contains("r restart"), one)
        // The peer's narrow sweep: at 40 columns the border keeps the version alone ("Dozable™" would meet the title).
        let v = NotRunningPanel.rows(n, note: nil, cols: 40, termRows: 12, depth: .none, version: "0.60.32", now: t0)
        XCTAssertTrue(v[0].hasPrefix("╭─") && v[0].contains("v0.60.32") && !v[0].contains("Dozable™"), v[0])
        // In a frame with rows to spare, the keys wrap between keys rather than being cut.
        let framed = NotRunningPanel.rows(n, note: nil, cols: 30, termRows: 12, depth: .none, version: "0.60.32", now: t0)
        XCTAssertTrue(framed[0].hasPrefix("╭─"), "\(framed)")
        XCTAssertFalse(framed.contains { $0.contains("…") }, "nothing cut: \(framed)")
        XCTAssertTrue(framed.contains { $0.contains("d detach") }, "\(framed)")
        // A narrow top border: the version alone, then nothing, before it meets the title.
        let narrow = Style.strip(NotRunningPanel.rows(n, note: nil, cols: 30, termRows: 12, depth: .none, version: "0.60.32", now: t0)[0])
        XCTAssertTrue(narrow.hasPrefix("╭─ s · not running") && !narrow.contains("Dozable™"), narrow)
    }

    /// The owner: "the status in the JSON is probably the important metadata for the agent … include the possible actions".
    /// `sessions screen --json`'s `panel` is exactly what the panel offers, each key with the panel's words and its command.
    func testAnAgentReadsThePanelAsData() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 0, now: t0)
        for n in [state(record(keep: after)), state(record(keep: nil)), state(record(keep: nil), code: 3)] {
            guard case .object(let o) = NotRunningPanel.agentPanel(n, now: t0), case .array(let acts)? = o["actions"] else { return XCTFail("an object") }
            let keys = acts.compactMap { a -> String? in if case .object(let x) = a, case .string(let k)? = x["key"] { return k }; return nil }
            XCTAssertEqual(keys, NotRunningPanel.explained(n).map(\.key), "the panel's keys, in its order")
            for a in acts {
                guard case .object(let x) = a, case .string(let k)? = x["key"], case .string(let does)? = x["does"] else { return XCTFail() }
                XCTAssertEqual(does, NotRunningPanel.explained(n).first { $0.key == k }?.what, "the panel's own words")
                if k == "d" { XCTAssertEqual(x["command"], .null) }
                else if case .string(let c)? = x["command"] { XCTAssertTrue(c.contains("sessions") && c.contains("@mac s"), c) } else { XCTFail("\(k): a command") }
            }
        }
        guard case .object(let kept) = NotRunningPanel.agentPanel(state(record(keep: after)), now: t0) else { return XCTFail() }
        XCTAssertEqual(kept["state"], .string("restarting"))
        XCTAssertEqual(kept["restartIn"], .number(2))
        XCTAssertEqual(kept["kept"], .bool(true))
        guard case .object(let crash) = NotRunningPanel.agentPanel(state(record(keep: nil), code: 3), now: t0) else { return XCTFail() }
        XCTAssertEqual(crash["reason"], .string("crashed"))
        XCTAssertTrue(NotRunningPanel.agentLine(state(record(keep: nil)), now: t0).contains("sessions restart @mac s"))
    }

    /// The owner: "can the middle row of the ///// turn into a progress bar when the countdown is running?" and "should be a
    /// countdown (ie start full width and reduce to 0)"; without the wordmark the bottom border carries it; no countdown, no bar.
    func testTheCountdownFillsTheHatchsMiddleRow() {
        let (after, _) = KeepPolicy.onExit(MacKeep(since: t0).startedNow(t0), pid: 50, code: 0, now: t0)
        let n = state(record(keep: after))
        XCTAssertEqual(NotRunningPanel.progress(n, now: t0.addingTimeInterval(1)) ?? -1, 0.5, accuracy: 0.01)
        func filled(_ s: String) -> Int { Style.strip(s).filter { $0 == "━" }.count }
        let early = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1", now: t0.addingTimeInterval(0.2))
        let late = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1", now: t0.addingTimeInterval(1.8))
        XCTAssertGreaterThan(filled(early[2]), filled(late[2]), "a countdown: full at the start, shorter as it runs")
        let end = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1", now: t0.addingTimeInterval(2))
        XCTAssertEqual(filled(end[2]), 0, "empty at \"now\"")
        let first = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1",
                                         countdownFrom: t0.addingTimeInterval(0.4), now: t0.addingTimeInterval(0.4))
        XCTAssertEqual(filled(first[2]), Style.strip(first[2]).split(separator: " ").last.map { $0.count } ?? -1,
                       "drawn first 0.4 s after the exit: full all the same")
        XCTAssertEqual(filled(early[1]) + filled(early[3]), 0, "the other two hatch rows stay as they are")
        XCTAssertEqual(Style.visibleWidth(early[2]), Style.visibleWidth(late[2]), "the same width, filled or not")
        let small = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 12, depth: .truecolor, version: "1", now: t0.addingTimeInterval(1))
        XCTAssertGreaterThan(filled(small.last!), 0, "no wordmark: the bottom border carries the bar")
        let none = NotRunningPanel.rows(state(record(keep: nil)), note: nil, cols: 80, termRows: 30, depth: .truecolor, now: t0)
        XCTAssertEqual(none.map(filled).reduce(0, +), 0, "no countdown, no bar")
    }

    func testThePanelsKeysAreTheCommandsHostOps() {
        let size = TermSize(cols: 100, rows: 30)
        let r = PanelStep.request(.restart, sandbox: "@mac", session: "s", size: size)
        XCTAssertEqual(r.op, .sessionRestart)
        XCTAssertEqual(r.name, "@mac")
        XCTAssertEqual(r.session, "s")
        XCTAssertNil(r.fresh, "the conversation continues, as doz sessions restart does")
        let e = PanelStep.request(.end, sandbox: "@mac", session: "s", size: size)
        XCTAssertEqual(e.op, .sessionEnd)
        XCTAssertNil(e.onlyRunning)
        let k = PanelStep.request(.keep, sandbox: "@mac", session: "s", size: size)
        XCTAssertEqual(k.op, .sessionKeep)
        XCTAssertEqual(k.keep, true)
        XCTAssertEqual(k.v, HostProtocol.keepVersion)
    }

    func testAnOlderClientSendsNoStay() throws {
        let old = try HostWire.encoder.encode(HostRequest(.attach, name: "@mac"))
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("stay"), "an attach without stay says nothing of it")
        var r = HostRequest(.attach, name: "@mac")
        r.stay = true
        let back = try HostWire.decoder.decode(HostRequest.self, from: try HostWire.encoder.encode(r))
        XCTAssertEqual(back.stay, true)
    }

    /// 840: the panel's frames are synchronized and draw each row over the old one (erase-then-write flickered).
    func testPanelFramesAreSynchronizedAndOverwriteRows() {
        let (out, top) = NotRunningPanel.frame(["one", "two"], termRows: 10, previousTop: 9)
        XCTAssertTrue(out.hasPrefix(NotRunningPanel.syncBegin) && out.hasSuffix(NotRunningPanel.syncEnd), out.debugDescription)
        XCTAssertTrue(out.contains("\u{1B}[\(top);1Hone\u{1B}[0m\u{1B}[K"), out.debugDescription)
        XCTAssertFalse(out.contains("\u{1B}[2Kone") || out.contains("\u{1B}[2Ktwo"), "a row is never erased before it is written")
    }

    /// 840: the frame stays while the panel shows — the panel is laid out in the rows above it (the terminal's less the
    /// frame's), never writes the frame's rows, and the frame says "ended" or "crashed" with the exit code.
    func testThePanelLeavesRoomForTheFrame() {
        for (termRows, reserved) in [(30, 2), (24, 2), (16, 1), (12, 1)] {
            for code: Int32 in [0, 137] {
                let n = state(record(), code: code)
                let rows = NotRunningPanel.rows(n, note: nil, cols: 100, termRows: termRows - reserved, depth: .truecolor, version: "0.60.52")
                XCTAssertLessThanOrEqual(rows.count, termRows - reserved - 1, "\(termRows): row 1 blank, the frame below")
                let (out, top) = NotRunningPanel.frame(rows, termRows: termRows - reserved, previousTop: nil, clear: true)
                XCTAssertGreaterThanOrEqual(top, 2)
                for r in (termRows - reserved + 1)...termRows {
                    XCTAssertFalse(out.contains("\u{1B}[\(r);1H"), "\(termRows) rows, the frame's row \(r) is not the panel's")
                }
                let frame = TerminalFrame.lines(session: "s", place: "@mac", mode: .control, cols: 100, rows: termRows, depth: .truecolor,
                                                key: "Ctrl-]", theme: .neutral, ended: TerminalFrame.Ended(exitCode: n.exitCode.map(Int.init)))
                XCTAssertEqual(frame.count, reserved)
                XCTAssertTrue(Style.strip(frame.last ?? "").contains(code == 0 ? "■ ended — exit 0" : "■ crashed — exit 137"))
                let drawn = String(decoding: TerminalFrameFilter.drawRows(frame.map { Array($0.utf8) }, rows: termRows), as: UTF8.self)
                XCTAssertTrue(drawn.contains("\u{1B}[\(termRows);1H"), "the frame on the terminal's last row")
                XCTAssertTrue(drawn.hasPrefix("\u{1B}7") && drawn.hasSuffix("\u{1B}8"), "the cursor kept")
            }
        }
    }

    /// 840: the panel's own colours on 256 colours are what they were (none is a grey; only greys moved to the ramp).
    func testThePanelsPaletteIsUnchangedOn256Colours() {
        typealias P = NotRunningPanel
        let expected: [(P.RGB, Int)] = [(P.deep, 26), (P.bright, 105), (P.strong, 62), (P.frame, 68), (P.success, 36), (P.warning, 172),
                                        (P.error, 167), (P.deciding, 105), (P.muted, 103)]
        for (c, i) in expected { XCTAssertEqual(P.fg(c, .c256), "\u{1B}[38;5;\(i)m", "\(c)") }
    }
}
