import Foundation
import XCTest
@testable import DozableTUI
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 823: the terminal frame — the filter that keeps the program out of the bottom row (`TerminalFrameFilter`), the
/// terminal's answers to the frame's cursor question (`CursorReplyTaker`), the row's words (`TerminalFrame`), and the
/// daemon refusing a watcher's keys and sizes (`HostServer.AttachState`).
final class TerminalFrameTests: XCTestCase {
    private let line = Array("[FRAME]".utf8)
    private func filter(rows: Int = 24) -> TerminalFrameFilter { TerminalFrameFilter(rows: rows, line: line) }
    private func b(_ s: String) -> [UInt8] { Array(s.utf8) }
    private func str(_ b: [UInt8]) -> String { String(decoding: b, as: UTF8.self) }
    /// The bytes a DECSC/DECRC draw writes (the cursor not known, the program's slot free).
    private func saving(rows: Int = 24) -> String { "\u{1B}7\u{1B}[\(rows);1H\u{1B}[2K\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}8" }
    /// The bytes a draw at (row, col) writes with no state to step around, then the SGR replayed.
    private func drawn(rows: Int = 24, at row: Int, _ col: Int, sgr: String = "") -> String {
        "\u{1B}[\(rows);1H\u{1B}[2K\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[\(row);\(col)H" + sgr
    }

    // MARK: ordinary output passes byte for byte

    func testOrdinaryOutputPassesByteIdentical() {
        let samples = [
            "hello, world\r\n",
            "\u{1B}[1;31mred\u{1B}[0m plain \u{1B}[38;2;10;20;30mrgb\u{1B}[m",
            "\u{1B}]0;a title\u{07}\u{1B}]8;;https://x.y/\u{1B}\\link\u{1B}]8;;\u{1B}\\",
            "\u{1B}[5;10H\u{1B}[K\u{1B}[2A\u{1B}[3C\u{1B}[?25l\u{1B}[?25h\u{1B}[?2004h",
            "\u{1B}P+q544e\u{1B}\\\u{1B}_Gf=24;AAAA\u{1B}\\",
            "tabs\there\u{08}\u{07}é ✓ 漢字 🎉",
            "\u{1B}[>4;2m\u{1B}[=1;1u\u{1B}[?1u\u{1B}[2 q\u{1B}[23;5H\u{1B}[1K",
            "\u{1B}=\u{1B}>\u{1B}(B\u{1B})0\u{0E}q\u{0F}",
        ]
        for s in samples {
            var f = filter()
            XCTAssertEqual(str(f.feed(b(s))), s, "passes as it is: \(s.debugDescription)")
            XCTAssertFalse(f.dirty, s.debugDescription)
        }
    }

    /// Feeding in pieces gives exactly what feeding whole gives — every cut, of every sample (the draws held back, as the
    /// client's coalescing does), and the frame drawn after it is the same.
    func testEverySplitGivesTheSameBytes() {
        let samples = [
            "abc\u{1B}[1;31mX\u{1B}[0m",
            "\u{1B}[H\u{1B}[2J\u{1B}[3J",
            "\u{1B}[?1049h\u{1B}[1;1H\u{1B}[2Jvim\u{1B}[24;80H",
            "\u{1B}c\u{1B}[H\u{1B}[2J\u{1B}[3J\u{1B}[5;7H",
            "\u{1B}[10;40r\u{1B}[r\u{1B}[3;30H\u{1B}[J",
            "\u{1B}]2;title with \u{1B}[ inside\u{07}\u{1B}[2J\u{1B}[H",
            "\u{1B}[!p\u{1B}[1;2Hx\u{1B}[!p",
            "\u{1B}7\u{1B}[4;4H\u{1B}8\u{1B}[0J",
            "\u{1B}(0lqk\u{1B}(B\u{1B}[H\u{1B}[2J",
            "\u{1B}[6n\u{1B}[?6h\u{1B}[2J",
            "\u{1B}#8\u{1B}[38:2::1:2:3m\u{1B}[H\u{1B}[J",
        ]
        for s in samples {
            let bytes = b(s)
            var whole = filter()
            let expected = whole.feed(bytes, draw: false)
            let expectedFrame = whole.flush()
            for cut in 0...bytes.count {
                var f = filter()
                let got = f.feed(Array(bytes[..<cut]), draw: false) + f.feed(Array(bytes[cut...]), draw: false)
                XCTAssertEqual(str(got), str(expected), "cut at \(cut) of \(s.debugDescription)")
                XCTAssertEqual(str(f.flush()), str(expectedFrame), "the frame after a cut at \(cut) of \(s.debugDescription)")
            }
            // Byte by byte, too.
            var one = filter()
            var got: [UInt8] = []
            for x in bytes { got += one.feed([x], draw: false) }
            XCTAssertEqual(str(got), str(expected), "byte by byte: \(s.debugDescription)")
        }
    }

    // MARK: the scroll region

