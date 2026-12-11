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
    private func saving(rows: Int = 24) -> String { "\u{1B}7\u{1B}[\(rows);1H\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}8" }
    /// The bytes a draw at (row, col) writes with no state to step around, then the SGR replayed.
    private func drawn(rows: Int = 24, at row: Int, _ col: Int, sgr: String = "") -> String {
        "\u{1B}[\(rows);1H\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}[\(row);\(col)H" + sgr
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
        let replay = out.components(separatedBy: "[FRAME]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}[1;1H").last ?? ""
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
        XCTAssertTrue(out.hasSuffix("\u{1B}[2J\u{0F}\u{1B}(B\u{1B}[24;1H\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}(0\u{0E}\u{1B}[1;1H"), out.debugDescription)
    }

    func testOriginAndInsertModeAreSteppedAround() {
        var f = filter()
        _ = f.feed(b("\u{1B}[5;20r\u{1B}[?6h\u{1B}[4h"))
        // In origin mode an address is the region's: never clamped, and the frame's row is reached with origin off.
        XCTAssertEqual(str(f.feed(b("\u{1B}[30;3H"))), "\u{1B}[30;3H")
        XCTAssertEqual(f.cursor, TerminalFrameFilter.Cursor(row: 20, col: 3))
        let out = str(f.feed(b("\u{1B}[2;3H\u{1B}[2J")))
        XCTAssertEqual(out, "\u{1B}[2;3H\u{1B}[2J\u{1B}[?6l\u{1B}[4l\u{1B}[24;1H\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}[4h\u{1B}[?6h\u{1B}[2;3H")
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
        XCTAssertEqual(str(f.markDirty()), "\u{1B}[24;1H\u{1B}[0m[NEW]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}[2;2H")
        _ = f.feed(b("abc"))
        XCTAssertEqual(str(f.markDirty()), "\u{1B}7\u{1B}[24;1H\u{1B}[0m[NEW]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}8", "not known: DECSC/DECRC")
        // Half a sequence held: nothing drawn into the middle of it.
        var g = filter()
        _ = g.feed(b("\u{1B}[2;2H\u{1B}["))
        XCTAssertEqual(g.markDirty(), [])
        XCTAssertEqual(str(g.feed(b("H"))), "\u{1B}[H" + "\u{1B}[24;1H\u{1B}[0m[FRAME]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}[1;1H")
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
        // 840: neutral is the default (unset or unknown), and listed first.
        XCTAssertEqual(TerminalFrame.theme(setting: nil), .neutral)
        XCTAssertEqual(TerminalFrame.theme(setting: "bogus"), .neutral)
        XCTAssertEqual(TerminalFrame.theme(setting: "plain"), .plain, "a theme set stays set")
        XCTAssertEqual(TerminalFrame.Theme.allCases.map(\.rawValue), ["neutral", "plain", "inverse", "gradient", "segments", "badges", "rule"])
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
                        } else if theme == .neutral {
                            // 840: neutral joins its parts with two spaces where the others put " · " (the mockup).
                            // A cut row then shows one more character of the cut word.
                            let n = Style.strip(plain).hasSuffix("…") ? 1 : 0
                            XCTAssertEqual(words(row).filter { $0 != "·" }.dropLast(n), words(plain).filter { $0 != "·" }.dropLast(n), label)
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
                        case .neutral:
                            if depth == .basic {
                                XCTAssertFalse(row.contains("\u{1B}[4"), "16 colours: no bar: \(label)")
                            } else {
                                XCTAssertTrue(row.contains(P.bg(TerminalFrame.Graphite.bar, depth)), "the bar: \(label)")
                                XCTAssertTrue(row.hasSuffix(P.bg(TerminalFrame.Graphite.bar, depth) + "\u{1B}[K\u{1B}[0m"), "to the last column: \(label)")
                            }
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

    // MARK: 840 — the neutral theme (Graphite): two lines, right-aligned, colour only where it means something

    private func neutral(_ mode: TerminalFrame.Mode = .control, cols: Int = 100, rows: Int = 30, depth: NotRunningPanel.Depth = .truecolor,
                         oversize: String? = nil, flash: String? = nil, mouse: TerminalFrame.MouseState? = .on,
                         ended: TerminalFrame.Ended? = nil) -> [String] {
        TerminalFrame.lines(session: "docs-site", place: "@mac", mode: mode, cols: cols, rows: rows, depth: depth, key: "Ctrl-]",
                            oversize: oversize, flash: flash, theme: .neutral, mouse: mouse, ended: ended)
    }
    private let readOnly = "read-only — Ctrl-] c to take control"

    func testNeutralIsTwoLinesFromTwentyRowsOneFromTenAndNoneBelow() {
        typealias F = TerminalFrame
        for depth in [NotRunningPanel.Depth.basic, .c256, .truecolor] {
            XCTAssertEqual(F.reserved(theme: .neutral, depth: depth, rows: 40), 2)
            XCTAssertEqual(F.reserved(theme: .neutral, depth: depth, rows: 20), 2, "two lines from 20 rows")
            XCTAssertEqual(F.reserved(theme: .neutral, depth: depth, rows: 19), 1, "one line from 10 to 19")
            XCTAssertEqual(F.reserved(theme: .neutral, depth: depth, rows: 10), 1)
            XCTAssertEqual(F.reserved(theme: .neutral, depth: depth, rows: 9), 0, "no frame below 10")
            // 843: the border row is every theme's (on by default), with the same thresholds; off, every theme is one row.
            for t in F.Theme.allCases {
                XCTAssertEqual(F.reserved(theme: t, depth: depth, rows: 40), 2, "\(t)")
                XCTAssertEqual(F.reserved(theme: t, depth: depth, rows: 20), 2, "\(t)")
                XCTAssertEqual(F.reserved(theme: t, depth: depth, rows: 19), 1, "\(t)")
                XCTAssertEqual(F.reserved(theme: t, depth: depth, rows: 9), 0, "\(t)")
                XCTAssertEqual(F.reserved(theme: t, depth: depth, rows: 40, border: false), 1, "border off: \(t)")
                XCTAssertEqual(F.reserved(theme: t, depth: depth, rows: 9, border: false), 0, "border off: \(t)")
            }
        }
        XCTAssertEqual(F.reserved(theme: .neutral, depth: .none, rows: 40), 1, "colour off: every theme is plain, one row")
        XCTAssertEqual(neutral(rows: 30).count, 2)
        XCTAssertEqual(neutral(rows: 16).count, 1)
        XCTAssertEqual(neutral(rows: 9).count, 0)
        XCTAssertEqual(Style.strip(neutral(rows: 24)[0]), String(repeating: "─", count: 99), "the border line: ─, cols − 1")
        XCTAssertEqual(neutral(rows: 16)[0], neutral(rows: 24)[1], "the one line is the info row")
        // The session is told the frame's rows fewer.
        XCTAssertEqual(F.sessionSize(TermSize(cols: 100, rows: 30), reserved: 2), TermSize(cols: 100, rows: 28))
        XCTAssertEqual(F.sessionSize(TermSize(cols: 100, rows: 16), reserved: 1), TermSize(cols: 100, rows: 15))
        XCTAssertEqual(F.sessionSize(TermSize(cols: 100, rows: 9), reserved: 0), TermSize(cols: 100, rows: 9))
        XCTAssertNotNil(F.oversize(session: TermSize(cols: 100, rows: 29), terminal: TermSize(cols: 100, rows: 30), reserved: 2))
        XCTAssertNil(F.oversize(session: TermSize(cols: 100, rows: 28), terminal: TermSize(cols: 100, rows: 30), reserved: 2))
    }

    /// The filter keeps two rows: the region is the top `rows − 2`, a cursor address past it is clamped, both rows are drawn
    /// (the border line, then the info row), a resize can change the count, and every way out clears both.
    func testTheFilterReservesTwoRows() {
        var f = TerminalFrameFilter(rows: 24, reserved: 2, lines: [b("[BORDER]"), b("[INFO]")])
        XCTAssertEqual(f.reserved, 2)
        XCTAssertEqual(f.last, 22)
        XCTAssertEqual(str(f.regionBytes()), "\u{1B}[1;22r")
        XCTAssertEqual(str(f.feed(b("\u{1B}[40;1H"))), "\u{1B}[22;1H", "clamped to the program's last row")
        XCTAssertEqual(str(f.feed(b("\u{1B}[r"))), "\u{1B}[1;22r")
        XCTAssertEqual(str(f.feed(b("\u{1B}[3;30r"))), "\u{1B}[3;22r")
        XCTAssertEqual(str(f.feed(b("\u{1B}[30d"))), "\u{1B}[22d")
        XCTAssertEqual(str(f.feed(b("\u{1B}[2;2H\u{1B}[2J"))),
                       "\u{1B}[2;2H\u{1B}[2J\u{1B}[23;1H\u{1B}[0m[BORDER]\u{1B}[0m\u{1B}[K\u{1B}[24;1H\u{1B}[0m[INFO]\u{1B}[0m\u{1B}[K\u{1B}[0m\u{1B}[2;2H")
        // Setting the info row keeps the border line.
        f.line = b("[NEW]")
        XCTAssertEqual(f.lines, [b("[BORDER]"), b("[NEW]")])
        // Two lines to one (a resize under 20 rows, or another theme): the region follows.
        XCTAssertTrue(str(f.resized(rows: 16, reserved: 1)).hasPrefix("\u{1B}[1;15r"))
        XCTAssertEqual(f.reserved, 1)
        XCTAssertEqual(str(f.feed(b("\u{1B}[40;1H"))), "\u{1B}[15;1H")
        XCTAssertTrue(str(f.resized(rows: 30, reserved: 2)).hasPrefix("\u{1B}[1;28r"))
        XCTAssertEqual(str(TerminalFrameFilter.restore(rows: 30, reserved: 2)), "\u{1B}7\u{1B}[r\u{1B}[29;1H\u{1B}[2K\u{1B}[30;1H\u{1B}[2K\u{1B}8")
        XCTAssertEqual(str(TerminalFrameFilter.drawRows([b("A"), b("B")], rows: 30)),
                       "\u{1B}7\u{1B}[29;1H\u{1B}[0mA\u{1B}[0m\u{1B}[K\u{1B}[30;1H\u{1B}[0mB\u{1B}[0m\u{1B}[K\u{1B}8")
        // One row, as before.
        XCTAssertEqual(TerminalFrameFilter(rows: 24, line: line).lines, [line])
    }

    // MARK: 855 — the folder in the row; what a click hits

    func testTheFolderIsShortenedFromTheLeft() {
        XCTAssertEqual(TerminalFrame.folderForms("~/code/app"), ["~/code/app", "…/app"])
        XCTAssertEqual(TerminalFrame.folderForms("/Users/someone/work/clients/acme"), ["/Users/someone/work/clients/acme", "…/clients/acme", "…/acme"])
        XCTAssertEqual(TerminalFrame.folderForms("~"), ["~"])
        XCTAssertEqual(TerminalFrame.folderForms(nil), [])
        XCTAssertEqual(TerminalFrame.folderForms(""), [])
    }

    /// The folder goes first as the row narrows — its full form, then "…/parent/last", then "…/last", then none — and after
    /// it the steps are the ones the row takes without a folder, at every width from 40 to 200, for every theme.
    func testTheFolderIsTheFirstPieceToGo() {
        let folder = "~/work/clients/acme-site"
        func stage(_ s: String) -> Int {
            if s.contains(folder) { return 0 }
            if s.contains("…/clients/acme-site") { return 1 }
            if s.contains("…/acme-site") { return 2 }
            return 3
        }
        for theme in TerminalFrame.Theme.allCases {
            for depth in [NotRunningPanel.Depth.none, .truecolor] {
                var seen = 0
                var stages: Set<Int> = []
                for cols in stride(from: 200, through: 40, by: -1) {
                    let with = Style.strip(TerminalFrame.line(session: "docs-site", place: "@mac", mode: .control, cols: cols, depth: depth,
                                                              key: "Ctrl-]", theme: theme, mouse: .on, folder: folder))
                    let without = Style.strip(TerminalFrame.line(session: "docs-site", place: "@mac", mode: .control, cols: cols, depth: depth,
                                                                 key: "Ctrl-]", theme: theme, mouse: .on))
                    let label = "\(theme) \(depth) \(cols): \(with)"
                    XCTAssertLessThanOrEqual(with.count, cols - 1, label)
                    XCTAssertGreaterThanOrEqual(stage(with), seen, label)
                    seen = stage(with)
                    stages.insert(seen)
                    if seen == 3 { XCTAssertEqual(with, without, "with the folder gone the row is the one without it: \(label)") }
                    if seen < 3 {
                        // Everything the row says without a folder is said with it (the folder never costs another piece).
                        for word in ["docs-site", "@mac", "control", "menu", "◉"] where without.contains(word) {
                            XCTAssertTrue(with.contains(word), "\(word) kept over the folder: \(label) / \(without)")
                        }
                    }
                }
                XCTAssertEqual(stages, [0, 1, 2, 3], "\(theme) \(depth): every step is taken")
            }
        }
        // The neutral row: right-aligned, the folder after the place.
        let n = String(TerminalFrame.neutralCells(session: "claude", place: "@mac", mode: .control, cols: 100, key: "Ctrl-]", mouse: .on,
                                                  folder: "~/code/app").map(\.0))
        XCTAssertTrue(n.hasSuffix("Dozable  claude · @mac · ~/code/app  ● control  Ctrl-] menu ◉ "), n)
        // No folder: the row is as before, byte for byte.
        XCTAssertEqual(TerminalFrame.line(session: "a", place: "@mac", mode: .control, cols: 80, depth: .truecolor, key: "Ctrl-]", theme: .neutral),
                       TerminalFrame.line(session: "a", place: "@mac", mode: .control, cols: 80, depth: .truecolor, key: "Ctrl-]", theme: .neutral,
                                          folder: nil))
    }

    /// `hit` names the column's piece the way `line` drew it — for every theme and depth: the session's name, its folder,
    /// or nothing (the place, the mode, the hint, the room).
    func testAClickHitsTheNameOrTheFolderInEveryTheme() {
        let folder = "~/code/app"
        for theme in TerminalFrame.Theme.allCases {
            for depth in [NotRunningPanel.Depth.none, .basic, .truecolor] {
                for cols in [60, 80, 120] {
                    for mode in [TerminalFrame.Mode.control, .watch] {
                        let row = Style.strip(TerminalFrame.line(session: "claude", place: "@mac", mode: mode, cols: cols, depth: depth,
                                                                 key: "Ctrl-]", theme: theme, mouse: .on, folder: folder))
                        func hit(_ c: Int) -> TerminalFrame.Target? {
                            TerminalFrame.hit(session: "claude", place: "@mac", mode: mode, cols: cols, depth: depth, key: "Ctrl-]",
                                              theme: theme, mouse: .on, folder: folder, col: c)
                        }
                        let label = "\(theme) \(depth) \(cols) \(mode): \(row)"
                        let chars = Array(row)
                        guard let at = row.range(of: "claude").map({ row.distance(from: row.startIndex, to: $0.lowerBound) }) else {
                            XCTFail(label); continue
                        }
                        for c in at..<(at + 6) { XCTAssertEqual(hit(c + 1), .name, "the name at \(c + 1): \(label)") }
                        XCTAssertNotEqual(hit(at + 7 + 1), .name, "the dot after it is not the name: \(label)")
                        if let f = row.range(of: folder) ?? row.range(of: "…/app") {
                            let s0 = row.distance(from: row.startIndex, to: f.lowerBound), s1 = row.distance(from: row.startIndex, to: f.upperBound)
                            for c in s0..<s1 { XCTAssertEqual(hit(c + 1), .folder, "the folder at \(c + 1): \(label)") }
                        }
                        if let p = row.range(of: "@mac") {
                            XCTAssertNil(hit(row.distance(from: row.startIndex, to: p.lowerBound) + 1), "the place is not a target: \(label)")
                        }
                        if let m = row.range(of: "menu") ?? row.range(of: "control") {
                            XCTAssertNil(hit(row.distance(from: row.startIndex, to: m.lowerBound) + 1), label)
                        }
                        XCTAssertNil(hit(0))
                        XCTAssertNil(hit(chars.count + 5))
                    }
                }
            }
        }
    }

    func testNeutralInfoIsRightAlignedAndDropsInTheSameOrder() {
        func info(_ cols: Int, _ mode: TerminalFrame.Mode = .control, flash: String? = nil, mouse: TerminalFrame.MouseState? = .on) -> String {
            String(TerminalFrame.neutralCells(session: "docs-site", place: "@mac", mode: mode, cols: cols, key: "Ctrl-]", flash: flash, mouse: mouse).map(\.0))
        }
        let full = info(100)
        XCTAssertEqual(full.count, 99, "cols − 1")
        XCTAssertTrue(full.hasSuffix("Dozable  docs-site · @mac  ● control  Ctrl-] menu ◉ "), full)
        XCTAssertTrue(full.hasPrefix("    "), "the room is on the left")
        XCTAssertTrue(info(100, .watch).hasSuffix("Dozable  docs-site · @mac  ◌ watching — read-only  Ctrl-] c control ◉ "))
        // The steps as the row narrows: "Dozable", then the key hint, then the mouse mark, then the cut — never back.
        func stage(_ s: String) -> Int {
            if s.hasSuffix("…") { return 4 }
            if s.contains("Dozable") { return 0 }
            if s.contains("menu") { return 1 }
            if s.contains("◉") { return 2 }
            return 3
        }
        var seen = 0
        var stages: Set<Int> = []
        for cols in stride(from: 100, through: 8, by: -1) {
            let s = info(cols)
            XCTAssertEqual(s.count, cols - 1, "\(cols): \(s)")
            XCTAssertGreaterThanOrEqual(stage(s), seen, "\(cols): \(s)")
            seen = stage(s)
            stages.insert(seen)
        }
        XCTAssertEqual(stages, [0, 1, 2, 3, 4], "every step is taken")
        // The same words as every other theme at every width (only the room moves).
        for cols in [20, 36, 44, 56, 72, 100] {
            let plain = Style.strip(TerminalFrame.line(session: "docs-site", place: "@mac", mode: .control, cols: cols, depth: .none, key: "Ctrl-]"))
            let words = { (s: String) in s.split(whereSeparator: { $0 == " " || $0 == "╱" }).map(String.init) }
            XCTAssertEqual(words(info(cols, mouse: nil)), words(plain), "\(cols)")
        }
        // The warning keeps its place by the session's name until the cut.
        XCTAssertTrue(info(72, .watch, flash: readOnly).contains("docs-site · @mac  " + readOnly), info(72, .watch, flash: readOnly))
    }

    /// Colour only where it means something: the bar and line in grey, amber for an ignored key and a bigger session, the
    /// border segment above the warning in dark amber, red for a crash — at every depth.
    func testNeutralColoursAtEachDepth() {
        typealias P = NotRunningPanel
        typealias G = TerminalFrame.Graphite
        let amberish = [P.fg(G.warning, .truecolor), P.fg(G.warningLine, .truecolor), P.fg(G.crash, .truecolor)]
        // truecolor: exact greys, the bar to the last column.
        let control = neutral()
        XCTAssertTrue(control[0].contains("\u{1B}[38;2;68;68;68m─"), "the border line #444444")
        XCTAssertTrue(control[1].contains("\u{1B}[48;2;38;38;38m"), "the bar #262626")
        XCTAssertTrue(control[1].hasSuffix("\u{1B}[48;2;38;38;38m\u{1B}[K\u{1B}[0m"), "ESC[K under the bar's colour")
        XCTAssertTrue(control[1].contains(P.fg(G.who, .truecolor) + "docs-site"))
        XCTAssertTrue(control[1].contains(P.fg(G.mark, .truecolor) + "Dozable"))
        for row in control + neutral(.watch) {
            for c in amberish { XCTAssertFalse(row.contains(c), "in control and watching: grey only") }
            XCTAssertFalse(row.contains(P.fg(P.success, .truecolor)) || row.contains(P.fg(P.strong, .truecolor)), "no blue, no green")
        }
        let flash = neutral(.watch, flash: readOnly)
        XCTAssertTrue(flash[1].contains(P.fg(G.warning, .truecolor) + readOnly), "the ignored key: amber")
        XCTAssertTrue(flash[1].contains("\u{1B}[1m"), "bold")
        XCTAssertTrue(flash[0].contains("\u{1B}[38;2;130;85;16m"), "the border segment above it: #825510")
        let bigger = neutral(.watch, oversize: "200×60 session > 100×30 terminal")
        XCTAssertTrue(bigger[1].contains(P.fg(G.warning, .truecolor) + "200×60 session > 100×30 terminal"), "a bigger session: amber")
        XCTAssertTrue(bigger[0].contains(P.fg(G.warningLine, .truecolor)))
        let crashed = neutral(ended: .crashed(137))
        XCTAssertTrue(crashed[1].contains(P.fg(G.crash, .truecolor) + "■ crashed — exit 137"), "a crash: red")
        XCTAssertFalse(crashed[0].contains(P.fg(G.warningLine, .truecolor)))
        XCTAssertTrue(neutral(ended: .ended(0))[1].contains(P.fg(G.mode, .truecolor) + "■ ended — exit 0"), "ended: grey")
        // 256 colours: the grey ramp, so the bar and the line are exactly what truecolor draws.
        let c256 = neutral(depth: .c256)
        XCTAssertTrue(c256[1].contains("\u{1B}[48;5;235m"), "#262626 is 235")
        XCTAssertTrue(c256[0].contains("\u{1B}[38;5;238m─"), "#444444 is 238")
        XCTAssertTrue(c256[1].hasSuffix("\u{1B}[48;5;235m\u{1B}[K\u{1B}[0m"))
        // 16 colours: no bar; the quiet parts bright black, the warning yellow, the crash red.
        let basic = neutral(depth: .basic)
        XCTAssertFalse(basic.joined().contains("\u{1B}[4"), "no background")
        XCTAssertFalse(basic[1].contains("\u{1B}[K"), "no bar to fill")
        XCTAssertTrue(basic[0].hasPrefix("\u{1B}[0m\u{1B}[90m─"), "the line in SGR 90")
        XCTAssertTrue(basic[1].contains("\u{1B}[90mDozable"))
        XCTAssertFalse(basic.joined().contains("33m") || basic.joined().contains("31m"))
        let basicFlash = neutral(.watch, depth: .basic, flash: readOnly)
        XCTAssertTrue(basicFlash[1].contains("\u{1B}[1;33m" + readOnly))
        XCTAssertTrue(basicFlash[0].contains("\u{1B}[33m─"))
        XCTAssertTrue(neutral(depth: .basic, ended: .crashed(1))[1].contains("\u{1B}[1;31m■ crashed — exit 1"))
        // No colour at all: as today — the plain row, one line, no escape.
        let none = neutral(depth: .none)
        XCTAssertEqual(none.count, 1)
        XCTAssertFalse(none[0].contains("\u{1B}"))
        XCTAssertEqual(none[0], TerminalFrame.line(session: "docs-site", place: "@mac", mode: .control, cols: 100, depth: .none, key: "Ctrl-]", mouse: .on))
    }

    /// The border segment above the warning lights for as long as the warning shows (the same 3 s): exactly above its words,
    /// and gone with it.
    func testTheWarningBorderSegmentFollowsTheWarning() {
        XCTAssertEqual(TerminalFrame.flashSeconds, 3)
        let cells = TerminalFrame.neutralCells(session: "docs-site", place: "@mac", mode: .watch, cols: 100, key: "Ctrl-]", flash: readOnly)
        let warned = cells.indices.filter { cells[$0].1.warns }
        XCTAssertEqual(warned.count, readOnly.count)
        let border = TerminalFrame.neutralBorder(cells, cols: 100, .basic)
        // Column by column: the segment yellow, the rest bright black.
        var colours: [String] = []
        var current = ""
        var i = border.startIndex
        while i < border.endIndex {
            if border[i] == "\u{1B}", let m = border[i...].firstIndex(of: "m") { current = String(border[i...m]); i = border.index(after: m); continue }
            if border[i] == "─" { colours.append(current) }
            i = border.index(after: i)
        }
        XCTAssertEqual(colours.count, 99)
        for (c, colour) in colours.enumerated() {
            XCTAssertEqual(colour, warned.contains(c) ? "\u{1B}[33m" : "\u{1B}[90m", "column \(c)")
        }
        // The warning over (the flash cleared after 3 s): the line is grey again.
        let after = neutral(.watch, depth: .truecolor)
        XCTAssertFalse(after[0].contains(NotRunningPanel.fg(TerminalFrame.Graphite.warningLine, .truecolor)))
    }

    /// While the not-running panel shows, the frame stays and says the program ended or crashed, with its exit code — in
    /// every theme; no hint and no mouse mark (there is no program to give keys or clicks to).
    func testTheFrameStaysSayingEndedOrCrashed() {
        XCTAssertEqual(TerminalFrame.Ended(exitCode: 0), .ended(0))
        XCTAssertEqual(TerminalFrame.Ended(exitCode: 137), .crashed(137))
        XCTAssertEqual(TerminalFrame.Ended(exitCode: nil), .ended(nil))
        XCTAssertEqual(TerminalFrame.Ended.ended(0).words, "■ ended — exit 0")
        XCTAssertEqual(TerminalFrame.Ended.crashed(137).words, "■ crashed — exit 137")
        XCTAssertEqual(TerminalFrame.Ended.ended(nil).words, "■ ended")
        for theme in TerminalFrame.Theme.allCases {
            for depth in [NotRunningPanel.Depth.none, .basic, .c256, .truecolor] {
                for e in [TerminalFrame.Ended.ended(0), .crashed(137)] {
                    for mode in [TerminalFrame.Mode.control, .watch] {
                        let row = Style.strip(TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: 100, depth: depth, key: "Ctrl-]",
                                                                 oversize: "200×60 session > 100×30 terminal", theme: theme, mouse: .on, ended: e))
                        let label = "\(theme) \(depth) \(e) \(mode)"
                        XCTAssertTrue(row.contains(e.words), "\(label): \(row)")
                        XCTAssertFalse(row.contains("menu") || row.contains("c control") || row.contains("◉") || row.contains("session >"), label)
                        XCTAssertLessThanOrEqual(row.count, 99, label)
                    }
                }
            }
        }
        let red = TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .truecolor, key: "Ctrl-]", ended: .crashed(2))
        XCTAssertTrue(red.contains(NotRunningPanel.fg(NotRunningPanel.error, .truecolor, bold: true) + "■ crashed"), "plain: the crash in red")
    }

    /// The bar reaches the last column — `ESC[K` under the bar's background — for every bar theme (inverse, gradient,
    /// neutral), never for the others, never inside the chooser (`fill: false`) and never with colour off.
    func testTheBarReachesTheLastColumn() {
        typealias P = NotRunningPanel
        for depth in [P.Depth.basic, .c256, .truecolor] {
            for theme in TerminalFrame.Theme.allCases {
                for mode in [TerminalFrame.Mode.control, .watch] {
                    func row(fill: Bool = true) -> String {
                        TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: 80, depth: depth, key: "Ctrl-]", theme: theme, fill: fill)
                    }
                    let label = "\(theme) \(depth) \(mode)"
                    let bar: Bool = theme == .inverse || theme == .gradient || (theme == .neutral && depth != .basic)
                    XCTAssertEqual(row().hasSuffix("\u{1B}[K\u{1B}[0m"), bar, label)
                    if bar {
                        let k = row().range(of: "\u{1B}[K", options: .backwards)!
                        let before = row()[..<k.lowerBound]
                        XCTAssertTrue(before.hasSuffix(depth == .truecolor ? "m" : "m") && before.contains("\u{1B}[0m\u{1B}[4"), "a background set before it: \(label)")
                    }
                    XCTAssertFalse(row(fill: false).contains("\u{1B}[K"), "no fill inside the chooser: \(label)")
                    XCTAssertEqual(Style.visibleWidth(row()), Style.visibleWidth(row(fill: false)), "the fill writes no character: \(label)")
                }
            }
        }
        let inverse = TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .truecolor, key: "Ctrl-]", theme: .inverse)
        XCTAssertTrue(inverse.hasSuffix(P.bg(P.strong, .truecolor) + "\u{1B}[K\u{1B}[0m"), "inverse: its blue")
        let gradient = TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .truecolor, key: "Ctrl-]", theme: .gradient)
        XCTAssertTrue(gradient.hasSuffix(P.bg(P.bright, .truecolor) + "\u{1B}[K\u{1B}[0m"), "gradient: its last, brightest colour")
        XCTAssertFalse(TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .none, key: "Ctrl-]", theme: .neutral)
            .contains("\u{1B}"))
    }

    /// 256 colours: a grey goes to the grey ramp (232 + round((v − 8) / 10)), not the cube — unless the cube's own grey is
    /// nearer (black and white). Every other colour is the cube's, as before.
    func testGreysUseTheGreyRampOn256Colours() {
        typealias P = NotRunningPanel
        typealias G = TerminalFrame.Graphite
        func idx(_ v: Int) -> Int { P.index256(P.RGB(r: v, g: v, b: v)) }
        XCTAssertEqual(idx(0x26), 235, "#262626 — the cube made it 16, black: the bar disappeared")
        XCTAssertEqual(idx(0x44), 238, "#444444 — the cube made it 59 (#5f5f5f)")
        for (rgb, i) in [(G.bar, 235), (G.line, 238), (G.mark, 242), (G.who, 252), (G.place, 245), (G.dot, 240), (G.mode, 248), (G.key, 250), (G.hint, 244)] {
            XCTAssertEqual(P.index256(rgb), i, "\(rgb)")
            XCTAssertEqual(8 + 10 * (i - 232), rgb.r, "an exact ramp step")
        }
        XCTAssertEqual(idx(0x08), 232)
        XCTAssertEqual(idx(0xEE), 255)
        XCTAssertEqual(idx(0), 16, "black stays the cube's")
        XCTAssertEqual(idx(255), 231, "white stays the cube's")
        XCTAssertEqual(idx(0x5F), 59, "the cube's own grey, exact")
        XCTAssertEqual(P.fg(G.bar, .c256), "\u{1B}[38;5;235m")
        XCTAssertEqual(P.bg(G.bar, .c256), "\u{1B}[48;5;235m")
        // Every colour the other themes use maps as it did (the cube).
        func cube(_ c: P.RGB) -> Int {
            func q(_ v: Int) -> Int { v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40 }
            return 16 + 36 * q(c.r) + 6 * q(c.g) + q(c.b)
        }
        for c in [P.deep, P.bright, P.strong, P.frame, P.success, P.warning, P.error, P.deciding, P.muted, .white, .black, .amberHatch,
                  P.RGB.amberDark, P.RGB.amberLight] {
            XCTAssertEqual(P.index256(c), cube(c), "unchanged: \(c)")
        }
        // 16 colours: a grey is bright black (white stays bright white).
        XCTAssertEqual(P.fg(G.line, .basic), "\u{1B}[90m")
        XCTAssertEqual(P.fg(.white, .basic), "\u{1B}[97m")
    }

    // MARK: 843 — the border row for every theme; the frame drawn without flicker

    private func lines(_ t: TerminalFrame.Theme, _ mode: TerminalFrame.Mode = .control, rows: Int = 30, depth: NotRunningPanel.Depth = .truecolor,
                       flash: String? = nil, oversize: String? = nil, border: Bool = true) -> [String] {
        TerminalFrame.lines(session: "docs-site", place: "@mac", mode: mode, cols: 100, rows: rows, depth: depth, key: "Ctrl-]",
                            oversize: oversize, flash: flash, theme: t, mouse: .on, border: border)
    }

    /// Every theme gets the border row when it is on: `─` the width of the row, in the theme's own colours, quiet; the
    /// segment above a warning lit; reset after itself; the same row as the info row's width. Off: one row, every theme.
    func testEveryThemeHasTheBorderRowInItsOwnColours() {
        typealias P = NotRunningPanel
        for t in TerminalFrame.Theme.allCases {
            for depth in [P.Depth.basic, .c256, .truecolor] {
                for mode in [TerminalFrame.Mode.control, .watch] {
                    let l = lines(t, mode, depth: depth)
                    let label = "\(t) \(depth) \(mode)"
                    XCTAssertEqual(l.count, 2, label)
                    XCTAssertEqual(Style.strip(l[0]), String(repeating: "─", count: 99), label)
                    XCTAssertTrue(l[0].hasSuffix("─\u{1B}[0m"), "reset after itself: \(label)")
                    XCTAssertFalse(l[0].contains("\u{1B}[4"), "no background: a quiet line: \(label)")
                    XCTAssertEqual(l[1], TerminalFrame.line(session: "docs-site", place: "@mac", mode: mode, cols: 100, depth: depth, key: "Ctrl-]",
                                                            theme: t, mouse: .on), "the info row as before: \(label)")
                    XCTAssertEqual(lines(t, mode, depth: depth, border: false).count, 1, "off: one row: \(label)")
                    XCTAssertEqual(lines(t, mode, rows: 16, depth: depth).count, 1, "under 20 rows: one row: \(label)")
                }
            }
            XCTAssertEqual(lines(t, depth: .none).count, 1, "colour off: one row, plain: \(t)")
        }
        // The theme's own colours (truecolor).
        let quietBlue = P.fg(P.RGB.mix(P.frame, .black, 0.4), .truecolor)
        for t in [TerminalFrame.Theme.plain, .badges, .rule] { XCTAssertTrue(lines(t)[0].hasPrefix("\u{1B}[0m" + quietBlue + "─"), "\(t)") }
        XCTAssertTrue(lines(.inverse)[0].contains(P.fg(P.strong, .truecolor) + "─"), "inverse: the bar's blue")
        XCTAssertTrue(lines(.inverse, .watch)[0].contains(P.fg(P.RGB.amberDark, .truecolor) + "─"), "inverse watching: amber, like its bar")
        XCTAssertTrue(lines(.segments)[0].contains(P.fg(P.deep, .truecolor) + "─"), "segments: its deep blue")
        let g = lines(.gradient)[0]
        XCTAssertTrue(g.hasPrefix("\u{1B}[0m" + P.fg(P.deep, .truecolor)) && g.contains(P.fg(P.bright, .truecolor)), "gradient: shading like its bar")
        XCTAssertTrue(lines(.neutral)[0].contains("\u{1B}[38;2;68;68;68m─"), "neutral: as shipped (#444444)")
        // 16 colours: blue; yellow for an amber bar; bright black for neutral.
        XCTAssertTrue(lines(.plain, depth: .basic)[0].hasPrefix("\u{1B}[0m\u{1B}[34m─"))
        XCTAssertTrue(lines(.inverse, .watch, depth: .basic)[0].hasPrefix("\u{1B}[0m\u{1B}[33m─"))
        XCTAssertTrue(lines(.neutral, depth: .basic)[0].hasPrefix("\u{1B}[0m\u{1B}[90m─"))
    }

    /// The segment above a warning lights up in every theme — exactly above the warning's columns — and only then.
    func testTheWarningSegmentLightsInEveryTheme() {
        typealias P = NotRunningPanel
        func columns(_ border: String, lit: (String) -> Bool) -> [Int] {
            var out: [Int] = [], current = "", col = 0
            var i = border.startIndex
            while i < border.endIndex {
                if border[i] == "\u{1B}", let m = border[i...].firstIndex(of: "m") {
                    let sgr = String(border[i...m]); if sgr != "\u{1B}[0m" { current = sgr }
                    i = border.index(after: m); continue
                }
                if border[i] == "─" { if lit(current) { out.append(col) }; col += 1 }
                i = border.index(after: i)
            }
            return out
        }
        for t in TerminalFrame.Theme.allCases {
            let bar = t == .inverse || t == .gradient || t == .segments
            let warnSGR = P.fg(bar ? P.warning : TerminalFrame.Graphite.warningLine, .truecolor)
            let flash = lines(t, .watch, flash: readOnly)
            let info = Style.strip(flash[1])
            let start = info.distance(from: info.startIndex, to: info.range(of: readOnly)!.lowerBound)
            XCTAssertEqual(columns(flash[0]) { $0 == warnSGR }, Array(start..<(start + readOnly.count)), "\(t): above the warning only")
            XCTAssertEqual(columns(lines(t, .watch)[0]) { $0 == warnSGR }, [], "\(t): no warning, nothing lit")
            let big = "200×60 session > 100×30 terminal"
            XCTAssertFalse(columns(lines(t, .watch, oversize: big)[0]) { $0 == warnSGR }.isEmpty, "\(t): a bigger session lights it")
            // 16 colours: the segment yellow (bold over an amber bar).
            let basic = lines(t, .watch, depth: .basic, flash: readOnly)[0]
            XCTAssertTrue(basic.contains(bar ? "\u{1B}[1;33m─" : "\u{1B}[33m─"), "\(t) 16 colours")
        }
    }

    /// The frame's rows are drawn OVER the old ones and the rest of the line erased after — never erased first (an
    /// erase-then-write blinks: each redraw flickered in a real terminal). A bar row that fills itself is not erased again.
    func testTheFrameIsDrawnOverItselfNeverErasedFirst() {
        var f = TerminalFrameFilter(rows: 30, reserved: 2, lines: [b("[B]"), b("[I]")])
        _ = f.feed(b("\u{1B}[2;2H"))
        let out = str(f.markDirty())
        XCTAssertFalse(out.contains("\u{1B}[2K"), out.debugDescription)
        XCTAssertTrue(out.contains("\u{1B}[29;1H\u{1B}[0m[B]\u{1B}[0m\u{1B}[K"), out.debugDescription)
        let bar = TerminalFrame.line(session: "s", place: "@mac", mode: .control, cols: 80, depth: .truecolor, key: "Ctrl-]", theme: .neutral)
        let row = str(TerminalFrameFilter.row(30, b(bar)))
        XCTAssertTrue(row.hasSuffix("\u{1B}[K\u{1B}[0m\u{1B}[0m"), "the bar's own fill kept: no default-colour erase after it")
        XCTAssertFalse(str(TerminalFrameFilter.drawRows([b("A"), b("B")], rows: 30)).contains("\u{1B}[2K"))
        for t in TerminalFrame.Theme.allCases {
            for l in lines(t) {
                let r = str(TerminalFrameFilter.row(30, b(l)))
                XCTAssertTrue(r.hasSuffix("\u{1B}[K\u{1B}[0m\u{1B}[0m") || r.hasSuffix("\u{1B}[0m\u{1B}[K"), "\(t): the rest of the line erased after")
            }
        }
    }

    /// A SIGWINCH is acted on only when the size changed: a terminal that signals with the same size (a focus or layout
    /// change) gets no redraw, no region reset and no panel clear.
    func testASigwinchWithTheSameSizeIsNothingToDo() {
        var w = WinchSizes(TermSize(cols: 100, rows: 30))
        XCTAssertFalse(w.changed(TermSize(cols: 100, rows: 30)), "the same size: nothing")
        XCTAssertFalse(w.changed(TermSize(cols: 100, rows: 30)))
        XCTAssertTrue(w.changed(TermSize(cols: 100, rows: 29)), "a row fewer: a resize")
        XCTAssertFalse(w.changed(TermSize(cols: 100, rows: 29)))
        XCTAssertTrue(w.changed(TermSize(cols: 120, rows: 29)))
        var fresh = WinchSizes()
        XCTAssertTrue(fresh.changed(TermSize(cols: 80, rows: 24)), "the first one, with no size known, is acted on")
    }

    func testTheBorderSettingIsInTheSchema() throws {
        let d = try XCTUnwrap(DozableSettings.definition(SettingKey.terminalFrameBorder))
        XCTAssertEqual(d.defaultValue, .string("on"), "on by default: neutral as shipped")
        XCTAssertEqual(d.environment, "DOZ_TERMINAL_FRAME_BORDER")
        guard case .choice(let c) = d.type else { return XCTFail("a choice") }
        XCTAssertEqual(c, ["on", "off"])
        XCTAssertEqual(DozableSettings(text: "[ui]\nterminal_frame_border = \"off\"\n").string(SettingKey.terminalFrameBorder), "off")
        XCTAssertEqual(DozableSettings(text: nil).string(SettingKey.terminalFrameBorder), "on")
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
    // MARK: 850 — a notice as a toast on top of the frame

    private func visible(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
    }

    func testAToastIsDrawnOnTopOfTheRowAtItsRightEndWithoutDoz() {
        for theme in TerminalFrame.Theme.allCases {
            for depth in [NotRunningPanel.Depth.truecolor, .c256, .basic, .none] {
                let rows = TerminalFrame.lines(session: "proj", place: "@mac", mode: .control, cols: 80, rows: 30, depth: depth,
                                               key: "Ctrl-]", theme: theme)
                let with = TerminalFrame.withToast(rows, "@mac copied 18 chars", cols: 80, depth: depth)
                XCTAssertEqual(with.count, rows.count)
                XCTAssertTrue(with.last!.hasPrefix(rows.last!), "\(theme) \(depth): the row first, untouched — its left part stays")
                let overlay = String(with.last!.dropFirst(rows.last!.count))
                XCTAssertTrue(overlay.contains("\u{1B}[\(80 - 1 - 22 + 1)G"), "\(theme) \(depth): to the toast's column: \(overlay.debugDescription)")
                XCTAssertEqual(visible(overlay), " @mac copied 18 chars ")
                XCTAssertFalse(visible(with.last!).contains("doz:"))
                if depth != .none {
                    XCTAssertTrue(overlay.hasSuffix("\u{1B}[K\u{1B}[0m"), "\(theme) \(depth): its colour to the edge, then reset")
                }
            }
        }
    }

    func testAToastIsOrangeAgainstTheBluesInEveryTheme() {
        typealias P = NotRunningPanel
        let o = TerminalFrame.toastOverlay("x", cols: 40, depth: .truecolor)
        XCTAssertTrue(o.contains(P.bg(TerminalFrame.toastOrange, .truecolor)) && o.contains(P.fg(.white, .truecolor)))
        XCTAssertNotEqual(TerminalFrame.toastOrange, P.warning, "not the warning's amber")
        XCTAssertTrue(TerminalFrame.toastOverlay("x", cols: 40, depth: .basic).contains("\u{1B}[1;30;43m"))
    }

    func testAToastSlidesInFromTheRightAndIsCutWhenTheRowIsNarrow() {
        XCTAssertEqual(TerminalFrame.toastSpan("copied", cols: 40, shown: 3).start, 36, "its first characters against the right end")
        XCTAssertEqual(TerminalFrame.toastSpan("copied", cols: 40, shown: 3).text, " co")
        XCTAssertEqual(TerminalFrame.toastSpan("copied", cols: 40).text, " copied ")
        XCTAssertEqual(TerminalFrame.toastSpan("copied", cols: 40).start, 31)
        let narrow = TerminalFrame.toastSpan(String(repeating: "a", count: 50), cols: 20)
        XCTAssertEqual(narrow.start, 0)
        XCTAssertEqual(narrow.text.count, 19)
        XCTAssertTrue(narrow.text.hasSuffix("… "))
        XCTAssertEqual(TerminalFrame.toastOverlay("copied", cols: 40, depth: .truecolor, shown: 0), "")
    }

    func testTheTwoLineFrameLightsTheBorderAboveTheToast() {
        let rows = TerminalFrame.lines(session: "proj", place: "@mac", mode: .control, cols: 40, rows: 30, depth: .truecolor,
                                       key: "Ctrl-]", theme: .neutral)
        XCTAssertEqual(rows.count, 2)
        let with = TerminalFrame.withToast(rows, "copied", cols: 40, depth: .truecolor)
        XCTAssertTrue(with[0].hasPrefix(rows[0]))
        let seg = String(with[0].dropFirst(rows[0].count))
        XCTAssertEqual(visible(seg), String(repeating: "─", count: 8))
        XCTAssertTrue(seg.contains("\u{1B}[32G") && seg.contains(NotRunningPanel.fg(TerminalFrame.toastOrange, .truecolor)))
    }
}
