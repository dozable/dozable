import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableTUI
import DozableKit

/// 824: the Ctrl-] menu as a panel — its rows at each size, the confirmations, the list's scrolling, the opening's steps
/// and the keys.
final class MenuPanelTests: XCTestCase {
    private let esc = "\u{1B}"

    private let sessions: [MenuPanel.Entry] = [
        .init(name: "studio", program: "Claude Code", agent: "idle", folder: "~/doz-workspaces/studio", kept: true, fenced: true),
        .init(name: "engine", program: "Claude Code", agent: "working", folder: "~/doz-team/grp/engine", fenced: true),
        .init(name: "sch1", program: "Claude Code", agent: "done", folder: "~/doz-team/sched", kept: true, fenced: false),
        .init(name: "svc-gweb", program: "python3", folder: "~/doz-workspaces/studio", kept: true, fenced: true),
        .init(name: "gm3", program: "Claude Code", agent: "idle", folder: "~/doz-team/admin", kept: true, fenced: false),
        .init(name: "engine-cy", program: "Claude Code", agent: "working", folder: "~/doz-team/grp/engine", fenced: true),
    ]

    private func model(_ attached: Int = 0, chosen: Int? = nil, watching: Bool = false, confirm: MenuPanel.Confirm? = nil,
                       note: String? = nil, list: [MenuPanel.Entry]? = nil) -> MenuPanel.Model {
        let all = list ?? sessions
        return MenuPanel.Model(session: all[attached].name, place: MenuPanel.place(sandbox: "@mac", current: all[attached]),
                               listTitle: MenuPanel.listTitle(sandbox: "@mac"), sessions: all, chosen: chosen ?? attached,
                               watching: watching, canKeep: true, confirm: confirm, note: note)
    }

    private func plain(_ rows: [String]?) -> [String] { (rows ?? []).map { Style.strip($0) } }

    func testALargeTerminalHasTheWordmarkTheListAndEveryKeyExplained() throws {
        let rows = try XCTUnwrap(MenuPanel.rows(model(), cols: 120, termRows: 40, depth: .truecolor, version: "0.60.39"))
        let p = plain(rows)
        XCTAssertTrue(p[0].contains("Dozable™") && p[0].contains("v0.60.39"), p[0])
        XCTAssertTrue(p[1].contains("█▀▀▄ ▄▀▀▄ ▀▀▀█"), "the static wordmark: \(p[1])")
        XCTAssertTrue(p[4].hasPrefix("╭─ studio ") && p[4].contains("this Mac · fenced") && p[4].hasSuffix("─╮"), p[4])
        XCTAssertFalse(p[4].contains("Dozable™"), "with the wordmark the brand is not in the border")
        XCTAssertTrue(p[5].contains("● Claude Code · idle · kept running · you are in control"), p[5])
        XCTAssertTrue(p.contains { $0.contains("Sessions on this Mac") })
        let here = try XCTUnwrap(p.first { $0.contains("← here") })
        XCTAssertTrue(here.contains("▸ 1  studio") && here.contains("idle") && here.contains("~/doz-workspaces/studio"), here)
        XCTAssertTrue(p.contains { $0.contains("6  engine-cy") }, "every session listed")
        for k in ["w   watch", "r   restart", "e   end", "k   stop keeping", "d   detach", "esc back"] {
            XCTAssertTrue(p.contains { $0.contains(k) }, "explained: \(k)")
        }
        XCTAssertTrue(p.contains { $0.contains("stop Claude Code and start it again (the same conversation)") })
        XCTAssertTrue(p.last!.hasPrefix("╰") && p.last!.contains("Ctrl-] again detaches") && p.last!.hasSuffix("─╯"), p.last!)
        XCTAssertLessThanOrEqual(rows.count, 40 - MenuPanel.programRows)
    }

    func testAStandardTerminalHasItsKeysOnWrappedLines() throws {
        let p = plain(try XCTUnwrap(MenuPanel.rows(model(), cols: 80, termRows: 24, depth: .truecolor, version: "0.60.39")))
        XCTAssertLessThanOrEqual(p.count, 20, "the program keeps 4 rows")
        XCTAssertTrue(p[1].contains("█▀▀▄"), "24 rows still have the wordmark")
        XCTAssertTrue(p.contains { $0.contains("↑↓ choose • enter switch • w watch") }, p.joined(separator: "\n"))
        XCTAssertFalse(p.contains { $0.contains("read only: your keys") }, "not explained under 30 rows")
        XCTAssertTrue(p.contains { $0.contains("k stop keeping") && $0.contains("d detach") || $0.contains("esc back") })
    }

    func testWithoutTheWordmarkTheBrandMovesIntoTheBorder() throws {
        let p = plain(try XCTUnwrap(MenuPanel.rows(model(), cols: 60, termRows: 16, depth: .none, version: "0.60.39")))
        XCTAssertLessThanOrEqual(p.count, 12)
        XCTAssertTrue(p[0].hasPrefix("╭─ studio ") && p[0].contains("v0.60.39"), p[0])
        XCTAssertTrue(p.contains { $0.contains("more: ↑↓") }, "the list is cut, and says how many are hidden")
    }

    func testATinyTerminalKeepsTheOneLineMenu() {
        XCTAssertNil(MenuPanel.rows(model(), cols: 44, termRows: 8, depth: .truecolor))
        XCTAssertNil(MenuPanel.rows(model(), cols: 20, termRows: 40, depth: .truecolor), "too narrow")
    }