    func testTheProgramsRegionIsClampedToItsRows() {
        let cases: [(String, String)] = [
            ("\u{1B}[r", "\u{1B}[1;23r"),
            ("\u{1B}[5;30r", "\u{1B}[5;23r"),
            ("\u{1B}[3r", "\u{1B}[3;23r"),
            ("\u{1B}[;0r", "\u{1B}[1;23r"),
            ("\u{1B}[0;24r", "\u{1B}[1;23r"),
            ("\u{1B}[2;10r", "\u{1B}[2;10r"),
            ("\u{1B}[2;23r", "\u{1B}[2;23r"),
        ]
        for (input, output) in cases {
            var f = filter()
            XCTAssertEqual(str(f.feed(b(input))), output, input.debugDescription)
        }
        XCTAssertEqual(str(filter().regionBytes()), "\u{1B}[1;23r")
        // A private or intermediate form is another sequence: untouched.
        var f = filter()
        XCTAssertEqual(str(f.feed(b("\u{1B}[?1;2r"))), "\u{1B}[?1;2r")
    }

    func testAnAddressPastTheProgramsRowsIsClamped() {
        var f = filter()
        XCTAssertEqual(str(f.feed(b("\u{1B}[30;5H"))), "\u{1B}[23;5H")
        XCTAssertEqual(str(f.feed(b("\u{1B}[24f"))), "\u{1B}[23;1f")
        XCTAssertEqual(str(f.feed(b("\u{1B}[99999;1H"))), "\u{1B}[23;1H")
        XCTAssertEqual(str(f.feed(b("\u{1B}[40d"))), "\u{1B}[23d")
        XCTAssertEqual(str(f.feed(b("\u{1B}[23;80H"))), "\u{1B}[23;80H", "the last row is the program's")
        XCTAssertEqual(str(f.feed(b("\u{1B}[0;0H"))), "\u{1B}[0;0H")
        XCTAssertEqual(f.cursor, TerminalFrameFilter.Cursor(row: 1, col: 1), "0 is the default")
    }

    // MARK: what clears the screen draws the frame again

    func testAClearAtAKnownCursorDrawsTheFrameInTheStream() {
        var f = filter()
        XCTAssertEqual(str(f.feed(b("\u{1B}[H\u{1B}[2J"))), "\u{1B}[H\u{1B}[2J" + drawn(at: 1, 1))
        XCTAssertFalse(f.dirty)
        XCTAssertEqual(str(f.feed(b("\u{1B}[5;9H\u{1B}[J"))), "\u{1B}[5;9H\u{1B}[J" + drawn(at: 5, 9), "ED 0 reaches the frame's row")
        XCTAssertEqual(str(f.feed(b("\u{1B}[3J"))), "\u{1B}[3J" + drawn(at: 5, 9))
        XCTAssertEqual(str(f.feed(b("\u{1B}[?2J"))), "\u{1B}[?2J" + drawn(at: 5, 9), "DECSED too")
        XCTAssertEqual(str(f.feed(b("\u{1B}[1J"))), "\u{1B}[1J" + drawn(at: 5, 9), "ED 1 too (any ED)")
        XCTAssertFalse(f.dirty)
    }

    /// The bug the peer found: a shell's prompt and `clear` erase below the cursor, after relative moves — the cursor is
    /// not known, and the frame must still come back.
    func testAnEraseBelowWithTheCursorNotKnownStillDrawsTheFrame() {
        for erase in ["\u{1B}[J", "\u{1B}[0J", "\u{1B}[2J\u{1B}[J", "\u{1B}[?J"] {
            var f = filter()
            XCTAssertEqual(str(f.feed(b("output\r\n" + erase))), "output\r\n" + erase + saving(), erase.debugDescription)
            XCTAssertFalse(f.dirty, erase.debugDescription)
        }
        // zsh's prompt: CR, erase below, the prompt, the right prompt over a cursor move, back.
        let zsh = "\r\u{1B}[0m\u{1B}[27m\u{1B}[24m\u{1B}[J~/src \u{1B}[01;32m%\u{1B}[00m \u{1B}[K\u{1B}[60C\u{1B}[90m12:01\u{1B}[39m\u{1B}[66D"
        var z = filter()
        XCTAssertEqual(str(z.feed(b(zsh))), zsh + saving(), "drawn once, after the burst, DECSC/DECRC (nothing of the shell's saved)")
        XCTAssertFalse(z.dirty)
        // `clear` (home, clear, clear the scrollback) — the cursor is known: a CUP back.
        var c = filter()
        _ = c.feed(b("prompt$ "))
        XCTAssertEqual(str(c.feed(b("\u{1B}[H\u{1B}[2J\u{1B}[3J"))), "\u{1B}[H\u{1B}[2J\u{1B}[3J" + drawn(at: 1, 1))
    }

