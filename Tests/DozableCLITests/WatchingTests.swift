import Foundation
import XCTest
import DozableTUI
@testable import DozableCLI
@testable import DozableHost

/// 819 — the not-running panel's wordmark grows from the ground and dissolves (the owner), and only while someone watches
/// ("the animation should not run if noone is watching").
final class WatchingTests: XCTestCase {
    let here = Watching.Mac(idle: 3, onConsole: true, locked: false)

    func testItAnimatesOnlyWhileSomeoneWatches() {
        XCTAssertTrue(Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: 10, mac: here))
        XCTAssertTrue(Watching.animate(motion: "auto", animatable: true, focused: nil, sinceKey: 10, mac: here), "a terminal that never reports focus")
        XCTAssertFalse(Watching.animate(motion: "reduced", animatable: true, focused: true, sinceKey: 10, mac: here), "ui.motion reduced")
        XCTAssertFalse(Watching.animate(motion: "auto", animatable: false, focused: true, sinceKey: 10, mac: here), "16 colours, colour off, or no wordmark")
        XCTAssertFalse(Watching.animate(motion: "auto", animatable: true, focused: false, sinceKey: 10, mac: here), "the terminal lost focus")
        XCTAssertFalse(Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: 10,
                                        mac: Watching.Mac(idle: 3, onConsole: true, locked: true)), "the screen is locked")
        XCTAssertFalse(Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: 10,
                                        mac: Watching.Mac(idle: 3, onConsole: false, locked: false)), "another login has the console")
        XCTAssertFalse(Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: 10,
                                        mac: Watching.Mac(idle: Watching.idleLimit + 1, onConsole: true, locked: false)), "the person is away")
        XCTAssertFalse(Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: Watching.keyLimit + 1, mac: here),
                       "no key in this terminal for a while")
        XCTAssertTrue(Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: 10, mac: Watching.Mac()),
                      "nothing known of the Mac: the terminal decides")
    }

    func testTheWordmarkGrowsFromTheGroundAndDissolves() {
        func count(_ rows: [String]) -> [Int] { rows.map { $0.filter { $0 != " " }.count } }
        let whole = count(NotRunningPanel.wordmark)
        XCTAssertEqual(count(NotRunningPanel.wordmark(at: 0)), [0, 0, 0], "it starts from the ground")
        XCTAssertEqual(NotRunningPanel.wordmark(at: NotRunningPanel.grow + 1), NotRunningPanel.wordmark, "it stands whole")
        XCTAssertEqual(count(NotRunningPanel.wordmark(at: NotRunningPanel.period - 0.1)), [0, 0, 0], "a rest with nothing")
        XCTAssertEqual(NotRunningPanel.wordmark(at: NotRunningPanel.period + NotRunningPanel.grow + 1), NotRunningPanel.wordmark, "and again")
        var t = 0.0
        while t < NotRunningPanel.period {
            let f = NotRunningPanel.wordmark(at: t)
            XCTAssertEqual(f.map(\.count), NotRunningPanel.wordmark.map(\.count), "the same width at \(t)")
            let n = count(f)
            for r in 0..<3 { XCTAssertLessThanOrEqual(n[r], whole[r]) }
            // Rising: no pixel of a column stands above one of that column still missing below it.
            if t < NotRunningPanel.grow {
                for c in 0..<f[0].count {
                    for r in 0..<2 where NotRunningPanel.stands(r, c, at: t) { XCTAssertTrue(NotRunningPanel.stands(r + 1, c, at: t), "t \(t) col \(c)") }
                }
            }
            // Sinking: the top row goes first.
            let dissolving = t > NotRunningPanel.grow + NotRunningPanel.hold && t < NotRunningPanel.grow + NotRunningPanel.hold + NotRunningPanel.dissolve
            if dissolving {
                for c in 0..<f[0].count {
                    for r in 1..<3 where !NotRunningPanel.stands(r, c, at: t) { XCTAssertFalse(NotRunningPanel.stands(r - 1, c, at: t), "t \(t) col \(c)") }
                }
            }
            t += 0.05
        }
    }

    func testThePanelDrawsTheWordmarkAtItsTime() {
        let n = NotRunning(state: "ended", session: "s", program: "sh", exitCode: 0, kept: false, actions: ["restart", "keep", "detach"])
        let still = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1")
        let start = NotRunningPanel.rows(n, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1", animation: 0)
        XCTAssertEqual(still.count, start.count, "the same layout, frame or not")
        XCTAssertTrue(Style.strip(still[1]).contains("█▀▀▄"))
        XCTAssertFalse(Style.strip(start[1]).contains("█"), "the first frame: nothing has grown yet")
        XCTAssertEqual(Style.visibleWidth(still[1]), Style.visibleWidth(start[1]))
    }

    func testTheMotionSetting() {
        let s = DozableSettings.schema.first { $0.key == SettingKey.motion }
        XCTAssertNotNil(s)
        XCTAssertEqual(s?.defaultValue, .string("auto"))
    }
}