    func testEveryRowFitsAndNoColourHasNoEscape() {
        for (cols, termRows) in [(120, 40), (100, 30), (80, 24), (60, 16), (48, 18), (40, 12), (31, 30), (200, 60)] {
            for d in [MenuPanel.Depth.none, .basic, .c256, .truecolor] {
                for m in [model(), model(4, chosen: 1, watching: true), model(1, confirm: .restart), model(0, confirm: .end, note: "end refused: it is not running")] {
                    guard let rows = MenuPanel.rows(m, cols: cols, termRows: termRows, depth: d, version: "0.60.39") else { continue }
                    XCTAssertLessThanOrEqual(rows.count, termRows - MenuPanel.programRows, "\(cols)×\(termRows)")
                    for r in rows {
                        XCTAssertLessThanOrEqual(Style.visibleWidth(r), cols - 1, "\(cols)×\(termRows) \(d): \(Style.strip(r))")
                        if d == .none { XCTAssertFalse(r.contains(esc), "no escape with colour off: \(r)") }
                    }
                    if d == .truecolor {
                        let off = MenuPanel.rows(m, cols: cols, termRows: termRows, depth: .none, version: "0.60.39")
                        XCTAssertEqual(rows.map { Style.strip($0) }, off, "the same words with colour off (\(cols)×\(termRows))")
                    }
                }
            }
        }
    }

    func testTheConfirmations() throws {
        let end = plain(try XCTUnwrap(MenuPanel.rows(model(0, confirm: .end), cols: 80, termRows: 24)))
        XCTAssertTrue(end.contains { $0.contains("End studio?") })
        XCTAssertTrue(end.contains { $0.contains("Claude Code stops now and stays ended until you start it.") })
        XCTAssertTrue(end.contains { $0.contains("It is kept running, but an end you choose is never restarted.") }, "a kept session")
        XCTAssertFalse(end.contains { $0.contains("It is working right now") }, "idle")
        XCTAssertTrue(end.contains { $0.contains("y end it • n cancel • esc cancel") })
        XCTAssertFalse(end.contains { $0.contains("Sessions on this Mac") }, "the question replaces the list and the keys")

        let restart = plain(try XCTUnwrap(MenuPanel.rows(model(1, confirm: .restart), cols: 80, termRows: 24)))
        XCTAssertTrue(restart.contains { $0.contains("Restart engine?") })
        XCTAssertTrue(restart.contains { $0.contains("with the same conversation.") })
        XCTAssertTrue(restart.contains { $0.contains("It is working right now: what it is doing is interrupted.") })
        XCTAssertFalse(restart.contains { $0.contains("It is kept running") })
        XCTAssertTrue(restart.contains { $0.contains("y restart it • n cancel • esc cancel") })

        // In colour: the end's question in the error colour, the restart's in the warning colour.
        let red = try XCTUnwrap(MenuPanel.rows(model(0, confirm: .end), cols: 80, termRows: 24, depth: .truecolor))
        XCTAssertTrue(red.contains { $0.contains("38;2;224;62;94mEnd studio?") })
        let amber = try XCTUnwrap(MenuPanel.rows(model(1, confirm: .restart), cols: 80, termRows: 24, depth: .truecolor))
        XCTAssertTrue(amber.contains { $0.contains("38;2;217;142;26mRestart engine?") })
    }

    func testAPanelNeverShrinksWhileOpen() throws {
        let full = try XCTUnwrap(MenuPanel.rows(model(), cols: 80, termRows: 24))
        let ask = try XCTUnwrap(MenuPanel.rows(model(0, confirm: .end), cols: 80, termRows: 24, atLeast: full.count))
        XCTAssertEqual(ask.count, full.count, "blank rows inside the frame")
        XCTAssertTrue(Style.strip(ask.last!).hasPrefix("╰"))
        XCTAssertEqual(MenuPanel.rows(model(0, confirm: .end), cols: 80, termRows: 24, atLeast: 99)?.count, 20, "never past the budget")
    }

    func testTheListScrollsToTheChosenRow() throws {
        let many = (1...12).map { MenuPanel.Entry(name: "s\($0)", program: "zsh", folder: "~/p") }
        let top = plain(try XCTUnwrap(MenuPanel.rows(model(0, list: many), cols: 80, termRows: 24)))
        XCTAssertTrue(top.contains { $0.contains("▸ 1   s1") }, "numbers padded to the widest")
        let hidden = try XCTUnwrap(top.first { $0.contains("more: ↑↓") })
        let shown = top.filter { $0.contains("  s") && $0.contains("~/p") }.count
        XCTAssertTrue(hidden.contains("(\(12 - shown) more: ↑↓)"), hidden)
        let low = plain(try XCTUnwrap(MenuPanel.rows(model(0, chosen: 10, list: many), cols: 80, termRows: 24)))
        XCTAssertTrue(low.contains { $0.contains("▸ 11  s11") }, low.joined(separator: "\n"))
        XCTAssertFalse(low.contains { $0.contains(" 1   s1 ") }, "scrolled past the first")
        XCTAssertFalse(low.contains { $0.contains("← here") }, "the attached one scrolled out of view")
    }