    func testAClearDrawsAtTheNextAddressWhenTheProgramsSavedCursorIsInUse() {
        var f = filter()
        XCTAssertEqual(str(f.feed(b("\u{1B}7text\u{1B}[2J"))), "\u{1B}7text\u{1B}[2J")
        XCTAssertTrue(f.needsCursor, "printed since, and the slot is the program's: ask the terminal")
        XCTAssertEqual(str(f.feed(b("\u{1B}[7;3H"))), "\u{1B}[7;3H" + drawn(at: 7, 3), "or drawn at the program's next address")
        XCTAssertFalse(f.dirty)
        // The terminal never answered: DECSC/DECRC after all.
        var g = filter()
        _ = g.feed(b("\u{1B}7text\u{1B}[2J"))
        XCTAssertEqual(g.flush(), [])
        g.saveRestoreFallback = true
        XCTAssertFalse(g.needsCursor)
        XCTAssertEqual(str(g.flush()), saving())
    }

    func testABurstIsDrawnOnceAndNeverInsideACharacter() {
        var f = filter()
        let burst = "\u{1B}[H\u{1B}[2Ja\u{1B}[J\u{1B}[5;5H\u{1B}[2J\u{1B}[J"
        let out = str(f.feed(b(burst)))
        XCTAssertEqual(out.components(separatedBy: "[FRAME]").count, 2, "one draw for the whole burst")
        XCTAssertEqual(f.draws, 1)
        // Held back (the client's 50 ms), then flushed.
        var g = filter()
        XCTAssertEqual(str(g.feed(b("x\u{1B}[J"), draw: false)), "x\u{1B}[J")
        XCTAssertTrue(g.dirty)
        XCTAssertEqual(str(g.flush()), saving())
        // A read that ends inside a UTF-8 character waits for the rest.
        var h = filter()
        let snow = Array("☃".utf8)
        XCTAssertEqual(h.feed(b("\u{1B}[J") + snow.prefix(2)), b("\u{1B}[J") + snow.prefix(2))
        XCTAssertTrue(h.dirty)
        XCTAssertEqual(h.feed(Array(snow.suffix(1))), Array(snow.suffix(1)) + b(saving()))
    }

    func testTheTerminalsAnswerDrawsWhenNothingElseDoes() {
        var f = filter()
        _ = f.feed(b("\u{1B}7x\u{1B}[2J"))
        XCTAssertTrue(f.needsCursor)
        XCTAssertEqual(str(f.draw(atReportedRow: 4, col: 11)), drawn(at: 4, 11))
        XCTAssertFalse(f.dirty)
        XCTAssertEqual(f.draw(atReportedRow: 4, col: 11), [], "nothing more to draw")
    }

    func testAResetSetsTheRegionAgainAndDrawsTheFrame() {
        var f = filter()
        _ = f.feed(b("\u{1B}[1;31m\u{1B}[5;10r"))
        XCTAssertEqual(str(f.feed(b("\u{1B}c"))), "\u{1B}c\u{1B}[1;23r" + drawn(at: 1, 1), "RIS: no SGR left to replay")
        // The snapshot deckhold sends starts with exactly this.
        var g = filter()
        let snap = g.feed(b("\u{1B}[?1049l\u{1B}c\u{1B}[H\u{1B}[2J\u{1B}[3J"))
        XCTAssertTrue(str(snap).hasPrefix("\u{1B}[?1049l\u{1B}c\u{1B}[1;23r"))
        XCTAssertTrue(str(snap).hasSuffix("\u{1B}[3J" + drawn(at: 1, 1)))
        XCTAssertFalse(g.dirty)
        // DECALN fills the screen and resets the margins.
        var h = filter()
        XCTAssertEqual(str(h.feed(b("\u{1B}#8"))), "\u{1B}#8\u{1B}[1;23r" + drawn(at: 1, 1))
    }

    func testTheAlternateScreenDrawsTheFrame() {
        for m in ["1049", "1047", "47"] {
            for hl in ["h", "l"] {
                var f = filter()
                let out = str(f.feed(b("\u{1B}[3;4H\u{1B}[?\(m)\(hl)")))
                if m == "1049" && hl == "l" {
                    // Leaving 1049 restores the cursor saved when it was entered — none here: not known; the slot is free.
                    XCTAssertEqual(out, "\u{1B}[3;4H\u{1B}[?\(m)\(hl)" + saving(), "?\(m)\(hl)")
                } else {
                    XCTAssertEqual(out, "\u{1B}[3;4H\u{1B}[?\(m)\(hl)" + drawn(at: 3, 4), "?\(m)\(hl)")
                }
            }
        }
        // Entered and left: the cursor saved on entry comes back.
        var f = filter()
        _ = f.feed(b("\u{1B}[6;2H\u{1B}[?1049hvim\u{1B}[?1049l"))
        XCTAssertEqual(f.cursor, TerminalFrameFilter.Cursor(row: 6, col: 2))
        XCTAssertFalse(f.dirty, "drawn at once")
        // Several modes in one sequence.
        var g = filter()
        XCTAssertTrue(str(g.feed(b("\u{1B}[H\u{1B}[?25;1049;1006h"))).hasSuffix(drawn(at: 1, 1)))
    }

