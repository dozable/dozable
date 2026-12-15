import XCTest
import DozableHost
import DozableKit
import DozableTUI
@testable import DozableCLI

/// 879: the session picker's pure parts — its rows in the Ctrl-] menu's order (872), the filter, the keys, `--waiting`'s
/// choice, the screen and the list a script reads. No terminal, no daemon, no store.
final class SessionPickerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func row(_ name: String, _ state: SessionAttention.State? = nil, at: Double = 0, ended: Bool = false, saved: Bool = false,
             gone: Bool = false, folder: String? = nil) -> SessionRow {
        var r = SessionRow(SessionInfo(name: name, pid: ended ? nil : 100, command: "claude", exitCode: ended ? 0 : nil))
        if let state {
            var st = SessionStatus(session: name, state: .idle)
            st.attention = SessionAttention(state: state, since: t0.addingTimeInterval(at))
            r.status = st
        }
        if saved { r.saved = true }
        if gone { r.gone = true }
        r.folder = folder
        return r
    }

    func names(_ rows: [SessionPicker.Row]) -> [String] { rows.map { "\($0.place)/\($0.name)" } }

    /// The 872 order across every place: waiting (longest first), then your turn, then the rest — the menu's own `ordered`.
    func testRowsAreInTheMenusOrderAcrossPlaces() {
        let rows = SessionPicker.rows([
            ("@mac", [row("shell"), row("late", .waiting, at: 50), row("done", .yourTurn, at: 10)]),
            ("lab", [row("claude", .working), row("first", .waiting, at: 5)]),
        ])
        XCTAssertEqual(names(rows), ["lab/first", "@mac/late", "@mac/done", "@mac/shell", "lab/claude"])
        // The same order MenuPanel gives the entries alone.
        XCTAssertEqual(rows.map(\.entry), MenuPanel.ordered(rows.map(\.entry), here: ""))
    }

    func testEndedAndGoneSessionsAreLeftOutAndSavedOnesKept() {
        let rows = SessionPicker.rows([("@mac", [row("old", ended: true), row("lost", gone: true), row("live")]),
                                       ("pi", [row("claude", saved: true)])])
        XCTAssertEqual(names(rows), ["@mac/live", "pi/claude"])
        XCTAssertTrue(rows[1].saved)
        XCTAssertEqual(SessionPicker.stateWords(rows[1], now: t0), "running · asleep")
    }

    func testFilterByNameAnyCaseKeepsTheOrder() {
        let rows = SessionPicker.rows([("@mac", [row("api-claude"), row("web", .waiting), row("API-shell")])])
        XCTAssertEqual(SessionPicker.filtered(rows, "api").map(\.name), ["api-claude", "API-shell"])
        XCTAssertEqual(SessionPicker.filtered(rows, "").count, 3)
        XCTAssertEqual(SessionPicker.filtered(rows, "  ").count, 3)
        XCTAssertTrue(SessionPicker.filtered(rows, "zzz").isEmpty)
        // A place's name is not a session's name.
        XCTAssertTrue(SessionPicker.filtered(rows, "@mac").isEmpty)
    }

    /// `--waiting`: the one that has waited longest; none waiting: nil (the command says so and exits 2).
    func testWaitingPicksTheLongestWaitAndNoneIsNil() {
        let rows = SessionPicker.rows([("@mac", [row("a", .yourTurn, at: 0), row("b", .waiting, at: 30)]),
                                       ("lab", [row("c", .waiting, at: 20)])])
        XCTAssertEqual(SessionPicker.firstWaiting(rows).map { "\($0.place)/\($0.name)" }, "lab/c")
        XCTAssertNil(SessionPicker.firstWaiting(SessionPicker.rows([("@mac", [row("a", .yourTurn), row("b", .working), row("c")])])))
        XCTAssertNil(SessionPicker.firstWaiting([]))
    }

    func testKeysMoveAndLeave() {
        var s = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("alpha"), row("beta"), row("jobs")])]))
        XCTAssertEqual(SessionPicker.handle(.down, &s), .stay)
        XCTAssertEqual(s.current?.name, "beta")
        _ = SessionPicker.handle(.down, &s); _ = SessionPicker.handle(.down, &s)
        XCTAssertEqual(s.current?.name, "jobs", "↓ stops at the last row")
        _ = SessionPicker.handle(.home, &s)
        XCTAssertEqual(s.current?.name, "alpha")
        _ = SessionPicker.handle(.up, &s)
        XCTAssertEqual(s.chosen, 0, "↑ stops at the first row")
        _ = SessionPicker.handle(.end, &s)
        XCTAssertEqual(s.current?.name, "jobs")
        // 894: letters are menu keys now — j does not filter (nor does anything but `/`).
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.char("j")), &s), .stay)
        XCTAssertEqual(s.filter, "")
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.escape), &s), .leave, "Esc with no filter leaves")
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.interrupt), &s), .leave)
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.endOfInput), &s), .leave)
        XCTAssertEqual(SessionPicker.input(.up), .up)
        XCTAssertEqual(SessionPicker.input(.tab), .tab)
        XCTAssertEqual(SessionPicker.input(.space), .other)
    }

    /// 894: Enter, c, w, 1–9 and Shift-1–9 attach at once, each in its mode; the setting swaps only Enter and the digits.
    func testMenuKeysAttachInTheirMode() {
        let rows = SessionPicker.rows([("@mac", [row("alpha"), row("beta"), row("gamma")])])
        var s = SessionPicker.State(all: rows)
        _ = SessionPicker.handle(.down, &s)
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .attach(rows[1], watch: false), "Enter: the default mode, control")
        XCTAssertEqual(SessionPicker.handle(.shiftEnter, &s), .attach(rows[1], watch: true))
        XCTAssertEqual(SessionPicker.handle(.char("c"), &s), .attach(rows[1], watch: false))
        XCTAssertEqual(SessionPicker.handle(.char("w"), &s), .attach(rows[1], watch: true))
        XCTAssertEqual(SessionPicker.handle(.char("3"), &s), .attach(rows[2], watch: false), "3: the third row, control")
        XCTAssertEqual(s.chosen, 2, "the digit chooses its row")
        XCTAssertEqual(SessionPicker.handle(.char("!"), &s), .attach(rows[0], watch: true), "Shift-1 (!): the first row, watched")
        XCTAssertEqual(SessionPicker.handle(.char("@"), &s), .attach(rows[1], watch: true))
        XCTAssertEqual(SessionPicker.handle(.char("4"), &s), .stay, "no fourth row")
        XCTAssertEqual(SessionPicker.handle(.char("$"), &s), .stay)
        XCTAssertEqual(SessionPicker.handle(.char("0"), &s), .stay, "0 names no row")
        XCTAssertEqual(SessionPicker.handle(.char("x"), &s), .stay)

        // ui.picker_default watch: Enter and 1–9 watch, the shifted ones control; c and w as ever.
        var w = SessionPicker.State(all: rows, watchDefault: true)
        XCTAssertEqual(SessionPicker.handle(.enter, &w), .attach(rows[0], watch: true))
        XCTAssertEqual(SessionPicker.handle(.shiftEnter, &w), .attach(rows[0], watch: false))
        XCTAssertEqual(SessionPicker.handle(.char("2"), &w), .attach(rows[1], watch: true))
        XCTAssertEqual(SessionPicker.handle(.char("("), &w), .stay, "Shift-9: no ninth row")
        XCTAssertEqual(SessionPicker.handle(.char("#"), &w), .attach(rows[2], watch: false))
        XCTAssertEqual(SessionPicker.handle(.char("c"), &w), .attach(rows[2], watch: false))
        XCTAssertEqual(SessionPicker.handle(.char("w"), &w), .attach(rows[2], watch: true))

        // No row: nothing attaches.
        var none = SessionPicker.State(all: [])
        for i: SessionPicker.Input in [.enter, .shiftEnter, .char("c"), .char("w"), .char("1"), .char("!")] {
            XCTAssertEqual(SessionPicker.handle(i, &none), .stay)
        }
    }

    func testDigitsAndShiftedDigits() {
        XCTAssertEqual(SessionPicker.digit("1")?.index, 0)
        XCTAssertEqual(SessionPicker.digit("9")?.index, 8)
        XCTAssertEqual(SessionPicker.digit("9")?.shifted, false)
        for (i, c) in "!@#$%^&*(".enumerated() {
            XCTAssertEqual(SessionPicker.digit(c)?.index, i)
            XCTAssertEqual(SessionPicker.digit(c)?.shifted, true)
        }
        XCTAssertNil(SessionPicker.digit("0"))
        XCTAssertNil(SessionPicker.digit(")"))
        XCTAssertNil(SessionPicker.digit("a"))
        XCTAssertNil(SessionPicker.digit("٣"), "only ASCII digits")
    }

    /// Shift-Enter only where the terminal sends it as its own sequence (CSI-u or modifyOtherKeys); plain forms are Enter.
    func testShiftEnterSequences() {
        XCTAssertEqual(SessionPicker.csi("13;2", final: "u"), .shiftEnter)
        XCTAssertEqual(SessionPicker.csi("13;2:1", final: "u"), .shiftEnter, "kitty's event type after the modifier")
        XCTAssertEqual(SessionPicker.csi("13;6", final: "u"), .shiftEnter, "Ctrl-Shift-Enter: Shift is in it")
        XCTAssertEqual(SessionPicker.csi("13", final: "u"), .enter)
        XCTAssertEqual(SessionPicker.csi("13;5", final: "u"), .enter, "Ctrl-Enter is not Shift")
        XCTAssertEqual(SessionPicker.csi("27;2;13", final: "~"), .shiftEnter)
        XCTAssertEqual(SessionPicker.csi("27;1;13", final: "~"), .enter)
        XCTAssertNil(SessionPicker.csi("27;2;9", final: "~"), "Shift-Tab is not Enter")
        XCTAssertNil(SessionPicker.csi("97;2", final: "u"))
        XCTAssertNil(SessionPicker.csi("1", final: "A"))
        XCTAssertNil(SessionPicker.csi("", final: "u"))
    }

    /// 894: `/` opens the filter line — everything typed goes in (digits, c and w too), the list narrows; Enter goes back
    /// to menu keys on the narrowed list, numbered from 1; Esc clears it; Esc again leaves.
    func testSlashFiltersAndEnterAndEscStepBack() {
        let rows = SessionPicker.rows([("@mac", [row("alpha"), row("xw2"), row("cw-2"), row("jobs")])])
        var s = SessionPicker.State(all: rows)
        XCTAssertEqual(SessionPicker.handle(.char("/"), &s), .stay)
        XCTAssertTrue(s.typing)
        for c in "w2" { XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.char(c)), &s), .stay, "\(c) is filter text") }
        XCTAssertEqual(s.filter, "w2")
        XCTAssertEqual(s.visible.map(\.name), ["xw2"])
        _ = SessionPicker.handle(.backspace, &s)
        XCTAssertEqual(s.filter, "w")
        XCTAssertEqual(s.visible.map(\.name), ["xw2", "cw-2"])
        _ = SessionPicker.handle(.char("-"), &s)
        XCTAssertEqual(s.visible.map(\.name), ["cw-2"])
        _ = SessionPicker.handle(.clear, &s)
        XCTAssertEqual(s.filter, "")
        _ = SessionPicker.handle(.char("c"), &s)
        XCTAssertEqual(s.visible.map(\.name), ["cw-2"])
        // Enter: back to the menu keys on the narrowed list — 1 is its first row now.
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .stay)
        XCTAssertFalse(s.typing)
        XCTAssertEqual(s.filter, "c")
        XCTAssertEqual(SessionPicker.handle(.char("1"), &s), .attach(rows[2], watch: false))
        XCTAssertEqual(SessionPicker.handle(.char("2"), &s), .stay, "one row left")
        XCTAssertEqual(SessionPicker.handle(.backspace, &s), .stay, "Backspace edits only while the line is open")
        XCTAssertEqual(s.filter, "c")
        // `/` again: the line opens on the same filter.
        _ = SessionPicker.handle(.char("/"), &s)
        XCTAssertTrue(s.typing)
        XCTAssertEqual(s.filter, "c")
        _ = SessionPicker.handle(.char("x"), &s)
        XCTAssertTrue(s.visible.isEmpty)
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .stay, "closes the line; nothing to attach")
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .stay, "no row matches: Enter does nothing")
        // Esc with a filter applied clears it (and keeps the chosen session where it can); Esc again leaves.
        XCTAssertEqual(SessionPicker.handle(.escape, &s), .stay)
        XCTAssertEqual(s.filter, "")
        XCTAssertEqual(s.visible.count, 4)
        XCTAssertEqual(SessionPicker.handle(.escape, &s), .leave)
        // Esc while typing clears too.
        var t = SessionPicker.State(all: rows)
        _ = SessionPicker.handle(.down, &t); _ = SessionPicker.handle(.down, &t)
        _ = SessionPicker.handle(.char("/"), &t); _ = SessionPicker.handle(.char("2"), &t)
        _ = SessionPicker.handle(.down, &t)
        XCTAssertEqual(t.current?.name, "cw-2", "↑/↓ still move while typing")
        // Owner: Esc while typing clears what is typed and keeps the line open; Esc again closes the line.
        XCTAssertEqual(SessionPicker.handle(.escape, &t), .stay)
        XCTAssertTrue(t.typing, "the filter line stays open")
        XCTAssertEqual(t.filter, "")
        XCTAssertEqual(t.current?.name, "cw-2", "the chosen session stays chosen")
        XCTAssertEqual(SessionPicker.handle(.escape, &t), .stay)
        XCTAssertFalse(t.typing, "the second Esc closes the line")
        XCTAssertEqual(SessionPicker.handle(.escape, &t), .leave, "the third leaves")
        // Ctrl-C leaves from anywhere.
        _ = SessionPicker.handle(.char("/"), &t)
        XCTAssertEqual(SessionPicker.handle(.quit, &t), .leave)
    }

    /// A refresh keeps the chosen session chosen when it moved; gone, the index stays in the list.
    func testRefreshKeepsTheChosenSession() {
        var s = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("a"), row("b"), row("c")])]))
        s.chosen = 1
        s.replace(SessionPicker.rows([("@mac", [row("c"), row("a", .waiting), row("b")])]))
        XCTAssertEqual(s.current?.name, "b")
        s.replace(SessionPicker.rows([("@mac", [row("a")])]))
        XCTAssertEqual(s.current?.name, "a")
        s.replace([])
        XCTAssertNil(s.current)
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .stay)
        // A filter survives a refresh.
        var f = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("api"), row("web")])]))
        f.filter = "w"
        f.replace(SessionPicker.rows([("@mac", [row("api"), row("web"), row("www")])]))
        XCTAssertEqual(f.visible.map(\.name), ["web", "www"])
    }

    func testWaitedWords() {
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(12)), "12 s")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(4 * 60 + 59)), "4 min")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(2 * 3600 + 5)), "2 h")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(3 * 86_400)), "3 d")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(-5)), "0 s")
    }

    func testScreenShowsPlaceStateAndWaitAndFitsTheTerminal() {
        let s = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("shell", folder: "~/app")]),
                                                             ("lab", [row("claude", .waiting, at: 0)])]))
        let lines = SessionPicker.screen(s, cols: 100, rows: 20, now: t0.addingTimeInterval(240))
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(lines[0].contains("1 waiting on you"))
        let first = try? XCTUnwrap(lines.first { $0.contains("claude") })
        XCTAssertTrue(first?.hasPrefix(" ▸ 1  claude") == true, "the waiting one is first, numbered 1 and chosen")
        XCTAssertTrue(first?.contains("lab") == true)
        XCTAssertTrue(first?.contains("waiting on you · 4 min") == true)
        XCTAssertTrue(text.contains("@mac"))
        XCTAssertTrue(text.contains("~/app"))
        XCTAssertTrue(lines.last?.contains("1-9 or c attach") == true)
        XCTAssertTrue(lines.contains { $0.hasPrefix("   2  shell") }, "the second row, numbered 2")
        XCTAssertFalse(text.contains("\u{1B}"), "no colour: no escape")
        XCTAssertLessThanOrEqual(lines.count, 20)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 99 })
        // A short terminal: the chosen row stays on screen, the rest counted.
        let many = SessionPicker.rows([("@mac", (0..<30).map { row("s\($0)") })])
        var st = SessionPicker.State(all: many)
        st.chosen = 25
        let small = SessionPicker.screen(st, cols: 60, rows: 12, now: t0)
        XCTAssertLessThanOrEqual(small.count, 12)
        XCTAssertTrue(small.contains { $0.hasPrefix(" ▸ 26  s25") }, "numbered in the whole list, as the Ctrl-] menu")
        XCTAssertTrue(small.contains { $0.contains("more: ↑↓") })
        // Filtered to nothing, and no sessions at all.
        var f = SessionPicker.State(all: many); f.filter = "zz"
        XCTAssertTrue(SessionPicker.screen(f, cols: 80, rows: 12, now: t0).joined().contains("no session's name has \"zz\""))
        XCTAssertTrue(SessionPicker.screen(SessionPicker.State(all: []), cols: 80, rows: 12, now: t0).joined().contains("no sessions"))
    }

    /// 894: the keys line says what the keys do now — swapped when watching is the default, the filter line's own while
    /// it is open — and fits the terminal; the filter line sits at the bottom, above it.
    func testTheKeysLineAndTheFilterLine() {
        let rows = SessionPicker.rows([("@mac", [row("api"), row("web"), row("www")])])
        var s = SessionPicker.State(all: rows)
        var lines = SessionPicker.screen(s, cols: 100, rows: 20, now: t0)
        XCTAssertEqual(lines.last, " ↑↓ move · 1-9 or c attach · ⇧1-9 or w watch · / filter · tab details · esc quit")
        XCTAssertFalse(lines.contains { $0.contains("filter:") || $0.hasPrefix(" /") }, "no filter line until there is a filter")
        s.watchDefault = true
        XCTAssertEqual(SessionPicker.screen(s, cols: 100, rows: 20, now: t0).last,
                       " ↑↓ move · 1-9 or w watch · ⇧1-9 or c attach · / filter · tab details · esc quit")
        s.watchDefault = false
        // 899: opened from the Ctrl-] menu, Esc goes back to the session it came from.
        var b = SessionPicker.State(all: rows, back: true)
        XCTAssertEqual(SessionPicker.screen(b, cols: 100, rows: 20, now: t0).last,
                       " ↑↓ move · 1-9 or c attach · ⇧1-9 or w watch · / filter · tab details · esc back")
        XCTAssertEqual(SessionPicker.handle(.escape, &b), .leave, "leaving is what goes back")
        // Narrow: the least needed parts go first, and nothing is wider than the terminal.
        let narrow = SessionPicker.screen(s, cols: 57, rows: 20, now: t0)
        XCTAssertEqual(narrow.last, " 1-9 or c attach · ⇧1-9 or w watch · / filter · esc quit")
        XCTAssertTrue(SessionPicker.screen(s, cols: 30, rows: 20, now: t0).allSatisfy { $0.count <= 29 })
        // Typing: the line at the bottom, with the count, and the filter's keys.
        _ = SessionPicker.handle(.char("/"), &s)
        _ = SessionPicker.handle(.char("w"), &s)
        lines = SessionPicker.screen(s, cols: 100, rows: 20, now: t0)
        XCTAssertEqual(lines.last, " type to filter · ⏎ done · ↑↓ move · tab details · esc clear")
        XCTAssertEqual(lines[lines.count - 3], " /w▏  2 of 3")
        XCTAssertEqual(lines[lines.count - 2], "")
        XCTAssertTrue(lines.contains { $0.hasPrefix(" ▸ 1  web") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("   2  www") })
        XCTAssertFalse(lines.contains { $0.contains("api") })
        // Applied: the filter stays shown; Esc clears it.
        _ = SessionPicker.handle(.enter, &s)
        lines = SessionPicker.screen(s, cols: 100, rows: 20, now: t0)
        XCTAssertEqual(lines[lines.count - 3], " filter: w  2 of 3")
        XCTAssertEqual(lines.last, " ↑↓ move · 1-9 or c attach · ⇧1-9 or w watch · / edit filter · tab details · esc clear")
        // A short terminal: the keys line and the chosen row stay.
        let many = SessionPicker.State(all: SessionPicker.rows([("@mac", (0..<30).map { row("s\($0)") })]))
        let short = SessionPicker.screen(many, cols: 80, rows: 6, now: t0)
        XCTAssertEqual(short.count, 6)
        XCTAssertTrue(short.contains { $0.hasPrefix(" ▸ 1   s0") })
        XCTAssertTrue(short.last?.contains("attach") == true)
    }

    /// 894 step 2: Tab opens the detail box for the chosen row; ↑/↓ move it along; its keys are menu keys even in the
    /// filter line; Esc steps back one level: box → filter → leave.
    func testTheDetailBoxKeys() {
        let rows = SessionPicker.rows([("@mac", [row("alpha"), row("cw1"), row("wc2")])])
        var s = SessionPicker.State(all: rows)
        XCTAssertEqual(SessionPicker.handle(.tab, &s), .stay)
        XCTAssertTrue(s.box)
        _ = SessionPicker.handle(.down, &s)
        XCTAssertTrue(s.box, "the box follows the highlight")
        XCTAssertEqual(s.current?.name, "cw1")
        XCTAssertEqual(SessionPicker.handle(.char("/"), &s), .stay)
        XCTAssertFalse(s.typing, "no filter while the box is open")
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .attach(rows[1], watch: false))
        XCTAssertEqual(SessionPicker.handle(.char("w"), &s), .attach(rows[1], watch: true))
        XCTAssertEqual(SessionPicker.handle(.char("3"), &s), .attach(rows[2], watch: false), "a digit jumps to its row and attaches")
        XCTAssertEqual(SessionPicker.handle(.char("!"), &s), .attach(rows[0], watch: true))
        XCTAssertEqual(SessionPicker.handle(.tab, &s), .stay)
        XCTAssertFalse(s.box, "Tab closes it")
        _ = SessionPicker.handle(.tab, &s)
        XCTAssertEqual(SessionPicker.handle(.escape, &s), .stay)
        XCTAssertFalse(s.box, "Esc closes the box first")
        XCTAssertEqual(SessionPicker.handle(.escape, &s), .leave)

        // In the filter line: Tab stops the typing while the box is open — c and w are menu keys, never filter text.
        var f = SessionPicker.State(all: rows)
        _ = SessionPicker.handle(.char("/"), &f)
        _ = SessionPicker.handle(.char("c"), &f)
        XCTAssertEqual(f.visible.map(\.name), ["cw1", "wc2"])
        _ = SessionPicker.handle(.tab, &f)
        XCTAssertTrue(f.box)
        _ = SessionPicker.handle(.down, &f)
        XCTAssertEqual(SessionPicker.handle(.char("c"), &f), .attach(rows[2], watch: false))
        XCTAssertEqual(f.filter, "c", "nothing typed into the filter")
        XCTAssertEqual(SessionPicker.handle(.backspace, &f), .stay)
        XCTAssertEqual(f.filter, "c")
        // Esc: the box, then the filter, then leave.
        XCTAssertEqual(SessionPicker.handle(.escape, &f), .stay)
        XCTAssertFalse(f.box)
        XCTAssertTrue(f.typing, "back to typing")
        _ = SessionPicker.handle(.char("2"), &f)
        XCTAssertEqual(f.filter, "c2")
        XCTAssertEqual(SessionPicker.handle(.escape, &f), .stay)
        XCTAssertEqual(f.filter, "")
        XCTAssertTrue(f.typing, "what was typed is cleared; the line stays open")
        XCTAssertEqual(SessionPicker.handle(.escape, &f), .stay)
        XCTAssertFalse(f.typing)
        XCTAssertEqual(SessionPicker.handle(.escape, &f), .leave)

        // No row: Tab opens nothing; a filter that leaves none closes it.
        var none = SessionPicker.State(all: [])
        _ = SessionPicker.handle(.tab, &none)
        XCTAssertFalse(none.box)
        var g = SessionPicker.State(all: rows)
        _ = SessionPicker.handle(.char("/"), &g)
        _ = SessionPicker.handle(.tab, &g)
        _ = SessionPicker.handle(.tab, &g)
        XCTAssertTrue(g.typing && !g.box)
        _ = SessionPicker.handle(.char("z"), &g)
        _ = SessionPicker.handle(.tab, &g)
        XCTAssertFalse(g.box)
    }

    /// The box shows what the listing has, and leaves out what it has not.
    func testTheDetailBoxFacts() {
        var r = row("claude", .waiting, at: 0, folder: "/Users/x/app")
        r.fenced = true
        r.clients = 2
        r.openedAt = t0.addingTimeInterval(-7200)
        r.workspace = "team"
        r.status?.updatedAt = t0.addingTimeInterval(-60)
        let mac = SessionPicker.rows([("@mac", [r])])[0]
        let facts = Dictionary(uniqueKeysWithValues: SessionPicker.details(mac, now: t0.addingTimeInterval(240)).map { ($0.label, $0.value) })
        XCTAssertEqual(facts["state"], "◆ waiting on you · for 4 min", "the menu's word, and for how long")
        XCTAssertEqual(facts["program"], "Claude Code")
        XCTAssertEqual(facts["runs"], "this Mac (@mac)")
        XCTAssertEqual(facts["fence"], "fenced")
        XCTAssertEqual(facts["attached"], "2 terminals")
        XCTAssertEqual(facts["started"], "2 h ago")
        XCTAssertEqual(facts["last activity"], "5 min ago")
        XCTAssertEqual(facts["workspace"], "team")
        XCTAssertNil(facts["kept"])
        // A sandbox's sleeping session: no start, no report, no folder.
        var b = row("shell", saved: true)
        b.savedAt = t0.addingTimeInterval(-180)
        let box = SessionPicker.rows([("lab", [b])])[0]
        let bf = Dictionary(uniqueKeysWithValues: SessionPicker.details(box, now: t0).map { ($0.label, $0.value) })
        XCTAssertEqual(bf["state"], "running · asleep (saved 3 min ago)")
        XCTAssertEqual(bf["runs"], "sandbox lab")
        XCTAssertEqual(bf["fence"], "its sandbox")
        XCTAssertEqual(bf["attached"], "no terminal")
        XCTAssertNil(bf["started"])
        XCTAssertNil(bf["last activity"])
        XCTAssertNil(bf["folder"])
        // Bypassed and unfenced: said.
        var u = row("yolo")
        u.fenced = false
        u.bypassed = true
        let uf = SessionPicker.details(SessionPicker.rows([("@mac", [u])])[0], now: t0)
        XCTAssertEqual(uf.first { $0.label == "fence" }?.value, "No fence · bypasses its permissions")
    }

    /// The box under the list, framed, for the chosen row; too few rows: the box alone, with the keys line.
    func testTheDetailBoxOnScreen() {
        var r = row("claude", folder: "/tmp/app")
        r.clients = 1
        let rows = SessionPicker.rows([("@mac", [row("shell"), r])])
        var s = SessionPicker.State(all: rows)
        _ = SessionPicker.handle(.down, &s)
        _ = SessionPicker.handle(.tab, &s)
        let lines = SessionPicker.screen(s, cols: 80, rows: 24, now: t0)
        XCTAssertLessThanOrEqual(lines.count, 24)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 79 })
        let top = try? XCTUnwrap(lines.firstIndex { $0.hasPrefix("╭─ claude ") })
        XCTAssertNotNil(top, "the box's title is the chosen session")
        XCTAssertTrue(lines.contains { $0.hasPrefix(" ▸ 2  claude") }, "the list stays above it")
        XCTAssertTrue(lines.contains { $0.hasPrefix("│ attached") && $0.contains("1 terminal") && $0.hasSuffix("│") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("╰") && $0.contains("tab closes") && $0.hasSuffix("╯") })
        XCTAssertEqual(lines.first { $0.hasPrefix("╭") }?.count, 79, "as wide as the screen")
        XCTAssertEqual(lines.last, " ↑↓ move · 1-9 or c attach · ⇧1-9 or w watch · tab close · esc back")
        // Too short for both: the box takes the screen (the keys line stays).
        let small = SessionPicker.screen(s, cols: 80, rows: 12, now: t0)
        XCTAssertLessThanOrEqual(small.count, 12)
        XCTAssertTrue(small[0].hasPrefix("╭─ claude "))
        XCTAssertFalse(small.contains { $0.contains("▸") }, "no list")
        XCTAssertTrue(small.last?.contains("tab close") == true)
        // Very short: the facts are cut, the frame kept.
        let tiny = SessionPicker.screen(s, cols: 80, rows: 6, now: t0)
        XCTAssertLessThanOrEqual(tiny.count, 6)
        XCTAssertTrue(tiny.contains { $0.hasPrefix("╰") })
        // The main keys line names Tab.
        s.box = false
        XCTAssertTrue(SessionPicker.screen(s, cols: 100, rows: 24, now: t0).last?.contains("tab details") == true)
    }

    func testTheWordmarkHeaderOnlyWithRoomAndWhenAsked() {
        let many = SessionPicker.rows([("@mac", (0..<30).map { row("s\($0)", $0 == 0 ? .waiting : nil) })])
        var st = SessionPicker.State(all: many)
        st.chosen = 29
        let mark = NotRunningPanel.wordmark[1]
        let big = SessionPicker.screen(st, cols: 80, rows: 24, now: t0, wordmark: true, version: "9.9.9", command: "doz")
        let text = big.joined(separator: "\n")
        XCTAssertTrue(text.contains(mark), "the wordmark, as the Ctrl-] menu draws it")
        XCTAssertTrue(text.contains("Dozable™") && text.contains("v9.9.9"))
        XCTAssertTrue(text.contains("╱"), "the hatch fields")
        XCTAssertTrue(big.contains { $0.hasPrefix(" Sessions") && $0.contains("1 waiting on you") }, "the title under it")
        XCTAssertLessThanOrEqual(big.count, 24)
        XCTAssertTrue(big.allSatisfy { $0.count <= 79 })
        XCTAssertTrue(big.contains { $0.hasPrefix(" ▸ 30  s29") }, "the chosen row still on screen")
        XCTAssertTrue(big.last?.contains("1-9 or c attach") == true)
        // Off, or a terminal too small for it: the one-line title.
        for lines in [SessionPicker.screen(st, cols: 80, rows: 24, now: t0, wordmark: false, version: "9.9.9"),
                      SessionPicker.screen(st, cols: 47, rows: 24, now: t0, wordmark: true),
                      SessionPicker.screen(st, cols: 80, rows: 17, now: t0, wordmark: true)] {
            XCTAssertFalse(lines.joined().contains(mark))
            XCTAssertTrue(lines[0].hasPrefix(" Dozable · sessions"))
        }
        // An install beside doz (doz-dev) says which one, in the wordmark's title and in the one-line title.
        let dev = SessionPicker.screen(st, cols: 80, rows: 24, now: t0, wordmark: true, version: "9.9.9", command: "doz-dev")
        XCTAssertTrue(dev.contains { $0.contains("Dozable™ doz-dev") && $0.contains("v9.9.9") })
        XCTAssertTrue(dev.allSatisfy { $0.count <= 79 })
        let small = SessionPicker.screen(st, cols: 80, rows: 17, now: t0, wordmark: true, command: "doz-dev")
        XCTAssertTrue(small[0].hasPrefix(" Dozable doz-dev · sessions"))
        XCTAssertFalse(big.joined().contains("doz-dev"), "plain doz: no name added")
    }

    func testPlainListAndJSONListing() throws {
        let rows = SessionPicker.rows([("@mac", [row("shell")]), ("lab", [row("claude", .waiting, at: 0)])])
        let plain = SessionPicker.plain(rows, now: t0.addingTimeInterval(60))
        let lines = plain.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines[0].hasPrefix("PLACE"))
        XCTAssertTrue(lines[1].hasPrefix("lab") && lines[1].contains("claude") && lines[1].contains("waiting on you · 1 min"))
        XCTAssertTrue(lines[2].hasPrefix("@mac"))
        XCTAssertEqual(SessionPicker.plain([], now: t0), "")

        let l = SessionPicker.listing(rows)
        XCTAssertEqual(l.sessions.map(\.session), ["claude", "shell"])
        XCTAssertEqual(l.sessions[0].place, "lab")
        XCTAssertEqual(l.sessions[0].state, "waiting")
        XCTAssertEqual(l.sessions[0].words, "waiting on you")
        XCTAssertEqual(l.sessions[0].since, t0)
        XCTAssertNil(l.sessions[1].state)
        let data = try HostWire.encoder.encode(l)
        XCTAssertEqual(try HostWire.decoder.decode(SessionPicker.Listing.self, from: data), l)
    }

    /// `doz attach` takes no name now; `doz a` is the same command; `-w` / `--waiting` the direct jump.
    func testBareAttachTheShortFormAndWaiting() throws {
        let bare = try XCTUnwrap(DozableCommand.parseAsRoot(["attach"]) as? Attach)
        XCTAssertNil(bare.name)
        XCTAssertFalse(bare.waiting)
        let short = try XCTUnwrap(DozableCommand.parseAsRoot(["a", "-w"]) as? Attach)
        XCTAssertNil(short.name)
        XCTAssertTrue(short.waiting)
        XCTAssertTrue(try XCTUnwrap(DozableCommand.parseAsRoot(["attach", "--waiting"]) as? Attach).waiting)
        let named = try XCTUnwrap(DozableCommand.parseAsRoot(["a", "--", "@mac", "-odd"]) as? Attach)
        XCTAssertEqual(named.name, "@mac")
        XCTAssertEqual(named.session, "-odd", "after --, a session name is never an option (the menu's terminal passes it so)")
    }

    func testTheEmptyOfferStartsAHoldOrLeaves() {
        XCTAssertEqual(SessionPicker.startChoice(.char("h")), ["hold"])
        XCTAssertEqual(SessionPicker.startChoice(.char("c")), ["hold", "claude"])
        XCTAssertNil(SessionPicker.startChoice(.escape))
        XCTAssertNil(SessionPicker.startChoice(.char("x")))
    }
}