    func testWatchingSaysSoAndOffersControl() throws {
        let p = plain(try XCTUnwrap(MenuPanel.rows(model(4, chosen: 1, watching: true), cols: 100, termRows: 30)))
        XCTAssertTrue(p.contains { $0.contains("you are watching (read only)") })
        XCTAssertTrue(p.contains { $0.contains("c   control") && $0.contains("type into gm3 again") })
        XCTAssertTrue(p.contains { $0.contains("▸ 2  engine") })
        XCTAssertTrue(p.contains { $0.contains("5  gm3") && $0.contains("← here") })
        XCTAssertTrue(p.contains { $0.hasPrefix("╭─ gm3 ") && $0.contains("this Mac · no fence") })
    }

    func testASandboxSaysItsSandboxAndHasNoKeep() throws {
        let e = MenuPanel.Entry(name: "claude", program: "Claude Code", agent: "idle", folder: nil)
        let m = MenuPanel.Model(session: "claude", place: MenuPanel.place(sandbox: "lab", current: e), listTitle: MenuPanel.listTitle(sandbox: "lab"),
                                sessions: [e], chosen: 0)
        let p = plain(try XCTUnwrap(MenuPanel.rows(m, cols: 120, termRows: 40)))
        XCTAssertTrue(p.contains { $0.contains("╭─ claude ") && $0.contains(" lab ") })
        XCTAssertTrue(p.contains { $0.contains("Sessions in lab") })
        XCTAssertFalse(p.contains { $0.contains("keep running") || $0.contains("stop keeping") })
        XCTAssertEqual(MenuPanel.action(.char("k"), m), .none)
    }

    func testTheEntryOfASessionRow() {
        var r = SessionRow(SessionInfo(name: "studio", pid: 1, clients: 1, command: "/usr/local/bin/claude --x"))
        r.status = SessionStatus(session: "studio", state: .working)
        r.folder = NSHomeDirectory() + "/p"
        r.fenced = true
        let e = MenuPanel.Entry(r)
        XCTAssertEqual(e.program, "Claude Code")
        XCTAssertEqual(e.agent, "working")
        XCTAssertEqual(e.folder, "~/p")
        XCTAssertFalse(e.kept)
        XCTAssertEqual(MenuPanel.place(sandbox: "@mac", current: e), "this Mac · fenced")
    }

    func testTheOpeningGrowsInFourSteps() {
        XCTAssertEqual(MenuPanel.revealSteps(20), [5, 10, 15, 20])
        XCTAssertEqual(MenuPanel.revealSteps(2), [1, 2])
        XCTAssertEqual(MenuPanel.revealSteps(0), [])
        XCTAssertTrue(MenuPanel.reveals(depth: .truecolor, motion: "auto", countingDown: false))
        XCTAssertFalse(MenuPanel.reveals(depth: .none, motion: "auto", countingDown: false), "no colour: drawn at once")
        XCTAssertFalse(MenuPanel.reveals(depth: .truecolor, motion: "reduced", countingDown: false))
        XCTAssertFalse(MenuPanel.reveals(depth: .truecolor, motion: "always", countingDown: true), "never during a countdown")
        // A step's rows are the panel's TOP rows, drawn at the bottom of the screen.
        let (out, top) = MenuPanel.frame(["a", "b"], termRows: 24)
        XCTAssertEqual(top, 23)
        XCTAssertEqual(out, "\(esc)7\(esc)[0m\(esc)[23;1H\(esc)[2Ka\(esc)[0m\(esc)[24;1H\(esc)[2Kb\(esc)[0m\(esc)8")
    }