    func testASoftResetSetsTheRegionAgainAroundTheCursor() {
        var f = filter()
        XCTAssertEqual(str(f.feed(b("\u{1B}[4;6H\u{1B}[!p"))), "\u{1B}[4;6H\u{1B}[!p\u{1B}[1;23r\u{1B}[4;6H")
        var g = filter()
        XCTAssertEqual(str(g.feed(b("x\u{1B}[!p"))), "x\u{1B}[!p\u{1B}7\u{1B}[1;23r\u{1B}8", "not known: DECSC/DECRC")
    }

    // MARK: the draw steps around the program's state

    func testTheProgramsSGRIsReplayedAfterTheFrame() {
        var f = filter()
        XCTAssertEqual(str(f.feed(b("\u{1B}[1m\u{1B}[38;5;200m\u{1B}[H\u{1B}[2J"))),
                       "\u{1B}[1m\u{1B}[38;5;200m\u{1B}[H\u{1B}[2J" + drawn(at: 1, 1, sgr: "\u{1B}[1m\u{1B}[38;5;200m"))
        XCTAssertEqual(str(f.feed(b("\u{1B}[0;4m\u{1B}[2J"))), "\u{1B}[0;4m\u{1B}[2J" + drawn(at: 1, 1, sgr: "\u{1B}[0;4m"), "a reset starts again")
        // DECSC / DECRC carry it.
        var g = filter()
        _ = g.feed(b("\u{1B}[32m\u{1B}7\u{1B}[0m\u{1B}8"))
        XCTAssertEqual(str(g.feed(b("\u{1B}[H\u{1B}[2J"))), "\u{1B}[H\u{1B}[2J" + drawn(at: 1, 1, sgr: "\u{1B}[32m"))
        // Never more than the cap.
        var h = filter()
        for i in 1...100 { _ = h.feed(b("\u{1B}[\(30 + i % 8)m")) }
        let out = str(h.feed(b("\u{1B}[H\u{1B}[2J")))
        let replay = out.components(separatedBy: "[FRAME]\u{1B}[0m\u{1B}[1;1H").last ?? ""
        XCTAssertEqual(replay.components(separatedBy: "\u{1B}[").count - 1, TerminalFrameFilter.maximumSGR)
        // The XTMODKEYS form (`CSI > … m`) is not SGR.
        var k = filter()
        XCTAssertEqual(str(k.feed(b("\u{1B}[>4;2m\u{1B}[H\u{1B}[2J"))), "\u{1B}[>4;2m\u{1B}[H\u{1B}[2J" + drawn(at: 1, 1))
    }

    func testTheDrawNeverTouchesTheProgramsSavedCursor() {
        var f = filter()
        let out = str(f.feed(b("\u{1B}7\u{1B}[3;3H\u{1B}[2J")))
        XCTAssertEqual(out.components(separatedBy: "\u{1B}7").count, 2, "only the program's own DECSC")
        XCTAssertFalse(out.contains("\u{1B}8"), "no DECRC while the program's save waits for its restore")
        XCTAssertTrue(out.hasSuffix(drawn(at: 3, 3)))
        _ = f.feed(b("x\u{1B}[J"))
        XCTAssertTrue(f.needsCursor, "not known and the slot is the program's: the terminal is asked")
        for saveForm in ["\u{1B}[s", "\u{1B}[?1049h"] {
            var g = filter()
            _ = g.feed(b(saveForm + "x\u{1B}[J"))
            XCTAssertTrue(g.needsCursor, saveForm.debugDescription)
        }
        var g = filter()
        _ = g.feed(b("\u{1B}[9;9H\u{1B}[s\u{1B}[1;1H\u{1B}[u"))
        XCTAssertEqual(g.cursor, TerminalFrameFilter.Cursor(row: 9, col: 9), "SCOSC/SCORC as DECSC/DECRC")
    }

    func testTheLineDrawingSetAndShiftOutAreSteppedAround() {
        var f = filter()
        let out = str(f.feed(b("\u{1B}(0\u{0E}\u{1B}[H\u{1B}[2J")))
        XCTAssertTrue(out.hasSuffix("\u{1B}[2J\u{0F}\u{1B}(B\u{1B}[24;1H\u{1B}[2K\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}(0\u{0E}\u{1B}[1;1H"), out.debugDescription)
    }

    func testOriginAndInsertModeAreSteppedAround() {
        var f = filter()
        _ = f.feed(b("\u{1B}[5;20r\u{1B}[?6h\u{1B}[4h"))
        // In origin mode an address is the region's: never clamped, and the frame's row is reached with origin off.
        XCTAssertEqual(str(f.feed(b("\u{1B}[30;3H"))), "\u{1B}[30;3H")
        XCTAssertEqual(f.cursor, TerminalFrameFilter.Cursor(row: 20, col: 3))
        let out = str(f.feed(b("\u{1B}[2;3H\u{1B}[2J")))
        XCTAssertEqual(out, "\u{1B}[2;3H\u{1B}[2J\u{1B}[?6l\u{1B}[4l\u{1B}[24;1H\u{1B}[2K\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[4h\u{1B}[?6h\u{1B}[2;3H")
        // A reported position in origin mode is the region's too.
        _ = f.feed(b("x\u{1B}[2J"), draw: false)
        XCTAssertTrue(str(f.draw(atReportedRow: 3, col: 1)).hasSuffix("\u{1B}[?6h\u{1B}[3;1H"))
        XCTAssertEqual(f.cursor, TerminalFrameFilter.Cursor(row: 7, col: 1))
    }

