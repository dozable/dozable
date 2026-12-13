import Foundation
import XCTest
@testable import DozableTUI
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 859: the frame's attention — its words in every theme, the name's lit look (style only), the drop order, the blink's
/// timing, the filter's "draws without asking", and the signals to the terminal app. Part of `TerminalFrameTests` (one
/// FILTER runs both).
extension TerminalFrameTests {
    private func row(_ w: FrameWords, cols: Int, theme: TerminalFrame.Theme, depth: NotRunningPanel.Depth = .truecolor) -> String {
        TerminalFrame.line(w, mode: .control, cols: cols, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on)
    }

    func testTheAttentionPieceAndTheOthersInEveryTheme() {
        for theme in TerminalFrame.Theme.allCases {
            for depth in [NotRunningPanel.Depth.truecolor, .c256, .basic, .none] {
                let w = FrameWords(session: "claude", place: "@mac", attention: .waiting, others: 2)
                let text = Style.strip(row(w, cols: 140, theme: theme, depth: depth))
                XCTAssertTrue(text.contains("◆ waiting on you"), "\(theme) \(depth): \(text)")
                XCTAssertTrue(text.contains("+2 waiting"), "\(theme) \(depth): \(text)")
                let turn = Style.strip(row(FrameWords(session: "claude", place: "@mac", attention: .yourTurn), cols: 140, theme: theme, depth: depth))
                XCTAssertTrue(turn.contains("◇ your turn"), "\(theme): \(turn)")
                XCTAssertFalse(turn.contains("waiting"), "\(theme): \(turn)")
                let error = Style.strip(row(FrameWords(session: "claude", place: "@mac", attention: .error), cols: 140, theme: theme, depth: depth))
                XCTAssertTrue(error.contains("stopped with an error"), "\(theme): \(error)")
                let none = Style.strip(row(FrameWords(session: "claude", place: "@mac"), cols: 140, theme: theme, depth: depth))
                XCTAssertFalse(none.contains("waiting") || none.contains("your turn") || none.contains("working"), "idle adds nothing: \(none)")
            }
        }
    }

    func testColourOffIsTheWordsOnly() {
        let w = FrameWords(session: "claude", place: "@mac", attention: .waiting, others: 1)
        for theme in TerminalFrame.Theme.allCases {
            let s = row(w, cols: 120, theme: theme, depth: .none)
            XCTAssertFalse(s.contains("\u{1B}"), "\(theme): no escape with colour off")
            XCTAssertTrue(s.contains("◆ waiting on you"))
        }
    }

    func testTheWaitingWordFlashesStyleOnlyAndTheNameKeepsItsLook() {
        let on = FrameWords(session: "claude", place: "@mac", attention: .waiting)
        var off = on
        off.lit = false
        for theme in TerminalFrame.Theme.allCases {
            let a = row(on, cols: 100, theme: theme), b = row(off, cols: 100, theme: theme)
            XCTAssertEqual(Style.strip(a), Style.strip(b), "\(theme): the same characters")
            XCTAssertNotEqual(a, b, "\(theme): the waiting word looks different between the steps")
            // The name is drawn the same in both steps: everything before the place ("@mac", after the name) is byte-identical
            // (a gradient paints each cell, so the name is not one run of bytes).
            let upTo = { (s: String) -> String in String(s[..<(s.range(of: "@")?.lowerBound ?? s.endIndex)]) }
            XCTAssertEqual(upTo(a), upTo(b), "\(theme): the name keeps its look")
        }
        // The neutral cells (what a click finds) are the same in both steps.
        let c1 = TerminalFrame.neutralCells(on, mode: .control, cols: 100, key: "Ctrl-]")
        let c2 = TerminalFrame.neutralCells(off, mode: .control, cols: 100, key: "Ctrl-]")
        XCTAssertEqual(c1.map(\.0), c2.map(\.0))
        XCTAssertEqual(c1.map(\.1), c2.map(\.1))
        XCTAssertEqual(TerminalFrame.hit(on, mode: .control, cols: 100, depth: .truecolor, key: "Ctrl-]", theme: .neutral, mouse: .on, col: 1 + Style.strip(row(on, cols: 100, theme: .neutral)).distance(from: Style.strip(row(on, cols: 100, theme: .neutral)).startIndex, to: Style.strip(row(on, cols: 100, theme: .neutral)).range(of: "claude")!.lowerBound)), .name)
        // Lit: amber and bold on the waiting word; off: the bar's plain words; the name always its grey.
        XCTAssertEqual(TerminalFrame.neutralStyle(.waiting, lit: true).fg, TerminalFrame.Graphite.warning)
        XCTAssertEqual(TerminalFrame.neutralStyle(.waiting, lit: false).fg, TerminalFrame.Graphite.mode)
        XCTAssertEqual(TerminalFrame.neutralStyle(.who, lit: true).fg, TerminalFrame.Graphite.who)
        XCTAssertEqual(TerminalFrame.neutralStyle(.who, lit: false).fg, TerminalFrame.Graphite.who)
        // Your turn and an error never flash: lit or not, the same look.
        for a in [FrameAttention.yourTurn, .error] {
            var x = FrameWords(session: "claude", place: "@mac", attention: a)
            let lit = row(x, cols: 100, theme: .inverse)
            x.lit = false
            XCTAssertEqual(lit, row(x, cols: 100, theme: .inverse), "\(a) does not flash")
        }
    }

