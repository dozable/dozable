import Foundation
import XCTest
@testable import DozableCLI
import DozableTUI

/// 825: mouse reports in every encoding (split across reads too), the frame row's clicks taken and everything else
/// passed byte for byte, the program's mouse modes put back after the panel's, the panel's hit map, the indicator.
final class MouseReportTests: XCTestCase {
    private func b(_ s: String) -> [UInt8] { Array(s.utf8) }
    private let esc = "\u{1B}"

    func testSGRReports() {
        var s = MouseScanner()
        let items = s.feed(b("a\(esc)[<0;12;5Mb\(esc)[<0;12;5m"))
        XCTAssertEqual(items.count, 4)
        guard case .report(let press) = items[1], case .report(let release) = items[3] else { return XCTFail("\(items)") }
        XCTAssertEqual(press.col, 12); XCTAssertEqual(press.row, 5)
        XCTAssertTrue(press.leftPress)
        XCTAssertTrue(release.released)
        XCTAssertEqual(items[0], .bytes(b("a"))); XCTAssertEqual(items[2], .bytes(b("b")))
        if case .report(let w) = s.feed(b("\(esc)[<65;3;4M")).first { XCTAssertTrue(w.wheelDown) } else { XCTFail() }
        if case .report(let m) = s.feed(b("\(esc)[<32;3;4M")).first { XCTAssertTrue(m.motion); XCTAssertFalse(m.press) } else { XCTFail() }
    }

    func testX10AndUTF8AndUrxvtReports() {
        var s = MouseScanner()
        // X10: ESC [ M, then button+32, col+32, row+32.
        guard case .report(let x) = s.feed([0x1B, 0x5B, 0x4D, 32, 32 + 10, 32 + 24]).first else { return XCTFail() }
        XCTAssertEqual(x.col, 10); XCTAssertEqual(x.row, 24); XCTAssertTrue(x.leftPress)
        guard case .report(let xr) = s.feed([0x1B, 0x5B, 0x4D, 32 + 3, 32 + 10, 32 + 24]).first else { return XCTFail() }
        XCTAssertTrue(xr.released, "X10's button 3 is a release")
        // 1005: a coordinate past 95 is a UTF-8 character.
        var u = MouseScanner(utf8: true)
        let col = 200 + 32
        guard case .report(let ur) = u.feed([0x1B, 0x5B, 0x4D, 32] + Array(String(UnicodeScalar(col)!).utf8) + [32 + 7]).first else { return XCTFail() }
        XCTAssertEqual(ur.col, 200); XCTAssertEqual(ur.row, 7)
        // 1015: decimal, with X10's offset on the button.
        var r = MouseScanner(urxvt: true)
        guard case .report(let rx) = r.feed(b("\(esc)[32;40;20M")).first else { return XCTFail() }
        XCTAssertEqual(rx.col, 40); XCTAssertEqual(rx.row, 20); XCTAssertTrue(rx.leftPress)
        // Without ?1015, the same bytes are not a report (a key's CSI passes).
        var plain = MouseScanner()
        XCTAssertEqual(plain.feed(b("\(esc)[32;40;20M")), [.bytes(b("\(esc)[32;40;20M"))])
    }

    func testAReportSplitAcrossReadsAtEveryOffset() {
        for (whole, urxvt) in [(b("x\(esc)[<0;12;24My"), false), ([0x78, 0x1B, 0x5B, 0x4D, 32, 42, 56, 0x79], false), (b("x\(esc)[32;12;24My"), true)] {
            // Every cut but the two right after ESC and ESC [: those are never held (a lone Esc key would wait for the next
            // key), so a report cut there reaches the program as it came — a terminal writes a report whole.
            for cut in 1..<whole.count where cut != 2 && cut != 3 {
                var s = MouseScanner(urxvt: urxvt)
                let items = s.feed(Array(whole[..<cut])) + s.feed(Array(whole[cut...]))
                let reports = items.compactMap { if case .report(let r) = $0 { return r } else { return nil } }
                let bytes = items.flatMap { if case .bytes(let x) = $0 { return x } else { return [] } }
                XCTAssertEqual(reports.count, 1, "cut \(cut) of \(whole)")
                XCTAssertEqual(bytes, b("xy"), "cut \(cut)")
                XCTAssertEqual(reports.first?.raw, Array(whole[1..<(whole.count - 1)]), "the raw bytes, whole")
            }
        }
    }