    func testTheKeys() {
        XCTAssertEqual(MenuPanel.decode(Array("\(esc)[A".utf8)), .up)
        XCTAssertEqual(MenuPanel.decode(Array("\(esc)OB".utf8)), .down)
        XCTAssertEqual(MenuPanel.decode([0x0D]), .enter)
        XCTAssertEqual(MenuPanel.decode(Array("\(esc)[13u".utf8)), .enter, "kitty Enter")
        XCTAssertEqual(MenuPanel.decode([0x1B]), .escape)
        XCTAssertEqual(MenuPanel.decode(Array("\(esc)[107u".utf8)), .char("k"))
        XCTAssertEqual(MenuPanel.decode(Array("\(esc)[107;1:3u".utf8)), .release)

        let m = model(0)
        XCTAssertEqual(MenuPanel.action(.char("x"), m), .none, "an unknown key is ignored (the panel stays)")
        XCTAssertEqual(MenuPanel.action(.char("j"), m), .none, "j/k do not move: k is keep running")
        XCTAssertEqual(MenuPanel.action(.down, m), .move(1))
        XCTAssertEqual(MenuPanel.action(.up, m), .none, "the top already")
        XCTAssertEqual(MenuPanel.action(.down, model(0, chosen: 5)), .none, "the bottom already")
        XCTAssertEqual(MenuPanel.action(.enter, model(0, chosen: 2)), .switchTo(2))
        XCTAssertEqual(MenuPanel.action(.char("3"), m), .switchTo(2))
        XCTAssertEqual(MenuPanel.action(.char("9"), m), .none, "no ninth session")
        XCTAssertEqual(MenuPanel.action(.char("n"), m), .next)
        XCTAssertEqual(MenuPanel.action(.char("p"), m), .previous)
        XCTAssertEqual(MenuPanel.action(.char("w"), m), .watch)
        XCTAssertEqual(MenuPanel.action(.char("c"), m), .none)
        XCTAssertEqual(MenuPanel.action(.char("c"), model(0, watching: true)), .control)
        XCTAssertEqual(MenuPanel.action(.char("r"), m), .ask(.restart))
        XCTAssertEqual(MenuPanel.action(.char("e"), model(0, watching: true)), .ask(.end), "a watcher may end it too, after the question")
        // 828: q asks first; a held session's quit is "quit and release the hold session (unhold)".
        XCTAssertEqual(MenuPanel.action(.char("q"), model(0)), .ask(.quit))
        var held = model(0)
        held.sessions[0].held = true
        XCTAssertTrue(MenuPanel.keys(held).contains { $0.key == "q" && $0.what.hasPrefix("quit and release the hold session (unhold)") })
        XCTAssertTrue(MenuPanel.keys(model(0)).contains { $0.key == "q" && $0.what == "end it and leave: back to your shell · Q: no question" })
        // 859: Shift-Q is q answered yes — no question, the same quit (a held session's unhold); a watcher as q allows it.
        XCTAssertEqual(MenuPanel.action(.char("Q"), model(0)), .confirm(.quit))
        XCTAssertEqual(MenuPanel.action(.char("Q"), held), .confirm(.quit))
        XCTAssertEqual(MenuPanel.action(.char("q"), model(0, watching: true)), MenuPanel.action(.char("q"), model(0)), "a watcher: q as for anyone")
        XCTAssertEqual(MenuPanel.action(.char("Q"), model(0, watching: true)), .confirm(.quit), "and Q mirrors it")
        XCTAssertEqual(MenuPanel.action(.char("Q"), model(0, confirm: .end)), .none, "while another question is open, Q is no answer")
        XCTAssertEqual(MenuPanel.action(.char("k"), m), .keep(false), "kept: k stops keeping it")
        XCTAssertEqual(MenuPanel.action(.char("k"), model(1)), .keep(true))
        XCTAssertEqual(MenuPanel.action(.char("d"), m), .detach)
        XCTAssertEqual(MenuPanel.action(.escape, m), .close)

        let asking = model(0, confirm: .end)
        XCTAssertEqual(MenuPanel.action(.char("y"), asking), .confirm(.end))
        XCTAssertEqual(MenuPanel.action(.char("n"), asking), .cancel)
        XCTAssertEqual(MenuPanel.action(.escape, asking), .cancel)
        XCTAssertEqual(MenuPanel.action(.char("d"), asking), .none, "only y, n and Esc answer")
        XCTAssertEqual(MenuPanel.action(.enter, asking), .none)
    }

    /// 865: z — what fg would do after Ctrl-Z: a row of its own, its action, never a watcher's.
    func testZContinuesTheProgramButNotForAWatcher() throws {
        XCTAssertTrue(MenuPanel.keys(model(0)).contains { $0.key == "z" && $0.name == "continue" && $0.what == "bring Claude Code back after Ctrl-Z (what fg would do)" })
        XCTAssertEqual(MenuPanel.action(.char("z"), model(0)), .continueProgram)
        XCTAssertFalse(MenuPanel.keys(model(0, watching: true)).contains { $0.key == "z" }, "a watcher is not offered it")
        XCTAssertEqual(MenuPanel.action(.char("z"), model(0, watching: true)), .none, "and may not use it")
        XCTAssertEqual(MenuPanel.action(.char("z"), model(0, confirm: .end)), .none, "no answer to another question")
        let p = plain(try XCTUnwrap(MenuPanel.rows(model(), cols: 120, termRows: 40)))
        XCTAssertTrue(p.contains { $0.contains("z   continue") && $0.contains("what fg would do") }, p.joined(separator: "\n"))
        XCTAssertEqual(MenuPanel.keyAction("z", model(0)), .continueProgram, "a click on it is the key")
    }

    func testTheUnkeepStepIsExactlyTheUnkeepCommandsRequest() {
        let r = PanelStep.request(.unkeep, sandbox: "@mac", session: "s", size: TermSize(cols: 80, rows: 24))
        XCTAssertEqual(r.op, .sessionKeep)
        XCTAssertEqual(r.session, "s")
        XCTAssertEqual(r.keep, false)
        XCTAssertEqual(r.v, HostProtocol.keepVersion)
    }

