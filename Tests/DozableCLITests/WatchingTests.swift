import Foundation
import XCTest
import DozableTUI
import DozableKit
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
        XCTAssertTrue(Watching.animate(motion: "always", animatable: true, focused: false, sinceKey: 9999,
                                       mac: Watching.Mac(idle: 9999, onConsole: false, locked: true)), "ui.motion always: whoever watches")
        XCTAssertFalse(Watching.animate(motion: "always", animatable: false, focused: true, sinceKey: 0, mac: here), "…but never where it cannot")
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

    /// 820 (the owner): while a restart counts down, no wordmark animation — the bar is the only thing that moves. An
    /// animation mid-cycle stops at once with the word whole, and starts again only once the countdown ended or was cancelled.
    func testNoWordmarkFramesWhileACountdownRuns() {
        XCTAssertFalse(Watching.animate(motion: "always", animatable: true, focused: true, sinceKey: 0, mac: here, countingDown: true),
                       "not even with ui.motion always")
        // Ten ticks a second: animating, then a countdown of 3 s from tick 20, cancelled at tick 50.
        var animating = false, frames: [Int] = [], stills: [Int] = []
        for i in 0..<80 {
            let counting = (20..<50).contains(i)
            let on = Watching.animate(motion: "auto", animatable: true, focused: true, sinceKey: 1, mac: here, countingDown: counting)
            switch Watching.tick(animating: animating, animate: on) {
            case .start, .frame: animating = true; frames.append(i)
            case .still: animating = false; stills.append(i)
            case .none: break
            }
        }
        XCTAssertEqual(stills, [20], "stopped at once when the countdown starts — one still frame, the word whole")
        XCTAssertTrue(frames.allSatisfy { !(20..<50).contains($0) }, "no wordmark frame while it counts down")
        XCTAssertEqual(frames.first(where: { $0 >= 20 }), 50, "and it starts again when the countdown ends")

        // The panel itself draws the word whole while a restart is due, whatever the animation's time.
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let due = NotRunning(state: "restarting", session: "s", program: "sh", exitCode: 1, kept: true, dueAt: now.addingTimeInterval(5),
                             actions: ["restart", "keep", "detach"])
        for t in stride(from: 0.0, to: 30, by: 0.7) {
            XCTAssertEqual(NotRunningPanel.rows(due, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1",
                                                countdownFrom: now.addingTimeInterval(-2), animation: t, now: now),
                           NotRunningPanel.rows(due, note: nil, cols: 80, termRows: 30, depth: .truecolor, version: "1",
                                                countdownFrom: now.addingTimeInterval(-2), animation: nil, now: now),
                           "the still word at \(t)")
        }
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

    /// The owner's screenshot: a refusal cut at the frame lost what to do ("…open in another Claude (process 92196):…").
    /// The note wraps inside the frame; the holder is named findably; `f` restarts it fresh.
    func testARefusalIsWhollyShownWithItsWayOut() {
        let n = NotRunning(state: "ended", session: "deckosaurus", program: "Claude Code", exitCode: 0, kept: false,
                           actions: ["restart", "keep", "detach"])
        let note = "restart refused: deckosaurus's conversation d2bde4b9-3086-451d-a5f7-7a607c091d88 is open in another Claude (claude -r — process 92196, on ttys042, in ~/Developer/deck-factory-DFK): not restarted into it, so two Claudes don't write one conversation — end that one first, or doz sessions restart @mac deckosaurus --fresh"
        let rows = NotRunningPanel.rows(n, note: note, cols: 100, termRows: 40, depth: .none, version: "1", offerFresh: true).map { Style.strip($0) }
        let text = rows.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "│ ")) }.joined(separator: " ")
        XCTAssertTrue(text.contains("--fresh"), "\(rows)")
        XCTAssertTrue(rows.contains { $0.contains("f  start fresh") }, "f is a key of its own while it applies: \(rows)")
        XCTAssertFalse(rows.contains { $0.contains("…") }, "nothing cut")
        for r in rows { XCTAssertLessThanOrEqual(r.count, 99) }
        let fresh = PanelStep.request(.fresh, sandbox: "@mac", session: "s", size: TermSize(cols: 80, rows: 24))
        XCTAssertEqual(fresh.op, .sessionRestart)
        XCTAssertEqual(fresh.fresh, true)
        let me = HostCore.processWords(Int(getpid()))
        XCTAssertTrue(me.contains("process \(getpid())"), me)
    }
}