    func testNonMouseBytesAreNeverHeldOrChanged() {
        var s = MouseScanner(urxvt: true)
        for keys in [[0x1B], b("\(esc)[A"), b("\(esc)[13;2u"), b("hello"), b("\(esc)[200~paste\(esc)[201~"), b("\(esc)["), b("\(esc)O"), [0x1B, 0x1B]] {
            let items = s.feed(keys)
            XCTAssertEqual(items.flatMap { if case .bytes(let x) = $0 { return x } else { return [] } }, keys, "\(keys)")
            XCTAssertTrue(s.holding.isEmpty, "a key is never held: \(keys)")
        }
        // A "report" that is not one: passed.
        XCTAssertEqual(s.feed(b("\(esc)[<0;1M")), [.bytes(b("\(esc)[<0;1M"))])
    }

    func testAFrameRowPressIsSwallowedWithItsReleaseAndOthersPass() {
        var s = MouseScanner()
        var f = FrameMouse()
        let other = b("\(esc)[<0;5;10M\(esc)[<0;5;10m")
        XCTAssertEqual(f.handle(s.feed(other), frameRow: 24), [.forward(other)], "a click on the program's rows: byte for byte")
        let onRow = b("\(esc)[<0;5;24M")
        XCTAssertEqual(f.handle(s.feed(onRow), frameRow: 24), [.press(MouseReport(raw: onRow, code: 0, col: 5, row: 24, released: false))],
                       "a left press on the frame's row is handed on (the client opens the menu or the copy choices)")
        XCTAssertTrue(f.swallowing)
        XCTAssertEqual(f.handle(s.feed(b("\(esc)[<32;6;24M\(esc)[<32;6;10M")), frameRow: 24), [], "motion after it: swallowed, wherever")
        XCTAssertEqual(f.handle(s.feed(b("\(esc)[<0;6;10m")), frameRow: 24), [], "its release: swallowed")
        XCTAssertFalse(f.swallowing)
        XCTAssertEqual(f.handle(s.feed(b("k\(esc)[<0;5;10M")), frameRow: 24), [.forward(b("k\(esc)[<0;5;10M"))])
        // A right press on the row: taken, no menu.
        XCTAssertEqual(f.handle(s.feed(b("\(esc)[<2;5;24M")), frameRow: 24), [])
        XCTAssertEqual(f.handle(s.feed(b("\(esc)[<2;5;24m")), frameRow: 24), [])
        // A wheel on the row: taken (it has no release); the next click elsewhere passes.
        XCTAssertEqual(f.handle(s.feed(b("\(esc)[<64;5;24M")), frameRow: 24), [])
        XCTAssertEqual(f.handle(s.feed(other), frameRow: 24), [.forward(other)])
        // X10: a release is button 3.
        var x = MouseScanner()
        XCTAssertEqual(f.handle(x.feed([0x1B, 0x5B, 0x4D, 32, 37, 32 + 24]), frameRow: 24),
                       [.press(MouseReport(raw: [0x1B, 0x5B, 0x4D, 32, 37, 32 + 24], code: 0, col: 5, row: 24, released: false))])
        XCTAssertEqual(f.handle(x.feed([0x1B, 0x5B, 0x4D, 35, 37, 32 + 24]), frameRow: 24), [])
        XCTAssertFalse(f.swallowing)
    }

    /// 855: a press on the frame's row carries its modifiers — Shift and Option (meta) copy at once where the terminal passes
    /// them; a press with either is still a left press; the swallowing is unchanged.
    func testAFrameRowPressCarriesShiftAndMeta() {
        var s = MouseScanner()
        var f = FrameMouse()
        for (code, shift, meta) in [(0, false, false), (4, true, false), (8, false, true), (12, true, true), (16, false, false)] {
            let press = b("\(esc)[<\(code);3;24M")
            let out = f.handle(s.feed(press), frameRow: 24)
            guard case .press(let r)? = out.first, out.count == 1 else { return XCTFail("code \(code): \(out)") }
            XCTAssertTrue(r.leftPress, "code \(code) is a left press")
            XCTAssertEqual(r.shift, shift, "code \(code) shift")
            XCTAssertEqual(r.meta, meta, "code \(code) meta")
            XCTAssertEqual(r.control, code == 16)
            XCTAssertEqual(r.col, 3)
            XCTAssertTrue(f.swallowing)
            XCTAssertEqual(f.handle(s.feed(b("\(esc)[<\(code);3;24m")), frameRow: 24), [], "its release is swallowed")
            XCTAssertFalse(f.swallowing)
        }
        // Off the row: forwarded byte for byte, modifiers and all.
        let off = b("\(esc)[<8;3;10M\(esc)[<8;3;10m")
        XCTAssertEqual(f.handle(s.feed(off), frameRow: 24), [.forward(off)])
        // The border row above it (two rows): a press there is handed on too (the client opens the menu: no name there).
        let border = b("\(esc)[<0;3;23M")
        XCTAssertEqual(f.handle(s.feed(border), frameRow: 24, firstFrameRow: 23).count, 1)
    }