    // MARK: the client's calls

    func testTheProgramsCursorQuestionsAreCounted() {
        var f = filter()
        _ = f.feed(b("\u{1B}[6n\u{1B}[5n\u{1B}[?6n\u{1B}[6n"))
        XCTAssertEqual(f.takeProgramCursorQueries(), 2, "only CSI 6n (DECXCPR's answer is another form)")
        XCTAssertEqual(f.takeProgramCursorQueries(), 0)
    }

    func testAResizeSetsTheRegionAndDrawsAtTheNewLastRow() {
        var f = filter()
        XCTAssertEqual(str(f.resized(rows: 30)), "\u{1B}[1;29r" + drawn(rows: 30, at: 1, 1))
        XCTAssertEqual(f.rows, 30)
        XCTAssertEqual(str(f.feed(b("\u{1B}[40;1H"))), "\u{1B}[29;1H")
    }

    func testMarkDirtyDrawsNowOnlyAtAKnownCursor() {
        var f = filter()
        _ = f.feed(b("\u{1B}[2;2H"))
        f.line = Array("[NEW]".utf8)
        XCTAssertEqual(str(f.markDirty()), "\u{1B}[24;1H\u{1B}[2K\u{1B}[0m[NEW]\u{1B}[0m\u{1B}[2;2H")
        _ = f.feed(b("abc"))
        XCTAssertEqual(str(f.markDirty()), "\u{1B}7\u{1B}[24;1H\u{1B}[2K\u{1B}[0m[NEW]\u{1B}[0m\u{1B}8", "not known: DECSC/DECRC")
        // Half a sequence held: nothing drawn into the middle of it.
        var g = filter()
        _ = g.feed(b("\u{1B}[2;2H\u{1B}["))
        XCTAssertEqual(g.markDirty(), [])
        XCTAssertEqual(str(g.feed(b("H"))), "\u{1B}[H" + "\u{1B}[24;1H\u{1B}[2K\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[1;1H")
    }

    func testOddSequencesPassAndNeverWedgeTheFilter() {
        var f = filter()
        let long = "\u{1B}[" + String(repeating: "1;", count: 200) + "m"
        XCTAssertEqual(str(f.feed(b(long))), long, "a CSI past the limit goes out as it is")
        XCTAssertEqual(str(f.feed(b("\u{1B}[1;2\u{18}after"))), "\u{1B}[1;2\u{18}after", "CAN cancels")
        XCTAssertEqual(str(f.feed(b("\u{1B}\u{1B}[H"))), "\u{1B}\u{1B}[H")
        XCTAssertEqual(str(f.feed(b("x\u{1B}]0;never ended"))), "x\u{1B}]0;never ended")
        XCTAssertEqual(str(f.feed(b("\u{1B}[2J"), draw: false)), "\u{1B}[2J", "ESC ends an unfinished string: the clear is read")
        XCTAssertTrue(f.dirty)
        XCTAssertEqual(str(TerminalFrameFilter.restore(rows: 24)), "\u{1B}7\u{1B}[r\u{1B}[24;1H\u{1B}[2K\u{1B}8")
    }

    // MARK: the terminal's answer to the frame's own question

    func testTheFramesCursorAnswerIsTakenAndTheProgramsPass() {
        var t = CursorReplyTaker()
        XCTAssertEqual(t.feed(b("ab\u{1B}[3;4R"), expecting: false) { _, _ in true }.pass, b("ab\u{1B}[3;4R"), "not expecting: everything passes")
        var queue = [false, true]                                   // the program asked first
        let r = t.feed(b("x\u{1B}[1;1Ry\u{1B}[12;40Rz"), expecting: true) { _, _ in queue.removeFirst() }
        XCTAssertEqual(r.pass, b("x\u{1B}[1;1Ryz"))
        XCTAssertEqual(r.taken.count, 1)
        XCTAssertEqual(r.taken.first?.row, 12)
        XCTAssertEqual(r.taken.first?.col, 40)
        // Cut anywhere: held until whole.
        let reply = b("\u{1B}[7;9R")
        for cut in 1..<reply.count {
            var u = CursorReplyTaker()
            let a = u.feed(Array(reply[..<cut]), expecting: true) { _, _ in true }
            let c = u.feed(Array(reply[cut...]), expecting: true) { _, _ in true }
            XCTAssertEqual(a.pass + c.pass, cut == 1 ? reply : [], "cut at \(cut)")
            XCTAssertEqual(a.taken.count + c.taken.count, cut == 1 ? 0 : 1, "cut at \(cut)")
        }
        // A key that only looks like the start of one passes; a lone Esc is never held.
        var v = CursorReplyTaker()
        XCTAssertEqual(v.feed(b("\u{1B}[A"), expecting: true) { _, _ in true }.pass, b("\u{1B}[A"))
        XCTAssertEqual(v.feed(b("\u{1B}"), expecting: true) { _, _ in true }.pass, b("\u{1B}"))
        XCTAssertEqual(v.feed(b("\u{1B}[1;5u"), expecting: true) { _, _ in true }.pass, b("\u{1B}[1;5u"), "a CSI-u key")
    }

