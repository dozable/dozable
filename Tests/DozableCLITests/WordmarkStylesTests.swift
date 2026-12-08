import Foundation
import XCTest
import DozableTUI
@testable import DozableCLI
@testable import DozableHost

/// 820 — the wordmark's pixel styles (the owner: "create 7 more animation styles … horizontal scan, slide each letter in
/// and out, slide the rows in from alternate sides of the screen, stop in the middle for some 'pong', stop a bit later for
/// some sine wave drawing; get creative. try some inverse variations"; at review the inverse ones went, and pong grew
/// longer and moved into the word's own place).
final class WordmarkStylesTests: XCTestCase {
    typealias A = WordmarkAnimation
    let width = 79

    /// The cells of a style at `s` seconds into its cycle.
    func grid(_ style: WordmarkStyle, _ s: Double) -> [[BannerCell]] {
        A.frame(at: A.start(of: style) + s, width: width, setting: "rotate", exits: false)
    }
    func marks(_ g: [[BannerCell]]) -> Int { g.flatMap { $0 }.filter { if case .mark = $0 { return true }; return false }.count }
    func accents(_ g: [[BannerCell]], _ ch: Character) -> Int { g.flatMap { $0 }.filter { $0 == .accent(ch) }.count }
    var whole: Int { (0..<3).map { r in (0..<A.markWidth).filter { A.markChar(r, $0) != " " }.count }.reduce(0, +) }

    func testEveryStyleKeepsTheBannersSizeAtEveryMoment() {
        for style in WordmarkStyle.allCases {
            var s = 0.0
            while s < A.period(of: style) {
                let g = grid(style, s)
                XCTAssertEqual(g.count, 3)
                for r in 0..<3 { XCTAssertEqual(g[r].count, A.rowWidth(r, width: width), "\(style) at \(s), row \(r)") }
                s += 0.1
            }
        }
    }

    func testEveryStyleDrawsHoldsAndErases() {
        for style in WordmarkStyle.allCases {
            let start = grid(style, 0), held = grid(style, A.drawTime(style) + 0.3), gone = grid(style, A.period(of: style) - 0.05)
            XCTAssertEqual(marks(start), 0, "\(style): nothing drawn at the start")
            XCTAssertEqual(marks(held), whole, "\(style): the whole word stands")
            XCTAssertEqual(marks(gone), 0, "\(style): nothing at rest")
            XCTAssertEqual(marks(grid(style, A.drawTime(style) + A.holdTime(style) - 0.1)), whole, "\(style): it stands again before it is erased")
        }
    }

