import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableTUI

/// 942: the frame's update mark `↻` — just before the mouse mark while the session's holder (or this attach) is older than
/// the running doz, in the panels' amber, cut together with the mouse mark, never on an ended session.
final class TerminalFrameUpdateMarkTests: XCTestCase {
    typealias P = NotRunningPanel

    func words(behind: Bool = true) -> FrameWords {
        var w = FrameWords(session: "docs-site", place: "@mac", folder: "~/Developer/docs-site")
        w.behind = behind
        return w
    }

    func testItSitsJustBeforeTheMouseMarkInEveryThemeDepthAndMode() {
        for theme in TerminalFrame.Theme.allCases {
            for depth in [P.Depth.none, .basic, .c256, .truecolor] {
                for mode in [TerminalFrame.Mode.control, .watch] {
                    let label = "\(theme) \(depth) \(mode)"
                    for mouse in [TerminalFrame.MouseState.on, .off] {
                        let row = TerminalFrame.line(words(), mode: mode, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: mouse)
                        let text = Style.strip(row)
                        let glyph = mouse == .on ? TerminalFrame.mouseOnGlyph : TerminalFrame.mouseOffGlyph
                        XCTAssertTrue(text.contains("↻ " + glyph), "\(label): \(text)")
                        XCTAssertEqual(text.components(separatedBy: "↻").count, 2, "one mark: \(label)")
                        XCTAssertLessThanOrEqual(Style.visibleWidth(row), 119, label)
                        if depth == .none { XCTAssertFalse(row.contains("\u{1B}"), "colour off: the bare mark (\(label))") }
                    }
                    // With the mouse setting off: the mark alone at the right end.
                    let alone = Style.strip(TerminalFrame.line(words(), mode: mode, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: nil))
                    XCTAssertTrue(alone.contains("↻") && !alone.contains("◉") && !alone.contains("○"), "\(label): \(alone)")
                    XCTAssertTrue(alone.trimmingCharacters(in: CharacterSet(charactersIn: " ─")).hasSuffix("↻"), "\(label): at the right end: \(alone)")
                    // Not behind: no mark.
                    let quiet = Style.strip(TerminalFrame.line(words(behind: false), mode: mode, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on))
                    XCTAssertFalse(quiet.contains("↻"), label)
                }
            }
        }
    }

    /// Amber (#D98E1A) where the bar is not amber; black on an amber (watching) bar; 16 colours: yellow, black on yellow.
    func testItsColour() {
        for theme in TerminalFrame.Theme.allCases {
            for mode in [TerminalFrame.Mode.control, .watch] {
                let amberBar = mode == .watch && (theme == .inverse || theme == .gradient)
                for depth in [P.Depth.c256, .truecolor] {
                    let row = TerminalFrame.line(words(), mode: mode, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on)
                    let fg = P.fg(amberBar ? .black : P.warning, depth)
                    let want = String(fg.dropFirst(2)) + "↻"
                    XCTAssertTrue(row.contains(want), "\(theme) \(mode) \(depth): \(row.debugDescription)")
                    XCTAssertTrue(row.hasSuffix("\u{1B}[0m"), "reset after the row")
                }
                let basic = TerminalFrame.line(words(), mode: mode, cols: 120, depth: .basic, key: "Ctrl-]", theme: theme, mouse: .on)
                let gradientOnBasicIsInverse = theme == .gradient
                let want = amberBar || (gradientOnBasicIsInverse && mode == .watch) ? "30m↻" : "33m↻"
                XCTAssertTrue(basic.contains(want), "\(theme) \(mode) 16 colours: \(basic.debugDescription)")
            }
        }
        // The neutral theme: bold amber; 16 colours "1;33".
        let n = TerminalFrame.line(words(), mode: .control, cols: 120, depth: .basic, key: "Ctrl-]", theme: .neutral, mouse: .on)
        XCTAssertTrue(n.contains("\u{1B}[1;33m↻"), n.debugDescription)
        XCTAssertEqual(TerminalFrame.neutralStyle(.update).fg, P.warning)
        XCTAssertTrue(TerminalFrame.neutralStyle(.update).bold)
    }

