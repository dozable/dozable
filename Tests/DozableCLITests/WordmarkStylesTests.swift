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
        A.frame(at: A.start(of: style) + s, width: width, setting: "rotate")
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
            XCTAssertEqual(accents(pong, "●"), 1, "one ball")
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

        // The visitor: in before the word, looking around, gone before the word grows; back again to erase it.
        let looking = grid(.invade, 1.0)
        XCTAssertEqual(marks(looking), 0, "the visitor comes before the word")
        XCTAssertGreaterThan(accents(looking, "█"), 2, "the visitor stands in the word's place")
        XCTAssertNotEqual(grid(.invade, 0.6), grid(.invade, 1.0), "it looks around")
        XCTAssertEqual(grid(.invade, 2.81).flatMap { $0 }.filter { if case .accent = $0 { return true }; return false }.count, 0,
                       "it has left before the word grows")
        let erased = A.drawTime(.invade) + A.holdTime(.invade) + A.erase + 1.0
        XCTAssertEqual(marks(grid(.invade, erased)), 0, "the word goes first when it erases")
        XCTAssertGreaterThan(accents(grid(.invade, erased), "▄"), 0, "and the visitor comes back to look where it stood")

        // The chase: the dots first, then the chomper eating them, three ghosts ahead, the word behind it.
        XCTAssertGreaterThan(accents(grid(.chase, 0.45), "·"), 5, "the dots appear first")
        XCTAssertEqual(marks(grid(.chase, 0.45)), 0)
        let mid = grid(.chase, 1.6)
        XCTAssertEqual(accents(mid, "◐") + accents(mid, "●"), 1, "one chomper")
        XCTAssertEqual(accents(mid, "∩"), 3, "three ghosts")
        XCTAssertGreaterThan(marks(mid), 0, "the word behind it")
        XCTAssertLessThan(marks(mid), whole)
        let run = stride(from: 0.6, to: A.chaseDraw, by: 0.2).map { marks(grid(.chase, $0)) }
        XCTAssertEqual(run, run.sorted(), "revealed as it runs")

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