    func testEachStylesOwnMoment() {
        XCTAssertGreaterThan(accents(grid(.scan, A.draw / 2), "▐"), 0, "the scan line")
        XCTAssertGreaterThan(marks(grid(.scan, A.draw / 2)), 0)
        XCTAssertLessThan(marks(grid(.scan, A.draw / 2)), whole, "half drawn")
        let letters = grid(.letters, A.draw * 0.3)
        XCTAssertTrue(letters.contains { row in row[A.fieldX...].contains { if case .mark = $0 { return true }; return false } },
                      "letters arrive through the right hatch")
        let rows = grid(.rows, A.draw * 0.4)
        XCTAssertNotEqual(rows[0], rows[1], "the rows come from different sides")
        XCTAssertGreaterThan(A.holdTime(.pong), A.hold * 2, "pong lasts longer")
        var differ = false
        for s in stride(from: A.draw + A.pongIn + 0.05, to: A.draw + A.pongHold - A.pongOut, by: 0.1) {
            let pong = grid(.pong, s)
            XCTAssertEqual(accents(pong, "▀") + accents(pong, "▄"), 1, "one ball, a square pixel")
            XCTAssertEqual(accents(pong, "▐"), 2, "the left paddle, two rows")
            XCTAssertEqual(accents(pong, "▌"), 2, "the right paddle, two rows")
            XCTAssertEqual(marks(pong), 0, "the word steps aside for the game")
            for row in pong {
                for (x, cell) in row.enumerated() where cell != .blank && cell != .hatch {
                    XCTAssertTrue((A.markX..<A.markX + A.markWidth).contains(x), "played in the word's own place, not across the screen")
                }
            }
            if (0..<3).map({ pong[$0][A.markX] }) != (0..<3).map({ pong[$0][A.markX + A.markWidth - 1] == .blank ? .blank : .accent("▐") }) {
                differ = true
            }
        }
        XCTAssertTrue(differ, "the paddles move on their own, not as a mirrored pair")

        // The wave of visitors: dropping in, marching left, the word drawn behind them; marching in from the left to erase.
        XCTAssertEqual(marks(grid(.invade, 0.2)), 0, "they come before the word")
        let marching = grid(.invade, 1.2)
        XCTAssertGreaterThan(accents(marching, "█"), 6, "the visitors, wide")
        let wave = stride(from: 0.0, to: A.invadeDraw, by: 0.1).map { marks(grid(.invade, $0)) }
        XCTAssertEqual(wave, wave.sorted(), "the word drawn behind them as they pass")
        XCTAssertNotEqual(grid(.invade, 1.2), grid(.invade, 1.35), "they step")
        let invErase = A.drawTime(.invade) + A.holdTime(.invade)
        let away = stride(from: invErase, to: invErase + A.invadeErase, by: 0.1).map { marks(grid(.invade, $0)) }
        XCTAssertEqual(away, away.sorted(by: >), "and erased behind them")

        // The creatures and the bulldozer stay in the word's own place.
        for style in [WordmarkStyle.invade, .beetle, .moth, .ants, .spider, .bulldoze, .pong] {
            for s in stride(from: 0.0, to: A.period(of: style), by: 0.1) {
                for row in grid(style, s) {
                    for (x, cell) in row.enumerated() {
                        if case .accent = cell { XCTAssertTrue(A.inWord(x), "\(style) at \(s): in the word's place") }
                    }
                }
            }
        }

        // The beetle: crawling along the bottom, the letters rising behind it; nibbling them away along the middle.
        XCTAssertEqual(accents(grid(.beetle, 1.0), "◖"), 1, "one beetle")
        let crawl = stride(from: 0.0, to: A.beetleTime, by: 0.1).map { marks(grid(.beetle, $0)) }
        XCTAssertEqual(crawl, crawl.sorted())
        let bErase = A.drawTime(.beetle) + A.holdTime(.beetle)
        XCTAssertLessThan(marks(grid(.beetle, bErase + 1.0)), whole, "nibbled")
        XCTAssertEqual(grid(.beetle, bErase + 1.0)[1].filter { $0 == .accent("◖") }.count, 1, "along the middle of the letters")

        // The moth: fluttering about, then landed on the top of the A a while.
        let flights = Set(stride(from: A.draw + 1.0, to: A.draw + 3.0, by: 0.1).map { s in A.mothAt(s - A.draw - 0.8).0 })
        XCTAssertGreaterThan(flights.count, 5, "it flutters about")
        let landed = grid(.moth, A.draw + 0.8 + 3.0)
        XCTAssertEqual(landed[0][A.markX + 16], .accent("ʚ"), "landed on a letter")

        // The ants: a line along the bottom row, each with its pixel, the word built column by column.
        let carrying = grid(.ants, 2.0)
        XCTAssertGreaterThan(accents(carrying, "ж") + accents(carrying, "җ"), 3, "a line of ants")
        XCTAssertGreaterThan(accents(carrying, "▪"), 3, "each with its pixel")
        let built = stride(from: 0.0, to: A.antsDraw, by: 0.1).map { marks(grid(.ants, $0)) }
        XCTAssertEqual(built, built.sorted())

        // The spider: on its thread, lowering the letters one by one and lifting them out.
        XCTAssertTrue(stride(from: 0.0, to: A.spiderTime, by: 0.05).contains { accents(grid(.spider, $0), "ѫ") == 1 && accents(grid(.spider, $0), "│") > 0 },
                      "a spider on a thread")
        let lowered = grid(.spider, 1.2)
        XCTAssertGreaterThan(marks(lowered), 0)
        XCTAssertLessThan(marks(lowered), whole, "a letter at a time")

        // The train: a steam train setting the word down behind it, puffing; a bullet train tearing it away, in big steps.
        let steaming = grid(.train, 1.6)
        XCTAssertGreaterThan(accents(steaming, "▐") + accents(steaming, "▌"), 0, "the locomotive and its cars")
        XCTAssertTrue(stride(from: 0.5, to: A.trainDraw, by: 0.1).contains { grid(.train, $0)[0].contains { if case .star = $0 { return true }; return false } },
                      "steam")
        let laid = stride(from: 0.0, to: A.trainDraw, by: 0.1).map { marks(grid(.train, $0)) }
        XCTAssertEqual(laid, laid.sorted(), "the word behind its last car")
        let tErase = A.drawTime(.train) + A.holdTime(.train)
        let torn = stride(from: tErase, to: tErase + A.bulletErase, by: 0.1).map { marks(grid(.train, $0)) }
        XCTAssertEqual(torn, torn.sorted(by: >), "torn away")
        XCTAssertGreaterThan(A.bulletLength, A.markWidth, "never all on screen at once")
        let fast = (markWidthPlus: Double(A.markWidth + A.bulletLength + A.blurLength), frames: A.bulletErase * 10)
        XCTAssertGreaterThan(fast.markWidthPlus / fast.frames, 6, "fast by big steps at 10 frames a second, not more frames")
        XCTAssertTrue(stride(from: tErase, to: tErase + A.bulletErase, by: 0.1).contains {
            grid(.train, $0).flatMap { $0 }.contains { $0 == .star("░", 0) } }, "a blur fading behind it")

        // The bulldozer: driving in from the left, a tumbling pile ahead of its blade, the word shoved off the edge.
        let dErase = A.drawTime(.bulldoze) + A.holdTime(.bulldoze)
        let shoving = grid(.bulldoze, dErase + 1.8)
        XCTAssertEqual(accents(shoving, "▐"), 3, "the blade, three rows")
        XCTAssertTrue(shoving.flatMap { $0 }.contains { if case .mark(let ch, _) = $0 { return "▓▚▒▞".contains(ch) }; return false }, "the pile")
        let shoved = stride(from: dErase, to: dErase + A.dozeErase, by: 0.1).map { marks(grid(.bulldoze, $0)) }
        XCTAssertEqual(shoved.last, 0, "the place clear")

        // The starfield: three depths streaming past, the word assembling out of them and dissolving back.
        func stars(_ g: [[BannerCell]], _ depth: Int) -> Int { g.flatMap { $0 }.filter { if case .star(_, depth) = $0 { return true }; return false }.count }
        let field = grid(.starfield, A.period(of: .starfield) - 0.3)
        XCTAssertEqual(marks(field), 0)
        XCTAssertTrue((0..<3).allSatisfy { d in stride(from: 0.0, to: A.period(of: .starfield), by: 0.5).contains { stars(grid(.starfield, $0), d) > 0 } },
                      "stars at every depth")
        XCTAssertNotEqual(grid(.starfield, 3.0), grid(.starfield, 3.1), "the field streams past while the word stands")
        XCTAssertEqual(marks(grid(.starfield, 3.0)), whole)
        let assembling = grid(.starfield, 1.2)
        XCTAssertGreaterThan(marks(assembling), 0, "assembling")
        XCTAssertLessThan(marks(assembling), whole)
        XCTAssertGreaterThan(stars(assembling, 2), 0, "pixels streaking in")
        XCTAssertLessThan(marks(grid(.starfield, A.drawTime(.starfield) + A.holdTime(.starfield) + 0.8)), whole, "dissolving back into the field")
        XCTAssertGreaterThan(accents(grid(.sine, A.draw + 2.5), "•"), 5, "a sine wave through the hatch")
        XCTAssertTrue(stride(from: 0.0, to: A.draw, by: 0.05).contains { accents(grid(.rain, $0), "·") > 0 }, "raindrops")
        XCTAssertTrue(stride(from: 0.0, to: A.draw, by: 0.05).contains { accents(grid(.typewriter, $0), "█") > 0 }, "a block cursor")
        let tw = (0..<8).map { k in marks(grid(.typewriter, A.draw * (Double(k) + 0.5) / 8)) }
        XCTAssertEqual(tw, tw.sorted(), "typed one letter after another")
    }