    func testTheDropOrderAtEveryWidth() {
        let w = FrameWords(session: "claude", place: "@mac", attention: .waiting, others: 2)
        for theme in [TerminalFrame.Theme.neutral, .plain, .inverse, .rule] {
            for cols in 40...200 {
                let text = Style.strip(row(w, cols: cols, theme: theme))
                XCTAssertLessThanOrEqual(text.count, cols, "\(theme) \(cols)")
                let cut = text.hasSuffix("…") || text.trimmingCharacters(in: .whitespaces).hasSuffix("…")
                if !cut { XCTAssertTrue(text.contains("◆ waiting on you"), "\(theme) \(cols): only the cut takes the attention word: \(text)") }
                // "+N waiting" goes after "Dozable" and before the key hint.
                if text.contains("Dozable") { XCTAssertTrue(text.contains("+2 waiting"), "\(theme) \(cols): \(text)") }
                if text.contains("+2 waiting") { XCTAssertTrue(text.contains("Ctrl-]"), "\(theme) \(cols): \(text)") }
            }
        }
    }

    /// 872: the other session that waits is named while there is room — "NAME waiting" for one, "+N waiting: NAME" for several
    /// (its place dropped when it is the frame's) — and the name goes before "+N waiting" does, in every theme.
    func testTheOtherSessionThatWaitsIsNamedWhileThereIsRoom() {
        var one = FrameWords(session: "claude", place: "@mac", attention: .working, others: 1)
        one.firstOther = "@mac/misty-vault"
        XCTAssertEqual(one.othersForms, ["misty-vault waiting", "+1 waiting"])
        var several = one
        several.others = 3
        XCTAssertEqual(several.othersForms, ["+3 waiting: misty-vault", "+3 waiting"])
        var elsewhere = one
        elsewhere.firstOther = "box/main"
        XCTAssertEqual(elsewhere.othersForms.first, "box/main waiting", "another place keeps its place")
        var unnamed = one
        unnamed.firstOther = nil
        XCTAssertEqual(unnamed.othersForms, ["+1 waiting"], "an older daemon: the count alone")
        XCTAssertEqual(FrameWords(session: "claude", place: "@mac").othersForms, [])
        for theme in TerminalFrame.Theme.allCases {
            let wide = Style.strip(row(one, cols: 160, theme: theme))
            XCTAssertTrue(wide.contains("misty-vault waiting"), "\(theme): \(wide)")
            XCTAssertFalse(wide.contains("+1 waiting"), "\(theme): one form only: \(wide)")
            var sawShort = false
            for cols in stride(from: 160, through: 40, by: -1) {
                let text = Style.strip(row(one, cols: cols, theme: theme))
                XCTAssertLessThanOrEqual(text.count, cols, "\(theme) \(cols)")
                if text.contains("+1 waiting") { sawShort = true }
                if sawShort { XCTAssertFalse(text.contains("misty-vault"), "\(theme) \(cols): once short, the name never comes back narrower: \(text)") }
            }
            XCTAssertTrue(sawShort, "\(theme): the count alone at some width")
        }
        // The neutral cells (what a click finds) carry the same words.
        let cells = String(TerminalFrame.neutralCells(one, mode: .control, cols: 160, key: "Ctrl-]").map(\.0))
        XCTAssertTrue(cells.contains("misty-vault waiting"), cells)
    }

    /// 872: `ui.attention_others` — on by default; off: the frame drops other sessions' waiting.
    func testTheOthersSettingIsOnByDefault() {
        XCTAssertTrue(AttentionSignals(settings: DozableSettings(text: "")).others)
        XCTAssertFalse(AttentionSignals(settings: DozableSettings(text: "[ui]\nattention_others = \"off\"\n")).others)
        XCTAssertEqual(DozableSettings.definition(SettingKey.attentionOthers)?.environment, "DOZ_ATTENTION_OTHERS")
    }