    func testTheProgramsModesAreRestoredExactly() {
        XCTAssertEqual(MouseModes.panelOn, "\(esc)[?1000h\(esc)[?1006h")
        XCTAssertEqual(MouseModes.restore([]), "\(esc)[?1000l\(esc)[?1002l\(esc)[?1003l\(esc)[?1005l\(esc)[?1006l\(esc)[?1015l",
                       "a program without mouse modes: every one off")
        let allOff = "\(esc)[?1000l\(esc)[?1002l\(esc)[?1003l\(esc)[?1005l\(esc)[?1006l\(esc)[?1015l"
        XCTAssertEqual(MouseModes.restore([1002, 1006, 2004]), allOff + "\(esc)[?1002h\(esc)[?1006h",
                       "its own back after every one off (a reset after a set would undo it), nothing else touched")
        XCTAssertTrue(MouseModes.reporting([1003]))
        XCTAssertFalse(MouseModes.reporting([1006, 2004]), "an encoding alone reports nothing")
        // The modes the client follows are the program's own.
        var m = TerminalModes()
        m.feed(Array("\(esc)[?1002h\(esc)[?1006h".utf8))
        XCTAssertEqual(MouseModes.restore(m.dec), allOff + "\(esc)[?1002h\(esc)[?1006h")
    }

    /// 826 (the peer's 0.60.40 retest): a repaint set `?1000h ?1002h`, the program then reset only `?1002l` — tracking
    /// is one setting, so nothing reports any more, and a panel's close restores no tracking mode.
    func testTrackingIsOneSetting() {
        var m = TerminalModes()
        m.feed(Array("\(esc)[?1000h\(esc)[?1002h\(esc)[?1004h\(esc)[?1006h".utf8))
        XCTAssertEqual(m.dec.intersection(TerminalModes.mouseTracking), [1002], "setting one replaces the others")
        m.feed(Array("\(esc)[?1002l".utf8))
        XCTAssertFalse(MouseModes.reporting(m.dec), "resetting one turns tracking off")
        XCTAssertTrue(m.dec.contains(1006), "the encoding is its own mode")
        XCTAssertFalse(MouseModes.restore(m.dec).contains("[?1000h"))
        XCTAssertFalse(MouseModes.restore(m.dec).contains("[?1002h"))
        // A reset of a mode that is not the one on still turns tracking off (xterm, ghostty).
        m.feed(Array("\(esc)[?1003h\(esc)[?1000l".utf8))
        XCTAssertFalse(MouseModes.reporting(m.dec))
        XCTAssertEqual(MouseModes.trackingOff, "\(esc)[?1000l\(esc)[?1002l\(esc)[?1003l")
    }

    // MARK: the panel's hit map

    private func model(confirm: MenuPanel.Confirm? = nil, chooser: Int? = nil) -> MenuPanel.Model {
        let s: [MenuPanel.Entry] = [.init(name: "studio", program: "Claude Code", agent: "idle", folder: "~/a", fenced: true),
                                    .init(name: "engine", program: "Claude Code", agent: "working", folder: "~/b", fenced: true)]
        return MenuPanel.Model(session: "studio", place: "this Mac · fenced", listTitle: "Sessions on this Mac", sessions: s, chosen: 0,
                               canKeep: true, confirm: confirm, chooser: chooser, framePlace: "@mac")
    }

    private func find(_ l: MenuPanel.Layout, _ text: String) -> (row: Int, col: Int)? {
        for (i, r) in l.rows.enumerated() {
            let p = Style.strip(r)
            if let range = p.range(of: text) { return (i, p.distance(from: p.startIndex, to: range.lowerBound)) }
        }
        return nil
    }