    func testNeverOnAnEndedSession() {
        for theme in TerminalFrame.Theme.allCases {
            for ended in [TerminalFrame.Ended.ended(0), .crashed(137)] {
                for depth in [P.Depth.none, .truecolor] {
                    let row = Style.strip(TerminalFrame.line(words(), mode: .control, cols: 120, depth: depth, key: "Ctrl-]", theme: theme,
                                                             mouse: .on, ended: ended))
                    XCTAssertFalse(row.contains("↻"), "\(theme) \(ended): \(row)")
                }
            }
        }
    }

    /// Narrowing: the mark and the mouse mark go together, as one group, and before any word is cut.
    func testItGoesWithTheMouseMarkAsTheRowNarrows() {
        for theme in TerminalFrame.Theme.allCases {
            for depth in [P.Depth.none, .truecolor] {
                for mode in [TerminalFrame.Mode.control, .watch] {
                    var gone = false
                    for cols in stride(from: 120, through: 10, by: -1) {
                        let row = TerminalFrame.line(words(), mode: mode, cols: cols, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on)
                        let t = Style.strip(row)
                        let label = "\(theme) \(depth) \(mode) \(cols): \(t)"
                        XCTAssertLessThanOrEqual(Style.visibleWidth(row), cols - 1, label)
                        XCTAssertEqual(t.contains("↻"), t.contains("◉"), "together: \(label)")
                        if t.contains("↻") {
                            XCTAssertFalse(gone, "never back once gone: \(label)")
                            XCTAssertFalse(t.hasSuffix("…"), "no word is cut while the mark shows: \(label)")
                        } else { gone = true }
                    }
                    XCTAssertTrue(gone, "it goes at some width (\(theme) \(depth) \(mode))")
                }
            }
        }
    }

    /// A click on the mark hits it (its column, as drawn), in every theme.
    func testAClickOnItHitsIt() {
        for theme in TerminalFrame.Theme.allCases {
            for depth in [P.Depth.none, .truecolor] {
                let row = Style.strip(TerminalFrame.line(words(), mode: .control, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on))
                guard let i = Array(row).firstIndex(of: "↻") else { XCTFail("\(theme): no mark"); continue }
                XCTAssertEqual(TerminalFrame.hit(words(), mode: .control, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on, col: i + 1),
                               .update, "\(theme) \(depth)")
                XCTAssertNotEqual(TerminalFrame.hit(words(), mode: .control, cols: 120, depth: depth, key: "Ctrl-]", theme: theme, mouse: .on, col: i + 3),
                                  .update, "the mouse mark is not it (\(theme) \(depth))")
            }
        }
    }

    /// The border row above it stays quiet: the mark changes no border colour.
    func testTheBorderStaysQuiet() {
        for theme in TerminalFrame.Theme.allCases {
            let with = TerminalFrame.borderLine(words(), mode: .control, cols: 120, depth: .truecolor, key: "Ctrl-]", theme: theme, mouse: .on)
            let without = TerminalFrame.borderLine(words(behind: false), mode: .control, cols: 120, depth: .truecolor, key: "Ctrl-]", theme: theme, mouse: .on)
            XCTAssertEqual(with, without, "\(theme)")
        }
    }

    func testAnAttachOlderThanTheDaemon() {
        XCTAssertEqual(AttachBehind.decide(this: "0.60.92", daemon: "0.60.93"), "0.60.93")
        XCTAssertNil(AttachBehind.decide(this: "0.60.92", daemon: "0.60.92"))
        XCTAssertNil(AttachBehind.decide(this: "0.60.93", daemon: "0.60.92"), "an older daemon is noteHostBuild's")
        XCTAssertNil(AttachBehind.decide(this: "0.60.92", daemon: nil), "an older daemon says nothing")
        XCTAssertNil(AttachBehind.decide(this: "0.60.92", daemon: "junk"))
        let h = MacHolderRow(version: "0.60.87", current: "0.60.92", behind: true)
        XCTAssertEqual(AttachBehind.notice(session: "s", holder: h, attachBehind: nil, this: "0.60.92"),
                       "↻ s runs doz 0.60.87 — Ctrl-] r restarts it on 0.60.92")
        XCTAssertEqual(AttachBehind.notice(session: "s", holder: nil, attachBehind: "0.60.93", this: "0.60.92"),
                       "↻ this terminal runs doz 0.60.92; doz 0.60.93 runs now — detach and attach again")
        XCTAssertNil(AttachBehind.notice(session: "s", holder: nil, attachBehind: nil, this: "0.60.92"))
    }
}