    func testEndedSaysNoAttention() {
        let w = FrameWords(session: "claude", place: "@mac", attention: .waiting, others: 3)
        let s = Style.strip(TerminalFrame.line(w, mode: .control, cols: 120, depth: .truecolor, key: "Ctrl-]", theme: .neutral,
                                               ended: .ended(0)))
        XCTAssertFalse(s.contains("waiting"))
        XCTAssertTrue(s.contains("■ ended"))
    }

    func testTheBlinkSwapsEveryHalfSecondForTenSecondsThenStaysLit() {
        let since = Date(timeIntervalSince1970: 100)
        func lit(_ t: TimeInterval, reduced: Bool = false) -> Bool { AttentionBlink.lit(since: since, now: since.addingTimeInterval(t), reduced: reduced) }
        XCTAssertTrue(lit(0))
        XCTAssertFalse(lit(0.5))
        XCTAssertTrue(lit(1.0))
        XCTAssertFalse(lit(9.6))
        XCTAssertTrue(lit(10))
        XCTAssertTrue(lit(60), "a late attach sees it lit")
        XCTAssertTrue(lit(0.5, reduced: true), "ui.motion reduced: lit at once")
        XCTAssertEqual(AttentionBlink.nextStep(since: since, now: since.addingTimeInterval(0.2), reduced: false), since.addingTimeInterval(0.5))
        XCTAssertEqual(AttentionBlink.nextStep(since: since, now: since.addingTimeInterval(9.7), reduced: false), since.addingTimeInterval(10))
        XCTAssertNil(AttentionBlink.nextStep(since: since, now: since.addingTimeInterval(10), reduced: false))
        XCTAssertNil(AttentionBlink.nextStep(since: since, now: since, reduced: true))
    }

    func testTheFilterSaysWhenItDrawsWithoutAsking() {
        var f = TerminalFrameFilter(rows: 24, line: Array("[F]".utf8))
        XCTAssertTrue(f.drawsWithoutAsking, "nothing saved: the slot is free")
        _ = f.feed(Array("\u{1B}7".utf8), draw: false)                     // the program's DECSC: the slot is its
        _ = f.feed(Array("x".utf8), draw: false)                            // and the cursor moved: not known
        XCTAssertFalse(f.drawsWithoutAsking)
        _ = f.feed(Array("\u{1B}[5;5H".utf8), draw: false)                  // an absolute placement: known
        XCTAssertTrue(f.drawsWithoutAsking)
        _ = f.feed(Array("\u{1B}[".utf8), draw: false)                      // inside a sequence
        XCTAssertFalse(f.drawsWithoutAsking)
    }

    func testTheSignalsComeOncePerEntryAndCarryNoMessage() {
        let off = AttentionSignals()
        XCTAssertEqual(off.entering(was: nil, now: .waiting, session: "claude", place: "@mac", termProgram: nil), "", "by default: no bell, no OSC 9")
        XCTAssertEqual(off.title("claude", attention: .waiting), "● waiting · claude", "the title's prefix is on by default")
        XCTAssertEqual(off.title("claude", attention: .yourTurn), "claude")
        let all = AttentionSignals(title: false, bell: true, notify: true)
        XCTAssertEqual(all.title("claude", attention: .waiting), "claude")
        let s = all.entering(was: .yourTurn, now: .waiting, session: "claude", place: "@mac", termProgram: "Apple_Terminal")
        XCTAssertEqual(s, "\u{07}\u{1B}]9;claude on @mac is waiting on you\u{07}")
        XCTAssertEqual(s.filter { $0 == "\u{07}" }.count, 2, "one bell, and the OSC's terminator")
        XCTAssertFalse(s.contains("1337"), "RequestAttention is iTerm2's only")
        XCTAssertTrue(all.entering(was: nil, now: .waiting, session: "c", place: "box", termProgram: "iTerm.app").contains("\u{1B}]1337;RequestAttention=yes\u{07}"))
        XCTAssertEqual(all.entering(was: .waiting, now: .waiting, session: "c", place: "box", termProgram: nil), "", "once per entry")
        XCTAssertEqual(all.entering(was: .waiting, now: nil, session: "c", place: "box", termProgram: nil), "")
        XCTAssertEqual(all.entering(was: nil, now: .yourTurn, session: "c", place: "box", termProgram: nil), "")
    }

