import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableTUI
import DozableKit

/// 942: the Ctrl-] menu says when the session's holder, or this terminal, runs an older doz — and how to bring it up to date.
final class MenuPanelOutdatedTests: XCTestCase {
    private func entry(_ name: String, program: String = "Claude Code", holder: MacHolderRow? = nil, continues: Bool = true) -> MenuPanel.Entry {
        var e = MenuPanel.Entry(name: name, program: program, agent: "idle", folder: "~/work/" + name, fenced: false)
        e.holder = holder
        e.continues = continues
        return e
    }
    private let older = MacHolderRow(version: "0.60.87", current: "0.60.92", behind: true)

    private func model(_ list: [MenuPanel.Entry], confirm: MenuPanel.Confirm? = nil, attachBehind: String? = nil) -> MenuPanel.Model {
        var m = MenuPanel.Model(session: list[0].name, place: MenuPanel.place(sandbox: "@mac", current: list[0]),
                                listTitle: MenuPanel.listTitle(sandbox: "@mac"), sessions: list, chosen: 0, canKeep: true, confirm: confirm)
        m.attachBehind = attachBehind
        m.thisVersion = "0.60.87"
        return m
    }

    func testTheLines() {
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a", holder: older)]), command: "doz"),
                       ["↻ runs doz 0.60.87 — r restarts it on 0.60.92, the conversation continues"])
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a", program: "sh", holder: older, continues: false)]), command: "doz"),
                       ["↻ runs doz 0.60.87 — r restarts it on 0.60.92, it starts afresh"])
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a", holder: MacHolderRow(version: nil, current: "0.60.92", behind: true))]), command: "doz"),
                       ["↻ runs an older doz — r restarts it on 0.60.92, the conversation continues"])
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a", holder: MacHolderRow(version: "0.60.92", current: "0.60.92", behind: true, sameVersion: true))]), command: "doz"),
                       ["↻ runs another build of doz 0.60.92 — r restarts it on this one, the conversation continues"])
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a")], attachBehind: "0.60.92"), command: "doz"),
                       ["↻ this terminal runs doz 0.60.87; doz 0.60.92 runs now — detach (d) and attach again, or reopen the app"])
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a", holder: older), entry("b", holder: older)]), command: "doz-dev").last,
                       "all of them: doz-dev sessions restart @mac --outdated")
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a"), entry("b", holder: older)]), command: "doz"), [],
                       "one other session behind: nothing for this one")
        XCTAssertEqual(MenuPanel.behindLines(model([entry("a", holder: MacHolderRow(version: "0.60.92", current: "0.60.92", behind: false))])), [])
    }

    /// Each line fits inside the box at every width the panel draws, and the panel still fits its budget.
    func testTheLinesWrapInsideThePanelAndItFits() throws {
        let m = model([entry("a", holder: older), entry("b", holder: older), entry("c")], attachBehind: "0.60.92")
        for (cols, rows) in [(120, 40), (80, 24), (60, 20), (40, 16), (31, 14)] {
            guard let panel = MenuPanel.rows(m, cols: cols, termRows: rows, depth: .truecolor, version: "0.60.92") else { continue }
            XCTAssertLessThanOrEqual(panel.count, rows - MenuPanel.programRows, "\(cols)×\(rows)")
            for r in panel { XCTAssertLessThanOrEqual(Style.visibleWidth(r), cols - 1, "\(cols)×\(rows): \(Style.strip(r))") }
            let text = panel.map(Style.strip).joined(separator: "\n")
            XCTAssertTrue(text.contains("↻ runs doz 0.60.87"), "\(cols)×\(rows): \(text)")
        }
        let plain = try XCTUnwrap(MenuPanel.rows(m, cols: 120, termRows: 40, depth: .none, version: "0.60.92")).joined(separator: "\n")
        XCTAssertFalse(plain.contains("\u{1B}"), "colour off: no escape")
        // The amber of the mark.
        let painted = try XCTUnwrap(MenuPanel.rows(m, cols: 120, termRows: 40, depth: .truecolor, version: "0.60.92")).joined()
        XCTAssertTrue(painted.contains(NotRunningPanel.fg(NotRunningPanel.warning, .truecolor, bold: true) + "↻"), "the mark in bold amber")
    }

    /// A behind session's row in the list has ↻ after its state word; the columns still line up.
    func testTheListMarksEachBehindSession() throws {
        let m = model([entry("a", holder: older), entry("bb"), entry("ccc", holder: older)])
        let p = try XCTUnwrap(MenuPanel.rows(m, cols: 120, termRows: 40, depth: .none, version: "0.60.92"))
        let rowA = try XCTUnwrap(p.first { $0.contains("1  a ") }), rowB = try XCTUnwrap(p.first { $0.contains("2  bb") })
        XCTAssertTrue(rowA.contains("idle ↻"), rowA)
        XCTAssertFalse(rowB.contains("↻"), rowB)
        XCTAssertEqual(rowA.range(of: "~/work/")?.lowerBound.utf16Offset(in: rowA), rowB.range(of: "~/work/")?.lowerBound.utf16Offset(in: rowB),
                       "the folder column lines up")
    }

    /// The restart question says it comes back on the running doz.
    func testTheRestartQuestionSaysTheVersion() throws {
        let p = try XCTUnwrap(MenuPanel.rows(model([entry("a", holder: older)], confirm: .restart), cols: 100, termRows: 40, depth: .none, version: "0.60.92"))
        XCTAssertTrue(p.contains { $0.contains("It comes back on doz 0.60.92.") }, p.joined(separator: "\n"))
        let q = try XCTUnwrap(MenuPanel.rows(model([entry("a")], confirm: .restart), cols: 100, termRows: 40, depth: .none, version: "0.60.92"))
        XCTAssertFalse(q.contains { $0.contains("comes back on") })
    }

    /// The entry takes the row's holder (live rows only) and whether its program continues its conversation.
    func testTheEntryFromARow() {
        var r = SessionRow(SessionInfo(name: "s", command: "claude"))
        r.argv = ["claude"]
        r.holder = older
        let e = MenuPanel.Entry(r)
        XCTAssertTrue(e.behind && e.continues)
        r.ended = true
        XCTAssertFalse(MenuPanel.Entry(r).behind, "an ended session is never behind")
        var sh = SessionRow(SessionInfo(name: "t", command: "/bin/sh"))
        sh.argv = ["/bin/sh"]
        XCTAssertFalse(MenuPanel.Entry(sh).continues)
    }
}