    func testTheStyleOfEachCycle() {
        XCTAssertEqual((0..<A.rotation.count).map { A.style(cycle: $0, setting: "rotate") }, A.rotation, "in rotation, each once")
        XCTAssertEqual(A.style(cycle: 5, setting: "pong"), .pong, "one style, always")
        XCTAssertEqual(Set((0..<200).map { A.style(cycle: $0, setting: "random") }).count, A.rotation.count, "random reaches them all")
        XCTAssertEqual(A.style(cycle: 3, setting: "random"), A.style(cycle: 3, setting: "random"), "and is the same for the same cycle")
        // The setting's choices are the styles (the schema is in another module).
        let s = DozableSettings.schema.first { $0.key == SettingKey.wordmarkAnimation }
        guard case .choice(let choices)? = s?.type else { return XCTFail("a choice") }
        XCTAssertEqual(choices, A.settingChoices)
    }

    /// The owner: the bulldozer now and then instead of a style's own erase — about one in five, never twice in a row,
    /// under rotate, random and one style alike; `bulldoze` stays a style of its own.
    func testTheBulldozerIsAnOccasionalExit() {
        for setting in ["rotate", "random", "grow", "pong", "starfield"] {
            let dozed = (0..<300).map { A.dozerExit(cycle: $0, setting: setting) }
            let share = Double(dozed.filter { $0 }.count) / 300
            XCTAssertTrue(share > 0.08 && share < 0.3, "\(setting): occasional (\(share))")
            XCTAssertFalse(zip(dozed, dozed.dropFirst()).contains { $0 && $1 }, "\(setting): never twice in a row")
            // A dozed cycle: the style's own draw and hold, then the bulldozer, then nothing.
            let n = dozed.firstIndex(of: true)!
            let style = A.style(cycle: n, setting: setting)
            let t0 = A.cycleStart(n, setting: setting), from = t0 + A.drawTime(style) + A.holdTime(style)
            XCTAssertEqual(marks(A.frame(at: from - 0.1, width: width, setting: setting)), whole, "\(setting): the word stands")
            XCTAssertTrue(stride(from: from, to: from + A.dozeErase, by: 0.1).contains {
                accents(A.frame(at: $0, width: width, setting: setting), "▐") == 3 }, "\(setting): the bulldozer comes")
            XCTAssertEqual(marks(A.frame(at: from + A.dozeErase + 0.1, width: width, setting: setting)), 0, "\(setting): the place clear")
        }
        XCTAssertFalse((0..<300).contains { A.dozerExit(cycle: $0, setting: "bulldoze") }, "its own style is its erase already")
        XCTAssertFalse((1..<300).contains { A.dozerExit(cycle: $0, setting: "rotate") && A.style(cycle: $0 - 1, setting: "rotate") == .bulldoze },
                       "never right after its own style")
    }

    func testThePanelPaintsEveryStyleWithinItsWidth() {
        let n = NotRunning(state: "ended", session: "s", program: "sh", exitCode: 0, kept: false, actions: ["restart", "keep", "detach"])
        for style in WordmarkStyle.allCases {
            for s in stride(from: 0.0, to: A.period(of: style), by: 0.4) {
                let i = A.start(of: style) + s
                for depth in [NotRunningPanel.Depth.c256, .truecolor] {
                    let rows = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: depth, version: "1", animation: i)
                    for r in rows { XCTAssertLessThanOrEqual(Style.visibleWidth(r), 79, "\(style) at \(s): \(Style.strip(r))") }
                }
            }
        }
    }
}