    func testFrameAttentionFromTheDaemonsValue() {
        let t = Date()
        XCTAssertEqual(FrameAttention(SessionAttention(state: .waiting, reason: .question, since: t)), .waiting)
        XCTAssertEqual(FrameAttention(SessionAttention(state: .yourTurn, since: t)), .yourTurn)
        XCTAssertEqual(FrameAttention(SessionAttention(state: .yourTurn, error: true, since: t)), .error)
        XCTAssertEqual(FrameAttention(SessionAttention(state: .working, since: t)), .working)
        XCTAssertNil(FrameAttention(SessionAttention(state: .idle, since: t)))
        XCTAssertNil(FrameAttention(nil))
    }

    func testThePanelRowSaysTheAttentionWord() {
        var r = SessionRow(SessionInfo(name: "claude", pid: 1))
        r.status = SessionStatus(session: "claude", state: .blocked, kind: .permission, updatedAt: Date())
        r.status?.attention = SessionAttention(state: .waiting, reason: .permission, since: Date())
        XCTAssertEqual(MenuPanel.Entry(r).word, "◆ waiting on you")
        r.status?.attention = SessionAttention(state: .yourTurn, since: Date())
        XCTAssertEqual(MenuPanel.Entry(r).word, "◇ your turn")
        r.status?.attention = nil
        XCTAssertEqual(MenuPanel.Entry(r).word, "blocked", "an older daemon: the program's word")
        r.status = nil
        XCTAssertEqual(MenuPanel.Entry(r).word, "running")
    }

    func testTheFolderAndTheAttentionTogetherAndTheClickFindsEach() {
        let w = FrameWords(session: "claude", place: "@mac", folder: "~/code/app", attention: .waiting, others: 2)
        for theme in [TerminalFrame.Theme.neutral, .plain, .rule] {
            let text = Style.strip(row(w, cols: 160, theme: theme))
            XCTAssertTrue(text.contains("~/code/app") && text.contains("◆ waiting on you") && text.contains("+2 waiting"), "\(theme): \(text)")
            let at = { (s: String) -> Int in text.distance(from: text.startIndex, to: text.range(of: s)!.lowerBound) + 1 }
            XCTAssertEqual(TerminalFrame.hit(w, mode: .control, cols: 160, depth: .truecolor, key: "Ctrl-]", theme: theme, mouse: .on, col: at("code")), .folder, "\(theme)")
            XCTAssertEqual(TerminalFrame.hit(w, mode: .control, cols: 160, depth: .truecolor, key: "Ctrl-]", theme: theme, mouse: .on, col: at("claude")), .name, "\(theme)")
            XCTAssertNil(TerminalFrame.hit(w, mode: .control, cols: 160, depth: .truecolor, key: "Ctrl-]", theme: theme, mouse: .on, col: at("◆")), "\(theme)")
        }
        // The folder goes first as the row narrows; the attention word stays.
        let narrow = Style.strip(row(w, cols: 70, theme: .neutral))
        XCTAssertFalse(narrow.contains("~/code/app"))
        XCTAssertTrue(narrow.contains("◆ waiting on you"), narrow)
    }

    /// 859: "◆ waiting on you" stands out on every theme — its own amber block on a bar or badge row (black words; on an
    /// amber bar the other way round), amber words on the plain themes — and is never painted like the rest of the bar.
    func testWaitingStandsOutInEveryTheme() {
        typealias P = NotRunningPanel
        typealias G = TerminalFrame.Graphite
        let w = FrameWords(session: "claude", place: "@mac", attention: .waiting, others: 1)
        for theme in TerminalFrame.Theme.allCases {
            let s = row(w, cols: 140, theme: theme)
            let amberWords = P.fg(G.warning, .truecolor)
            let amberBlock = P.bg(G.warning, .truecolor)
            XCTAssertTrue(s.contains(amberWords) || s.contains(amberBlock), "\(theme): amber at the attention word")
            // The cell style right before the word is not the bar's plain white.
            let at = s.range(of: "◆")!.lowerBound
            let before = String(s[..<at].suffix(60))
            XCTAssertTrue(before.contains("217;142;26"), "\(theme): the word's own colour just before it — \(before.debugDescription)")
        }
        // Watching (an amber bar): the block turns round, still apart from the bar.
        let watching = TerminalFrame.line(w, mode: .watch, cols: 140, depth: .truecolor, key: "Ctrl-]", theme: .inverse, mouse: .on)
        XCTAssertTrue(watching.contains(P.bg(.black, .truecolor)), "on an amber bar: a dark block with amber words")
    }

    // MARK: the working spinner