    func testTheHitMapOfTheListAndTheKeys() throws {
        for (cols, rows) in [(80, 24), (120, 40)] {
            let l = try XCTUnwrap(MenuPanel.layout(model(), cols: cols, termRows: rows))
            let engine = try XCTUnwrap(find(l, "engine"))
            XCTAssertEqual(MenuPanel.click(l, row: engine.row, col: 0), .switchTo(1), "a session's row switches to it")
            let w = try XCTUnwrap(find(l, cols == 80 ? "w watch" : "w   watch"))
            XCTAssertEqual(MenuPanel.click(l, row: w.row, col: w.col + 1), .watch)
            let e = try XCTUnwrap(find(l, cols == 80 ? "e end" : "e   end"))
            XCTAssertEqual(MenuPanel.click(l, row: e.row, col: e.col), .ask(.end))
            let d = try XCTUnwrap(find(l, cols == 80 ? "d detach" : "d   detach"))
            XCTAssertEqual(MenuPanel.click(l, row: d.row, col: d.col + 2), .detach)
            let t = try XCTUnwrap(find(l, cols == 80 ? "t frame theme" : "t   frame theme"))
            XCTAssertEqual(MenuPanel.click(l, row: t.row, col: t.col), .themes)
            XCTAssertEqual(MenuPanel.click(l, row: 0, col: 3), .none, "the border does nothing")
            if cols == 80 {
                let bullet = try XCTUnwrap(find(l, " • e end"))
                XCTAssertEqual(MenuPanel.click(l, row: bullet.row, col: bullet.col + 1), .none, "between keys: nothing")
            }
        }
    }

    func testTheHitMapOfAQuestionAndTheChooser() throws {
        let q = try XCTUnwrap(MenuPanel.layout(model(confirm: .end), cols: 80, termRows: 24))
        let y = try XCTUnwrap(find(q, "y end it"))
        XCTAssertEqual(MenuPanel.click(q, row: y.row, col: y.col), .confirm(.end))
        let n = try XCTUnwrap(find(q, "n cancel"))
        XCTAssertEqual(MenuPanel.click(q, row: n.row, col: n.col + 3), .cancel)
        let c = try XCTUnwrap(MenuPanel.layout(model(chooser: 0), cols: 120, termRows: 40))
        let rule = try XCTUnwrap(find(c, "rule "))
        XCTAssertEqual(MenuPanel.click(c, row: rule.row, col: 30), .saveTheme(.rule), "a theme's row chooses and saves it")
        let back = try XCTUnwrap(find(c, "esc back"))
        XCTAssertEqual(MenuPanel.click(c, row: back.row, col: back.col), .closeThemes)
    }

    // MARK: the indicator

    func testTheIndicatorInEveryThemeAndWidth() {
        for theme in TerminalFrame.Theme.allCases {
            for depth in [NotRunningPanel.Depth.none, .basic, .c256, .truecolor] {
                for cols in [10, 20, 30, 44, 60, 80, 120] {
                    for mode in [TerminalFrame.Mode.control, .watch] {
                        func row(_ m: TerminalFrame.MouseState?) -> String {
                            TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: cols, depth: depth, key: "Ctrl-]", theme: theme, mouse: m)
                        }
                        let label = "\(theme) \(depth) \(cols) \(mode)"
                        let on = row(.on), off = row(.off), none = row(nil)
                        for r in [on, off, none] { XCTAssertLessThanOrEqual(Style.visibleWidth(r), cols - 1, label) }
                        XCTAssertFalse(Style.strip(none).contains("◉") || Style.strip(none).contains("○"), "no indicator with the setting off")
                        if cols >= 60 {
                            let p = Style.strip(on)
                            XCTAssertTrue(p.hasSuffix(" ◉") || p.hasSuffix(" ◉ "), "the last cell: \(label) \(p)")
                            XCTAssertTrue(Style.strip(off).contains(" ○"), label)
                            if cols >= 80 { XCTAssertTrue(p.contains("Ctrl-]"), "the words stay: \(label)") }
                        }
                        if depth == .truecolor, theme == .plain, cols >= 60 {
                            XCTAssertTrue(on.contains(NotRunningPanel.fg(NotRunningPanel.bright, depth, bold: true) + "◉"), "bright")
                            XCTAssertTrue(off.contains(NotRunningPanel.fg(NotRunningPanel.muted, depth) + "○"), "muted")
                        }
                    }
                }
            }
        }
        // The indicator goes before any word is cut.
        let tight = TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 21, depth: .none, key: "Ctrl-]", mouse: .on)
        XCTAssertFalse(tight.contains("…") && tight.contains("◉"), tight)
    }
}