    /// A redraw after the terminal lost rows clears what the old panel left above the new one; none without `clearFrom`.
    func testARedrawClearsTheRowsAnOlderPanelLeftAbove() {
        let rows = ["a", "b", "c"]
        let (plain, top) = MenuPanel.frame(rows, termRows: 10)
        XCTAssertEqual(top, 8)
        XCTAssertFalse(plain.contains("\u{1B}[5;1H"))
        let (cleared, _) = MenuPanel.frame(rows, termRows: 10, clearFrom: 5)
        for r in 5...7 { XCTAssertTrue(cleared.contains("\u{1B}[\(r);1H\u{1B}[2K"), "row \(r) cleared") }
        XCTAssertFalse(cleared.contains("\u{1B}[4;1H"))
        XCTAssertEqual(MenuPanel.frame(rows, termRows: 10, clearFrom: 9).0, plain, "nothing above to clear")
    }
    /// 825: `t` opens the frame theme chooser: one row per theme with a sample of its real row inside the box, the one set
    /// now marked; ↑/↓ choose, Enter saves, Esc goes back.
    func testTheFrameThemeChooser() throws {
        var m = model(0)
        m.framePlace = "@mac"
        XCTAssertEqual(MenuPanel.action(.char("t"), m), .themes)
        XCTAssertEqual(MenuPanel.action(.char("t"), model(0, watching: true)), .themes, "watching too")
        XCTAssertEqual(MenuPanel.action(.char("t"), model(0, confirm: .end)), .none, "not at a question")
        let p0 = plain(MenuPanel.rows(m, cols: 120, termRows: 40))
        XCTAssertTrue(p0.contains { $0.contains("t   frame theme") })
        XCTAssertTrue(plain(MenuPanel.rows(m, cols: 80, termRows: 24)).contains { $0.contains("t frame theme") })

        m.chooser = 3                                       // 840: neutral first — gradient is the fourth
        m.theme = .inverse
        XCTAssertEqual(MenuPanel.action(.up, m), .chooseTheme(2))
        XCTAssertEqual(MenuPanel.action(.down, m), .chooseTheme(4))
        XCTAssertEqual(MenuPanel.action(.enter, m), .saveTheme(.gradient))
        XCTAssertEqual(MenuPanel.action(.escape, m), .closeThemes)
        XCTAssertEqual(MenuPanel.action(.char("d"), m), .none, "only the chooser's keys")
        XCTAssertEqual(MenuPanel.action(.char("t"), m), .none)
        var top = m; top.chooser = 0
        XCTAssertEqual(MenuPanel.action(.up, top), .none)
        var bottom = m; bottom.chooser = TerminalFrame.Theme.allCases.count - 1
        XCTAssertEqual(MenuPanel.action(.down, bottom), .none)

        for (cols, termRows) in [(120, 40), (80, 24), (60, 16), (40, 14), (200, 60)] {
            for d in [MenuPanel.Depth.none, .basic, .c256, .truecolor] {
                for watching in [false, true] {
                    var c = m; c.watching = watching
                    guard let rows = MenuPanel.rows(c, cols: cols, termRows: termRows, depth: d, version: "0.60.40") else { continue }
                    for r in rows {
                        XCTAssertLessThanOrEqual(Style.visibleWidth(r), cols - 1, "\(cols)×\(termRows) \(d): \(Style.strip(r))")
                        if d == .none { XCTAssertFalse(r.contains(esc)) }
                    }
                    let p = plain(rows)
                    XCTAssertTrue(p.contains { $0.contains("Frame theme") })
                    XCTAssertFalse(p.contains { $0.contains("Sessions on this Mac") }, "the chooser replaces the list")
                    for t in TerminalFrame.Theme.allCases {
                        let line = try XCTUnwrap(p.first { $0.hasPrefix("│ ") && $0.dropFirst(2).drop { $0 == "▸" || $0 == " " }.hasPrefix(t.rawValue + " ") },
                                                 "\(t) at \(cols)×\(termRows)")
                        XCTAssertTrue(line.hasSuffix("│"), line)
                        if cols >= 80 { XCTAssertTrue(line.contains("studio"), "a sample with this session's words: \(line)") }
                    }
                    XCTAssertTrue(p.contains { $0.contains("▸ gradient") }, "the chosen row")
                    XCTAssertTrue(p.contains { $0.contains("inverse") && $0.contains("✓") }, "the one set now")
                    XCTAssertTrue(p.contains { $0.contains("↑↓ choose • b border • enter save • esc back") })
                }
            }
        }
        // The samples ARE the themes' rows: the gradient's row carries its backgrounds.
        let colour = try XCTUnwrap(MenuPanel.rows(m, cols: 120, termRows: 40, depth: .truecolor))
        XCTAssertTrue(colour.contains { $0.contains(NotRunningPanel.bg(NotRunningPanel.deep, .truecolor)) })
        XCTAssertFalse(colour.contains { $0.contains("\u{1B}[K") }, "a sample never erases the box's right border")
    }