    func testTheWorkingSpinnerInEveryThemeCalmAndItsFrames() {
        XCTAssertEqual(Spinner.frames, ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"])
        XCTAssertEqual(Spinner.frame(10), "⠋")
        XCTAssertEqual(Spinner.frame(-1), "⠏")
        XCTAssertEqual(Spinner.step, 0.25)
        for theme in TerminalFrame.Theme.allCases {
            for (i, g) in Spinner.frames.enumerated() {
                var w = FrameWords(session: "claude", place: "@mac", attention: .working)
                w.spinner = Spinner.frame(i)
                let s = row(w, cols: 120, theme: theme)
                XCTAssertTrue(Style.strip(s).contains("\(g) working"), "\(theme) frame \(i): \(Style.strip(s))")
                XCTAssertFalse(s.contains(NotRunningPanel.bg(TerminalFrame.Graphite.warning, .truecolor)), "\(theme): never an amber block")
            }
        }
        // Reduced motion: still; colour off: the word alone (the caller sets the glyph so).
        var still = FrameWords(session: "claude", place: "@mac", attention: .working)
        still.spinner = Spinner.still
        XCTAssertTrue(Style.strip(row(still, cols: 120, theme: .neutral)).contains("⠿ working"))
        still.spinner = nil
        let off = row(still, cols: 120, theme: .plain, depth: .none)
        XCTAssertTrue(off.contains("  working  ") && !off.contains("\u{1B}"), off)
        // The neutral cell is the calm blue, not amber.
        XCTAssertEqual(TerminalFrame.neutralStyle(.spinning).fg, TerminalFrame.Graphite.working)
        XCTAssertNotEqual(TerminalFrame.Graphite.working, TerminalFrame.Graphite.warning)
    }

    func testWorkingGoesBeforeTheOthersAsTheRowNarrows() {
        let w = FrameWords(session: "claude", place: "@mac", attention: .working, others: 2)
        for theme in [TerminalFrame.Theme.neutral, .plain, .inverse, .rule] {
            for cols in 40...200 {
                let text = Style.strip(row(w, cols: cols, theme: theme))
                if text.contains("working") { XCTAssertTrue(text.contains("+2 waiting"), "\(theme) \(cols): working goes first — \(text)") }
            }
        }
    }

    func testTheSpinnersOneCellIsFoundAndPatchedOnlyWithoutAsking() {
        var w = FrameWords(session: "claude", place: "@mac", attention: .working)
        w.spinner = Spinner.frame(3)
        for theme in TerminalFrame.Theme.allCases {
            let line = TerminalFrame.line(w, mode: .control, cols: 100, depth: .truecolor, key: "Ctrl-]", theme: theme, mouse: .on)
            let c = Spinner.cell(in: line)
            XCTAssertNotNil(c, "\(theme)")
            let stripped = Array(Style.strip(line))
            XCTAssertEqual(stripped[(c?.col ?? 1) - 1], "⠸", "\(theme): the column is the glyph's")
            XCTAssertTrue(String(decoding: c?.cell ?? [], as: UTF8.self).hasSuffix("⠸"))
        }
        XCTAssertNil(Spinner.cell(in: TerminalFrame.line(FrameWords(session: "c", place: "@mac"), mode: .control, cols: 100, depth: .truecolor, key: nil)))
        // The patch: one cell, small, and never when the frame cannot be drawn without asking.
        var f = TerminalFrameFilter(rows: 24, line: Array("[F]".utf8))
        _ = f.feed(Array("\u{1B}[3;3H".utf8), draw: true)                  // the cursor known
        let p = f.patch(col: 40, cell: Array("\u{1B}[0m\u{1B}[38;2;126;167;232m⠙".utf8))
        XCTAssertNotNil(p)
        XCTAssertLessThan(p?.count ?? 999, 80, "a step is a few dozen bytes")
        XCTAssertTrue(String(decoding: p ?? [], as: UTF8.self).contains("\u{1B}[24;40H"), "on the info row, at the glyph")
        XCTAssertFalse(String(decoding: p ?? [], as: UTF8.self).contains("[F]"), "only the cell, never the row")
        XCTAssertFalse(String(decoding: p ?? [], as: UTF8.self).contains("\u{1B}[6n"), "never a DSR")
        var g = TerminalFrameFilter(rows: 24, line: Array("[F]".utf8))
        _ = g.feed(Array("\u{1B}7x".utf8), draw: false)                    // the program's saved cursor, the cursor moved
        XCTAssertFalse(g.drawsWithoutAsking)
        XCTAssertNil(g.patch(col: 40, cell: Array("⠙".utf8)), "skipped rather than asking the terminal")
    }
}
