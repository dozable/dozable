import Foundation
import XCTest
import DozableTUI
@testable import DozableCLI
@testable import DozableHost

/// 820 — the wordmark's pixel styles (the owner: "create 7 more animation styles … horizontal scan, slide each letter in
/// and out, slide the rows in from alternate sides of the screen, stop in the middle for some 'pong', stop a bit later for
/// some sine wave drawing; get creative. try some inverse variations").
final class WordmarkStylesTests: XCTestCase {
    typealias A = WordmarkAnimation
    let width = 79

    /// The cells of a style at `s` seconds into its cycle.
    func grid(_ style: WordmarkStyle, _ s: Double) -> [[BannerCell]] {
        let n = A.rotation.firstIndex(of: style)!
        return A.frame(at: Double(n) * A.period + s, width: width, setting: "rotate")
    }
    func marks(_ g: [[BannerCell]]) -> Int { g.flatMap { $0 }.filter { if case .mark = $0 { return true }; return false }.count }
    func blanksInWord(_ g: [[BannerCell]]) -> Int {
        (0..<3).map { r in (0..<A.markWidth).filter { A.markChar(r, $0) != " " && g[r][A.markX + $0] == .blank }.count }.reduce(0, +)
    }
    func accents(_ g: [[BannerCell]], _ ch: Character) -> Int { g.flatMap { $0 }.filter { $0 == .accent(ch) }.count }
    var whole: Int { (0..<3).map { r in (0..<A.markWidth).filter { A.markChar(r, $0) != " " }.count }.reduce(0, +) }

    func testEveryStyleKeepsTheBannersSizeAtEveryMoment() {
        for style in WordmarkStyle.allCases {
            var s = 0.0
            while s < A.period {
                let g = grid(style, s)
                XCTAssertEqual(g.count, 3)
                for r in 0..<3 { XCTAssertEqual(g[r].count, A.rowWidth(r, width: width), "\(style) at \(s), row \(r)") }
                s += 0.1
            }
        }
    }

    func testEveryStyleDrawsHoldsAndErases() {
        for style in WordmarkStyle.allCases {
            let start = grid(style, 0), held = grid(style, A.draw + 0.3), gone = grid(style, A.period - 0.05)
            if style.inverse {
                XCTAssertEqual(blanksInWord(held), whole, "\(style): the word cut out of the solid banner while it stands")
                XCTAssertEqual(blanksInWord(gone), 0, "\(style): no word cut out at rest")
            } else {
                XCTAssertEqual(marks(start), 0, "\(style): nothing drawn at the start")
                XCTAssertEqual(marks(held), whole, "\(style): the whole word stands")
                XCTAssertEqual(marks(gone), 0, "\(style): nothing at rest")
            }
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
        let pong = grid(.pong, A.draw + A.hold / 2)
        XCTAssertEqual(accents(pong, "●"), 1, "one ball")
        XCTAssertGreaterThanOrEqual(accents(pong, "▐") + accents(pong, "▌"), 2, "two paddles")
        XCTAssertEqual(marks(pong), whole, "the word stands while they play")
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
            for s in stride(from: 0.0, to: A.period, by: 0.4) {
                let i = Double(A.rotation.firstIndex(of: style)!) * A.period + s
                for depth in [NotRunningPanel.Depth.c256, .truecolor] {
                    let rows = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: depth, version: "1", animation: i)
                    for r in rows { XCTAssertLessThanOrEqual(Style.visibleWidth(r), 79, "\(style) at \(s): \(Style.strip(r))") }
                }
            }
        }
    }
}