    // MARK: the row's words

    /// `ui.terminal_frame_theme`: every theme says the same words as plain, fits, resets after itself, has no escape with
    /// colour off, and carries its own backgrounds.
    func testEveryFrameThemeSaysTheSameWordsAndFits() {
        typealias P = NotRunningPanel
        XCTAssertEqual(TerminalFrame.theme(setting: "gradient"), .gradient)
        XCTAssertEqual(TerminalFrame.theme(setting: nil), .plain)
        XCTAssertEqual(TerminalFrame.theme(setting: "bogus"), .plain)
        XCTAssertEqual(TerminalFrame.Theme.allCases.map(\.rawValue), ["plain", "inverse", "gradient", "segments", "badges", "rule"])
        /// The words, without the joints: spaces, the hatch and the rule.
        func words(_ s: String) -> [String] {
            Style.strip(s).split(whereSeparator: { $0 == " " || $0 == "╱" || $0 == "─" }).map(String.init)
        }
        let cases: [(TerminalFrame.Mode, String?, String?)] = [(.control, nil, nil), (.watch, nil, nil), (.watch, "100×30 session > 60×20 terminal", nil),
                                                               (.watch, nil, "read-only — Ctrl-] c to take control")]
        for cols in [8, 12, 20, 30, 44, 60, 80, 120, 200] {
            for (mode, over, flash) in cases {
                let plain = TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: cols, depth: .none, key: "Ctrl-]",
                                               oversize: over, flash: flash)
                for theme in TerminalFrame.Theme.allCases {
                    let off = TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: cols, depth: .none, key: "Ctrl-]",
                                                 oversize: over, flash: flash, theme: theme)
                    XCTAssertEqual(off, plain, "colour off is plain: \(theme) \(cols)")
                    XCTAssertFalse(off.contains("\u{1B}"))
                    for depth in [P.Depth.basic, .c256, .truecolor] {
                        let row = TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: cols, depth: depth, key: "Ctrl-]",
                                                     oversize: over, flash: flash, theme: theme)
                        let label = "\(theme) \(mode) \(depth) \(cols) over=\(over != nil) flash=\(flash != nil)"
                        XCTAssertLessThanOrEqual(Style.visibleWidth(row), cols - 1, label)
                        // Its last escape is a reset: nothing it paints reaches past the row.
                        if let last = row.range(of: "\u{1B}[", options: .backwards) {
                            XCTAssertTrue(row[last.lowerBound...].hasPrefix("\u{1B}[0m"), "reset after the row: \(label)")
                        }
                        if theme == .rule, Style.strip(row).count == cols - 1, !Style.strip(plain).hasSuffix("…") {
                            // The rule's joints are wider: the same words, in the same order, maybe one step further down.
                            let w = words(row)
                            XCTAssertTrue(w.allSatisfy(words(plain).contains) || words(plain).allSatisfy(w.contains), "\(label): \(Style.strip(row))")
                        } else if theme != .rule {
                            XCTAssertEqual(words(row), words(plain), label)
                        }
                        let amber = mode == .watch || flash != nil
                        let cut = Style.strip(plain).hasSuffix("…") || !Style.strip(plain).contains("●") && !Style.strip(plain).contains("◌") && flash == nil
                        switch theme {
                        case .inverse:
                            XCTAssertTrue(row.contains(P.bg(amber ? P.warning : P.strong, depth)), label)
                            XCTAssertEqual(Style.strip(row).count, cols - 1, "the bar fills the row: \(label)")
                        case .gradient:
                            let first = depth == .basic ? P.bg(amber ? P.warning : P.strong, depth)
                                                        : P.bg(amber ? NotRunningPanel.RGB.amberDark : P.deep, depth)
                            XCTAssertTrue(row.contains(first), "it starts deep: \(label)")
                            XCTAssertEqual(Style.strip(row).count, cols - 1, label)
                        case .segments where !cut && !Style.strip(row).hasSuffix("…"):
                            XCTAssertTrue(row.contains(P.bg(amber ? P.warning : P.success, depth)) || row.contains(P.bg(P.warning, depth)), "the mode's block: \(label)")
                        case .badges where !cut && !Style.strip(row).hasSuffix("…"):
                            XCTAssertTrue(row.contains(P.bg(amber ? P.warning : P.success, depth)), "the mode's badge: \(label)")
                        case .plain, .rule:
                            XCTAssertFalse(row.contains("\u{1B}[48;") || row.contains("\u{1B}[4"), "no background: \(label)")
                        default: break
                        }
                    }
                }
            }
        }
    }

    func testTheThemesLookAsDescribed() {
        func row(_ t: TerminalFrame.Theme, _ m: TerminalFrame.Mode = .control, depth: NotRunningPanel.Depth = .truecolor) -> String {
            TerminalFrame.line(session: "docs-site", place: "@mac", mode: m, cols: 80, depth: depth, key: "Ctrl-]", theme: t)
        }
        let rule = Style.strip(row(.rule))
        XCTAssertTrue(rule.hasPrefix("── Dozable ─ docs-site · @mac ─ ● control ─"), rule)
        XCTAssertTrue(rule.hasSuffix(" Ctrl-] menu ──"), rule)
        XCTAssertEqual(rule.count, 79)
        let seg = row(.segments)
        XCTAssertTrue(seg.contains(NotRunningPanel.bg(NotRunningPanel.deep, .truecolor)) && seg.contains(NotRunningPanel.bg(NotRunningPanel.strong, .truecolor))
                      && seg.contains(NotRunningPanel.bg(NotRunningPanel.success, .truecolor)))
        XCTAssertFalse(seg.unicodeScalars.contains { (0xE0A0...0xE0D7).contains($0.value) }, "no powerline glyphs")
        let badges = row(.badges)
        XCTAssertTrue(badges.contains(NotRunningPanel.bg(NotRunningPanel.strong, .truecolor)), "the Dozable badge")
        XCTAssertTrue(row(.badges, .watch).contains(NotRunningPanel.bg(NotRunningPanel.warning, .truecolor)), "watching: an amber badge")
        // gradient: many backgrounds, from deep to bright
        let g = row(.gradient)
        XCTAssertTrue(g.contains(NotRunningPanel.bg(NotRunningPanel.deep, .truecolor)) && g.contains(NotRunningPanel.bg(NotRunningPanel.bright, .truecolor)))
        XCTAssertGreaterThan(g.components(separatedBy: "\u{1B}[48;2;").count, 20)
        XCTAssertEqual(row(.gradient, depth: .basic), row(.inverse, depth: .basic), "16 colours: as inverse")
        XCTAssertTrue(row(.gradient, depth: .c256).contains("\u{1B}[48;5;"), "256 colours: quantised")
    }

    func testTheRowSaysTheSessionWhereTheModeAndTheKey() {
        for cols in [10, 20, 30, 40, 60, 80, 120, 200] {
            for mode in [TerminalFrame.Mode.control, .watch] {
                for depth in [NotRunningPanel.Depth.none, .basic, .c256, .truecolor] {
                    let row = TerminalFrame.line(session: "claude", place: "@mac", mode: mode, cols: cols, depth: depth, key: "Ctrl-]",
                                                 oversize: mode == .watch ? "200×60 session > 80×24 terminal" : nil)
                    let plain = Style.strip(row)
                    XCTAssertLessThanOrEqual(plain.count, cols - 1, "\(cols) \(mode) \(depth): \(plain)")
                    if depth == .none { XCTAssertFalse(row.contains("\u{1B}"), "colour off: no escape") }
                    XCTAssertEqual(plain, TerminalFrame.line(session: "claude", place: "@mac", mode: mode, cols: cols, depth: .none, key: "Ctrl-]",
                                                            oversize: mode == .watch ? "200×60 session > 80×24 terminal" : nil),
                                   "the same words in every depth")
                    if mode == .watch, cols >= 20 {
                        XCTAssertTrue(plain.hasPrefix(" 200×60 session"), "the size first: \(plain)")
                    }
                    if cols >= 120 {
                        XCTAssertTrue(plain.contains("claude · @mac"), plain)
                        XCTAssertTrue(plain.contains(mode == .control ? "● control" : "◌ watching — read-only"), plain)
                        XCTAssertTrue(plain.contains(mode == .control ? "Ctrl-] menu" : "Ctrl-] c control"), plain)
                    }
                }
            }
        }
        let wide = TerminalFrame.line(session: "claude", place: "deckosaurus", mode: .control, cols: 100, depth: .none, key: "Ctrl-]")
        XCTAssertTrue(wide.contains("╱"), "the panel's hatch fills the room")
        XCTAssertTrue(wide.hasSuffix(" Ctrl-] menu "))
        let narrow = TerminalFrame.line(session: "a-very-long-session-name", place: "@mac", mode: .watch, cols: 30, depth: .none, key: "Ctrl-]")
        XCTAssertTrue(narrow.hasSuffix("…"), narrow)
        XCTAssertFalse(TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .none, key: nil).contains("menu"),
                       "no detach key: no menu to name")
        let c256 = TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .c256, key: "Ctrl-]")
        XCTAssertTrue(c256.contains("\u{1B}[1;38;5;"), "the panel's palette")
    }

    func testWhenTheFrameShowsAndTheSizeTheSessionIsTold() {
        XCTAssertFalse(TerminalFrame.wanted(flag: nil, setting: nil), "no value at all: off (the setting's own default, on since 828, is resolved before this)")
        XCTAssertFalse(TerminalFrame.wanted(flag: nil, setting: "off"))
        XCTAssertTrue(TerminalFrame.wanted(flag: nil, setting: "on"))
        XCTAssertFalse(TerminalFrame.wanted(flag: false, setting: "on"), "--no-frame over the setting")
        XCTAssertTrue(TerminalFrame.wanted(flag: true, setting: "off"), "--frame over the setting")
        XCTAssertTrue(TerminalFrame.active(wanted: true, stdinTTY: true, stdoutTTY: true, rows: 10))
        XCTAssertFalse(TerminalFrame.active(wanted: true, stdinTTY: true, stdoutTTY: true, rows: 9), "too few rows")
        XCTAssertFalse(TerminalFrame.active(wanted: true, stdinTTY: false, stdoutTTY: true, rows: 40), "not a terminal")
        XCTAssertFalse(TerminalFrame.active(wanted: true, stdinTTY: true, stdoutTTY: false, rows: 40), "not a terminal")
        XCTAssertEqual(TerminalFrame.sessionSize(TermSize(cols: 80, rows: 24), frame: true), TermSize(cols: 80, rows: 23))
        XCTAssertEqual(TerminalFrame.sessionSize(TermSize(cols: 80, rows: 24), frame: false), TermSize(cols: 80, rows: 24))
        XCTAssertNil(TerminalFrame.oversize(session: TermSize(cols: 80, rows: 23), terminal: TermSize(cols: 80, rows: 24), frame: true))
        XCTAssertNotNil(TerminalFrame.oversize(session: TermSize(cols: 80, rows: 24), terminal: TermSize(cols: 80, rows: 24), frame: true))
        XCTAssertEqual(TerminalFrame.oversize(session: TermSize(cols: 100, rows: 30), terminal: TermSize(cols: 60, rows: 20), frame: false),
                       "100×30 session > 60×20 terminal")
        XCTAssertEqual(TerminalFrame.watchingLine(session: "deckosaurus", key: "Ctrl-]"),
                       "watching deckosaurus — read-only · Ctrl-] c to take control")
        // The size first, so a 60-column line still says it.
        let note = TerminalFrame.oversize(session: TermSize(cols: 100, rows: 30), terminal: TermSize(cols: 60, rows: 20), frame: true)
        XCTAssertTrue(TerminalFrame.watchingLine(session: "deckosaurus", key: "Ctrl-]", oversize: note)
            .hasPrefix("100×30 session > 60×20 terminal · watching"))
        let sixty = TerminalFrame.line(session: "deckosaurus", place: "@mac", mode: .watch, cols: 60, depth: .none, key: "Ctrl-]", oversize: note)
        XCTAssertTrue(sixty.hasPrefix(" 100×30 session > 60×20 terminal"), sixty)
        XCTAssertLessThanOrEqual(sixty.count, 59)
        // A watcher's key: the hint in place of the mode.
        let flash = TerminalFrame.line(session: "s", place: "@mac", mode: .watch, cols: 100, depth: .none, key: "Ctrl-]",
                                       flash: "read-only — Ctrl-] c to take control")
        XCTAssertTrue(flash.contains("read-only — Ctrl-] c to take control") && !flash.contains("◌"), flash)
    }

    func testTheSettingIsInTheSchema() throws {
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.terminalFrame })
        // 828 (owner): on by default — every attach shows the row; --no-frame or the setting off takes it away.
        XCTAssertEqual(d.defaultValue, .string("on"))
        XCTAssertEqual(d.environment, "DOZ_TERMINAL_FRAME")
        guard case .choice(let c) = d.type else { return XCTFail("a choice") }
        XCTAssertEqual(c, ["off", "on"])
    }

    // MARK: the daemon refuses a watcher's keys and sizes

    func testTheDaemonDropsAWatchersKeysAndSizes() {
        var r = HostRequest(.attach, name: "@mac")
        r.cols = 120
        r.rows = 40
        r.watch = true
        let w = HostServer.AttachState(request: r)
        XCTAssertEqual(w.size, TermSize(cols: 0, rows: 0), "a watcher's HELLO never sizes the session, whatever it asked")
        XCTAssertTrue(w.watch)
        var parser = ClientWire.Parser()
        let frames = parser.feed(ClientWire.hello(TermSize(cols: 100, rows: 30)) + Array("rm -rf /\r".utf8)
                                 + ClientWire.resize(TermSize(cols: 90, rows: 20)) + ClientWire.repaint)
        XCTAssertEqual(frames.count, 4)
        XCTAssertEqual(frames.compactMap(w.admit), [.repaint], "only its own fresh snapshot")
        // In control, everything as before.
        r.watch = nil
        let c = HostServer.AttachState(request: r)
        XCTAssertEqual(c.size, TermSize(cols: 120, rows: 40))
        XCTAssertEqual(frames.compactMap(c.admit), frames)
    }

    func testWatchIsOnTheWireOnlyWhenAsked() throws {
        let old = try HostWire.encoder.encode(HostRequest(.attach, name: "@mac"))
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("watch"))
        var r = HostRequest(.attach, name: "@mac")
        r.watch = true
        XCTAssertEqual(try HostWire.decoder.decode(HostRequest.self, from: try HostWire.encoder.encode(r)).watch, true)
    }
}