    /// 840: before each sample, three colour chips — in control, watching, a key ignored — and a legend under the list;
    /// neutral listed first; no chips with colour off.
    func testTheChooserShowsEachThemesChips() throws {
        var m = model(0)
        m.framePlace = "@mac"
        m.chooser = 0
        let rows = try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 30, depth: .truecolor))
        let p = plain(rows)
        let listed = p.filter { l in TerminalFrame.Theme.allCases.contains { t in l.dropFirst(2).drop { $0 == "▸" || $0 == " " }.hasPrefix(t.rawValue + " ") } }
        XCTAssertEqual(listed.count, TerminalFrame.Theme.allCases.count)
        XCTAssertTrue(listed.first?.contains("▸ neutral") == true, "neutral first: \(listed.first ?? "")")
        for l in listed { XCTAssertTrue(l.contains("██ ██ ██ "), "three chips: \(l)") }
        XCTAssertTrue(p.contains { $0.contains(TerminalFrame.chipsLegend) }, "the legend")
        XCTAssertEqual(TerminalFrame.chipsLegend, "chips: in control · watching · a key ignored")
        // The chips are each theme's colours: neutral's grey, grey, then the warning.
        typealias P = NotRunningPanel
        typealias G = TerminalFrame.Graphite
        let neutralRow = try XCTUnwrap(rows.first { Style.strip($0).contains("neutral") && Style.strip($0).contains("██") })
        for c in [G.line, G.bar, G.warning] { XCTAssertTrue(neutralRow.contains(P.fg(c, .truecolor) + "█"), "\(c)") }
        XCTAssertEqual(TerminalFrame.chips(.neutral).map { [$0.0, $0.1] }, [[G.line, G.bar], [G.line, G.bar], [G.bar, G.warning]])
        XCTAssertEqual(TerminalFrame.chips(.inverse).map { [$0.0, $0.1] }, [[P.strong, P.strong], [P.warning, P.warning], [P.warning, P.warning]])
        for t in TerminalFrame.Theme.allCases { XCTAssertEqual(TerminalFrame.chips(t).count, 3, "\(t)") }
        // Colour off: no chips, no legend (every theme is plain there).
        let off = plain(try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 30, depth: .none)))
        XCTAssertFalse(off.contains { $0.contains("██ ██ ██") || $0.contains("chips:") })
    }

    /// 843: `b` in the chooser toggles the border row (saved with the theme on Enter): the help line says so, the title
    /// says which, and with it on each sample has its border row above it (when the panel has the rows).
    func testTheChooserTogglesTheBorder() throws {
        var m = model(0)
        m.framePlace = "@mac"
        m.chooser = 0
        XCTAssertEqual(MenuPanel.action(.char("b"), m), .toggleBorder)
        XCTAssertEqual(MenuPanel.action(.char("B"), m), .toggleBorder)
        XCTAssertEqual(MenuPanel.action(.char("b"), model(0)), .none, "only in the chooser")
        let themes = TerminalFrame.Theme.allCases.count
        // A border row: inside the box, nothing but the line (the rule theme's own sample has words in it).
        func sampleBorders(_ rows: [String]) -> Int {
            plain(rows).filter { r in r.hasPrefix("│") && r.contains("───") && r.allSatisfy { $0 == "│" || $0 == " " || $0 == "─" } }.count
        }
        m.border = true
        let on = try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 40, depth: .truecolor))
        XCTAssertTrue(plain(on).contains { $0.contains("Frame theme · border on") })
        XCTAssertEqual(sampleBorders(on), themes, "a border row above each sample")
        m.border = false
        let off = try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 40, depth: .truecolor))
        XCTAssertTrue(plain(off).contains { $0.contains("Frame theme · border off") })
        XCTAssertEqual(sampleBorders(off), 0)
        XCTAssertEqual(on.count - off.count, themes)
        // Short of rows: the samples without their border rows rather than no panel.
        m.border = true
        let short = try XCTUnwrap(MenuPanel.rows(m, cols: 80, termRows: 20, depth: .truecolor))
        XCTAssertTrue(plain(short).contains { $0.contains("b border") })
        for r in on + short { XCTAssertLessThanOrEqual(Style.visibleWidth(r), 99) }
        // The help line's "b border" is a click target.
        let layout = try XCTUnwrap(MenuPanel.layout(m, cols: 100, termRows: 40, depth: .truecolor))
        XCTAssertTrue(layout.hits.contains { $0.action == .toggleBorder })
        // Colour off: no border rows (every theme is plain, one row).
        XCTAssertEqual(sampleBorders(try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 40, depth: .none))), 0)
    }

    // MARK: 855 — y: the copy choices

    private func copies(_ name: String = "studio") -> [MenuPanel.Copy] {
        SessionReference.all(SessionReference.Input(place: "@mac", session: name, folder: "/Users/someone/doz-workspaces/studio",
                                                    program: "Claude Code", fenced: true), command: "doz")
            .map { MenuPanel.Copy($0.kind, $0.text) }
    }

    /// 899: a opens doz attach's session picker — offered only where there is one (doz attach), watching too.
    func testAOpensThePickerOnlyWhereThereIsOne() {
        var m = model()
        XCTAssertEqual(MenuPanel.action(.char("a"), m), .none, "doz run and the others have no picker")
        XCTAssertFalse(MenuPanel.keys(m).contains { $0.key == "a" })
        m.canPick = true
        XCTAssertEqual(MenuPanel.action(.char("a"), m), .picker)
        XCTAssertTrue(MenuPanel.keys(m).contains { $0.key == "a" && $0.name == "all sessions" && $0.what.hasSuffix("Esc comes back to \(m.session)") })
        var w = model(watching: true); w.canPick = true
        XCTAssertEqual(MenuPanel.action(.char("a"), w), .picker, "a watcher may open it too")
        // At a confirmation a does nothing.
        var c = model(confirm: .end); c.canPick = true
        XCTAssertEqual(MenuPanel.action(.char("a"), c), .none)
        // The panel still fits on a large terminal with the extra key.
        XCTAssertNotNil(MenuPanel.rows(m, cols: 120, termRows: 40, depth: .truecolor, version: "0.60.83"))
    }

    func testYOpensTheCopyChoicesForAWatcherToo() {
        XCTAssertEqual(MenuPanel.action(.char("y"), model()), .copies)
        XCTAssertEqual(MenuPanel.action(.char("y"), model(watching: true)), .copies, "a watcher may copy")
        XCTAssertTrue(MenuPanel.keys(model()).contains { $0.key == "y" && $0.name == "copy" })
        // At a confirmation y still answers it (never the copy choices).
        XCTAssertEqual(MenuPanel.action(.char("y"), model(confirm: .end)), .confirm(.end))
    }

    func testTheCopyChoicesKeys() {
        var m = model()
        m.copies = copies()
        m.copy = 0
        XCTAssertEqual(m.copies.map(\.kind), [.agent, .commands, .attach, .name, .folder])
        XCTAssertEqual(MenuPanel.action(.down, m), .chooseCopy(1))
        XCTAssertEqual(MenuPanel.action(.up, m), .none)
        XCTAssertEqual(MenuPanel.action(.enter, m), .copyOut(0))
        for i in 1...5 { XCTAssertEqual(MenuPanel.action(.char(Character(String(i))), m), .copyOut(i - 1), "\(i)") }
        XCTAssertEqual(MenuPanel.action(.char("6"), m), .none)
        XCTAssertEqual(MenuPanel.action(.escape, m), .closeCopies)
        XCTAssertEqual(MenuPanel.action(.char("d"), m), .none, "the menu's letters are not read here")
        m.copy = 4
        XCTAssertEqual(MenuPanel.action(.down, m), .none)
        XCTAssertEqual(MenuPanel.action(.enter, m), .copyOut(4))
        // Nothing read yet: nothing to copy.
        m.copies = []
        m.copy = 0
        XCTAssertEqual(MenuPanel.action(.enter, m), .none)
        XCTAssertEqual(MenuPanel.action(.char("1"), m), .none)
    }

    func testTheCopyChoicesRowsAndHits() throws {
        var m = model()
        m.copies = copies()
        m.copy = 1
        for depth in [NotRunningPanel.Depth.none, .truecolor] {
            for (cols, rows) in [(120, 40), (80, 24), (50, 20)] {
                let layout = try XCTUnwrap(MenuPanel.layout(m, cols: cols, termRows: rows, depth: depth), "\(cols)×\(rows)")
                let p = plain(layout.rows)
                for r in p { XCTAssertLessThanOrEqual(r.count, cols - 1, "every row fits: \(r)") }
                XCTAssertTrue(p.contains { $0.contains("Copy a reference to studio") })
                let agent = try XCTUnwrap(p.firstIndex { $0.contains("1  for an agent") }, p.joined(separator: "\n"))
                XCTAssertTrue(p[agent].contains("A doz session"), p[agent])
                XCTAssertTrue(p[agent + 1].contains("▸ 2  its commands"), "the chosen row is marked: \(p[agent + 1])")
                if cols >= 100 { XCTAssertTrue(p[agent + 1].contains(" · "), "a line break is shown as · : \(p[agent + 1])") }
                for i in 0..<5 {
                    XCTAssertEqual(MenuPanel.click(layout, row: agent + i, col: 10), .copyOut(i), "a click on row \(i + 1) copies it")
                }
                XCTAssertTrue(layout.hits.contains { $0.action == .closeCopies })
                XCTAssertFalse(p.contains { $0.contains("Sessions on this Mac") }, "the list is not shown with the choices")
            }
        }
        // Not read yet: says so.
        m.copies = []
        m.copy = 0
        let p = plain(try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 30)))
        XCTAssertTrue(p.contains { $0.contains("reading the session") })
    }

    /// 859: the chooser's samples are the live bar's words — the folder, what the agent needs from you and the others
    /// waiting — in every theme, cut in the bar's own order when a sample row is narrow.
    func testTheChooserPreviewsTheLiveBarsAttentionAndFolder() throws {
        var m = model(0)
        m.framePlace = "@mac"
        m.chooser = 0
        m.frameWords = FrameWords(session: m.session, place: "@mac", folder: "~/code/app", attention: .waiting, others: 2)
        let rows = try XCTUnwrap(MenuPanel.rows(m, cols: 160, termRows: 40, depth: .truecolor))
        let p = plain(rows)
        for t in TerminalFrame.Theme.allCases {
            let line = try XCTUnwrap(p.first { $0.contains(" \(t.rawValue) ") && $0.contains("◆ waiting on you") }, "\(t): a sample says waiting on you")
            XCTAssertTrue(line.contains("+2 waiting"), "\(t): \(line)")
        }
        XCTAssertTrue(p.contains { $0.contains("~/code/app") }, "the folder in the samples")
        // A narrow panel: the samples drop the folder first and keep the attention word, as the bar does.
        let narrow = plain(try XCTUnwrap(MenuPanel.rows(m, cols: 100, termRows: 40, depth: .truecolor)))
        XCTAssertTrue(narrow.contains { $0.contains("neutral") && $0.contains("◆ waiting on you") }, narrow.joined(separator: "\n"))
        // Without the live words (an older caller): the session and the place, as before.
        m.frameWords = nil
        XCTAssertFalse(plain(try XCTUnwrap(MenuPanel.rows(m, cols: 160, termRows: 40, depth: .truecolor))).contains { $0.contains("waiting on you") })
    }

    /// 859: the header says what the agent needs from you in the rows' words, never the program's raw state.
    func testTheHeaderSaysTheAttentionWords() throws {
        func header(_ a: SessionAttention?, agent: String = "blocked") throws -> String {
            var e = MenuPanel.Entry(name: "claude", program: "Claude Code", agent: agent)
            e.attention = a
            let m = model(0, list: [e])
            return plain(try XCTUnwrap(MenuPanel.rows(m, cols: 120, termRows: 40, depth: .truecolor))).first { $0.contains("you are in control") } ?? ""
        }
        let t = Date()
        let waiting = try header(SessionAttention(state: .waiting, reason: .permission, since: t))
        XCTAssertTrue(waiting.contains("Claude Code · waiting on you · you are in control"), waiting)
        XCTAssertFalse(waiting.contains("blocked"), waiting)
        XCTAssertTrue(try header(SessionAttention(state: .yourTurn, since: t), agent: "done").contains("Claude Code · your turn ·"))
        XCTAssertTrue(try header(SessionAttention(state: .yourTurn, error: true, since: t), agent: "error").contains("Claude Code · stopped with an error ·"))
        XCTAssertTrue(try header(SessionAttention(state: .working, since: t), agent: "working").contains("Claude Code · working ·"))
        XCTAssertTrue(try header(nil, agent: "blocked").contains("Claude Code · blocked ·"), "an older daemon: the program's word")
    }

    /// 859: ←/→ in the chooser cycle the samples through every state (wrapping); each state's words in every theme, with the
    /// session's own name, place and folder; the line says which; Enter saves the theme, never the state.
    func testTheChooserPreviewsEveryAttentionState() throws {
        var m = model(0)
        m.framePlace = "@mac"
        m.chooser = 2
        m.frameWords = FrameWords(session: m.session, place: "@mac", folder: "~/code/app", attention: .yourTurn)
        let all = MenuPanel.PreviewState.allCases
        XCTAssertEqual(all.map(\.label), ["now", "working", "waiting on you", "your turn", "stopped with an error", "idle", "+2 waiting"])
        // → walks every state and wraps; ← goes back and wraps.
        var p = MenuPanel.PreviewState.now
        var seen: [MenuPanel.PreviewState] = []
        for _ in all {
            m.preview = p
            guard case .previewState(let next) = MenuPanel.action(.right, m) else { return XCTFail("→ is a preview step") }
            seen.append(next); p = next
        }
        XCTAssertEqual(seen, Array(all.dropFirst()) + [.now])
        m.preview = .now
        XCTAssertEqual(MenuPanel.action(.left, m), .previewState(.others))
        XCTAssertEqual(MenuPanel.decode([0x1B, 0x5B, 0x44]), .left)
        XCTAssertEqual(MenuPanel.decode([0x1B, 0x5B, 0x43]), .right)
        // Each state's words in every theme's sample (still: the waiting word lit), the session's own name and folder kept.
        let expect: [MenuPanel.PreviewState: (has: [String], hasNot: [String])] = [
            .now: (["◇ your turn"], ["waiting on you"]),
            .working: (["⠋ working"], ["waiting", "your turn", "error"]),
            .waiting: (["◆ waiting on you"], ["your turn", "+2"]),
            .yourTurn: (["◇ your turn"], ["waiting"]),
            .error: (["◇ stopped with an error"], ["waiting"]),
            .idle: ([], ["waiting", "your turn", "error"]),
            .others: (["+2 waiting"], ["◆", "your turn"]),
        ]
        for state in all {
            m.preview = state
            let p = plain(try XCTUnwrap(MenuPanel.rows(m, cols: 180, termRows: 40, depth: .truecolor)))
            XCTAssertTrue(p.contains { $0.contains("state: \(state.label) · ←/→ change") }, "\(state): the line says it")
            for t in TerminalFrame.Theme.allCases {
                let line = try XCTUnwrap(p.first { $0.contains(" \(t.rawValue) ") && $0.contains(m.session) }, "\(state) \(t)")
                let sample = String(line[line.range(of: m.session)!.lowerBound...])
                XCTAssertTrue(sample.contains("~/code/app") && sample.contains("@mac"), "\(state) \(t): the session's own words — \(sample)")
                for w in expect[state]!.has { XCTAssertTrue(sample.contains(w), "\(state) \(t): \(w) — \(sample)") }
                for w in expect[state]!.hasNot { XCTAssertFalse(sample.contains(w), "\(state) \(t): no \(w) — \(sample)") }
            }
        }
        // Enter saves the theme only; Esc goes back.
        m.preview = .error
        XCTAssertEqual(MenuPanel.action(.enter, m), .saveTheme(TerminalFrame.Theme.allCases[2]))
        XCTAssertEqual(MenuPanel.action(.escape, m), .closeThemes)
        // Still samples: a waiting preview is drawn lit whatever the live step.
        m.frameWords?.lit = false
        XCTAssertEqual(MenuPanel.PreviewState.waiting.words(m.frameWords!).lit, true)
    }

    /// 872: the list puts what needs you first — waiting on you (longest first), the attached session, your turn, the rest
    /// (each group in the daemon's order).
    func testTheListPutsWhatNeedsYouFirst() {
        func e(_ name: String, _ state: SessionAttention.State?, _ at: TimeInterval = 0) -> MenuPanel.Entry {
            var x = MenuPanel.Entry(name: name)
            x.attention = state.map { SessionAttention(state: $0, since: Date(timeIntervalSince1970: at)) }
            return x
        }
        let rows = [e("alpha", .yourTurn), e("bravo", nil), e("charlie", .waiting, 50), e("delta", .idle), e("here", .working),
                    e("echo", .waiting, 10), e("foxtrot", .yourTurn)]
        XCTAssertEqual(MenuPanel.ordered(rows, here: "here").map(\.name),
                       ["echo", "charlie", "here", "alpha", "foxtrot", "bravo", "delta"])
        // The attached session waiting on you stays among the waiting, by its time.
        XCTAssertEqual(MenuPanel.ordered([e("a", .waiting, 5), e("here", .waiting, 1)], here: "here").map(\.name), ["here", "a"])
        // Nothing to say: the daemon's order, the attached session first.
        XCTAssertEqual(MenuPanel.ordered([e("a", nil), e("b", nil), e("here", nil)], here: "here").map(\.name), ["here", "a", "b"])
    }
}
