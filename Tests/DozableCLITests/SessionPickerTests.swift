import XCTest
import DozableHost
import DozableKit
import DozableTUI
@testable import DozableCLI

/// 879: the session picker's pure parts — its rows in the Ctrl-] menu's order (872), the filter, the keys, `--waiting`'s
/// choice, the screen and the list a script reads. No terminal, no daemon, no store.
final class SessionPickerTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func row(_ name: String, _ state: SessionAttention.State? = nil, at: Double = 0, ended: Bool = false, saved: Bool = false,
             gone: Bool = false, folder: String? = nil) -> SessionRow {
        var r = SessionRow(SessionInfo(name: name, pid: ended ? nil : 100, command: "claude", exitCode: ended ? 0 : nil))
        if let state {
            var st = SessionStatus(session: name, state: .idle)
            st.attention = SessionAttention(state: state, since: t0.addingTimeInterval(at))
            r.status = st
        }
        if saved { r.saved = true }
        if gone { r.gone = true }
        r.folder = folder
        return r
    }

    func names(_ rows: [SessionPicker.Row]) -> [String] { rows.map { "\($0.place)/\($0.name)" } }

    /// The 872 order across every place: waiting (longest first), then your turn, then the rest — the menu's own `ordered`.
    func testRowsAreInTheMenusOrderAcrossPlaces() {
        let rows = SessionPicker.rows([
            ("@mac", [row("shell"), row("late", .waiting, at: 50), row("done", .yourTurn, at: 10)]),
            ("lab", [row("claude", .working), row("first", .waiting, at: 5)]),
        ])
        XCTAssertEqual(names(rows), ["lab/first", "@mac/late", "@mac/done", "@mac/shell", "lab/claude"])
        // The same order MenuPanel gives the entries alone.
        XCTAssertEqual(rows.map(\.entry), MenuPanel.ordered(rows.map(\.entry), here: ""))
    }

    func testEndedAndGoneSessionsAreLeftOutAndSavedOnesKept() {
        let rows = SessionPicker.rows([("@mac", [row("old", ended: true), row("lost", gone: true), row("live")]),
                                       ("pi", [row("claude", saved: true)])])
        XCTAssertEqual(names(rows), ["@mac/live", "pi/claude"])
        XCTAssertTrue(rows[1].saved)
        XCTAssertEqual(SessionPicker.stateWords(rows[1], now: t0), "running · asleep")
    }

    func testFilterByNameAnyCaseKeepsTheOrder() {
        let rows = SessionPicker.rows([("@mac", [row("api-claude"), row("web", .waiting), row("API-shell")])])
        XCTAssertEqual(SessionPicker.filtered(rows, "api").map(\.name), ["api-claude", "API-shell"])
        XCTAssertEqual(SessionPicker.filtered(rows, "").count, 3)
        XCTAssertEqual(SessionPicker.filtered(rows, "  ").count, 3)
        XCTAssertTrue(SessionPicker.filtered(rows, "zzz").isEmpty)
        // A place's name is not a session's name.
        XCTAssertTrue(SessionPicker.filtered(rows, "@mac").isEmpty)
    }

    /// `--waiting`: the one that has waited longest; none waiting: nil (the command says so and exits 2).
    func testWaitingPicksTheLongestWaitAndNoneIsNil() {
        let rows = SessionPicker.rows([("@mac", [row("a", .yourTurn, at: 0), row("b", .waiting, at: 30)]),
                                       ("lab", [row("c", .waiting, at: 20)])])
        XCTAssertEqual(SessionPicker.firstWaiting(rows).map { "\($0.place)/\($0.name)" }, "lab/c")
        XCTAssertNil(SessionPicker.firstWaiting(SessionPicker.rows([("@mac", [row("a", .yourTurn), row("b", .working), row("c")])])))
        XCTAssertNil(SessionPicker.firstWaiting([]))
    }

    func testKeysMoveFilterAttachAndLeave() {
        var s = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("alpha"), row("beta"), row("jobs")])]))
        XCTAssertEqual(SessionPicker.handle(.down, &s), .stay)
        XCTAssertEqual(s.current?.name, "beta")
        _ = SessionPicker.handle(.down, &s); _ = SessionPicker.handle(.down, &s)
        XCTAssertEqual(s.current?.name, "jobs", "↓ stops at the last row")
        _ = SessionPicker.handle(.home, &s)
        XCTAssertEqual(s.current?.name, "alpha")
        _ = SessionPicker.handle(.up, &s)
        XCTAssertEqual(s.chosen, 0, "↑ stops at the first row")
        // Letters filter — j and k too (a name may have them) — and the first match is chosen.
        _ = SessionPicker.handle(SessionPicker.input(.char("j")), &s)
        XCTAssertEqual(s.filter, "j")
        XCTAssertEqual(s.visible.map(\.name), ["jobs"])
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .attach(s.visible[0]))
        _ = SessionPicker.handle(SessionPicker.input(.backspace), &s)
        XCTAssertEqual(s.filter, "")
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.backspace), &s), .stay, "nothing to erase")
        _ = SessionPicker.handle(.char("x"), &s); _ = SessionPicker.handle(.char("y"), &s)
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .stay, "no row matches: Enter does nothing")
        _ = SessionPicker.handle(SessionPicker.input(.clearLine), &s)
        XCTAssertEqual(s.filter, "")
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.escape), &s), .leave)
        XCTAssertEqual(SessionPicker.handle(SessionPicker.input(.interrupt), &s), .leave)
        XCTAssertEqual(SessionPicker.input(.up), .up)
        XCTAssertEqual(SessionPicker.input(.tab), .other)
    }

    /// A refresh keeps the chosen session chosen when it moved; gone, the index stays in the list.
    func testRefreshKeepsTheChosenSession() {
        var s = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("a"), row("b"), row("c")])]))
        s.chosen = 1
        s.replace(SessionPicker.rows([("@mac", [row("c"), row("a", .waiting), row("b")])]))
        XCTAssertEqual(s.current?.name, "b")
        s.replace(SessionPicker.rows([("@mac", [row("a")])]))
        XCTAssertEqual(s.current?.name, "a")
        s.replace([])
        XCTAssertNil(s.current)
        XCTAssertEqual(SessionPicker.handle(.enter, &s), .stay)
    }

    func testWaitedWords() {
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(12)), "12 s")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(4 * 60 + 59)), "4 min")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(2 * 3600 + 5)), "2 h")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(3 * 86_400)), "3 d")
        XCTAssertEqual(SessionPicker.waited(t0, now: t0.addingTimeInterval(-5)), "0 s")
    }

    func testScreenShowsPlaceStateAndWaitAndFitsTheTerminal() {
        let s = SessionPicker.State(all: SessionPicker.rows([("@mac", [row("shell", folder: "~/app")]),
                                                             ("lab", [row("claude", .waiting, at: 0)])]))
        let lines = SessionPicker.screen(s, cols: 100, rows: 20, now: t0.addingTimeInterval(240))
        let text = lines.joined(separator: "\n")
        XCTAssertTrue(lines[0].contains("1 waiting on you"))
        let first = try? XCTUnwrap(lines.first { $0.contains("claude") })
        XCTAssertTrue(first?.hasPrefix(" ▸ claude") == true, "the waiting one is first and chosen")
        XCTAssertTrue(first?.contains("lab") == true)
        XCTAssertTrue(first?.contains("waiting on you · 4 min") == true)
        XCTAssertTrue(text.contains("@mac"))
        XCTAssertTrue(text.contains("~/app"))
        XCTAssertTrue(lines.last?.contains("enter attach") == true)
        XCTAssertFalse(text.contains("\u{1B}"), "no colour: no escape")
        XCTAssertLessThanOrEqual(lines.count, 20)
        XCTAssertTrue(lines.allSatisfy { $0.count <= 99 })
        // A short terminal: the chosen row stays on screen, the rest counted.
        let many = SessionPicker.rows([("@mac", (0..<30).map { row("s\($0)") })])
        var st = SessionPicker.State(all: many)
        st.chosen = 25
        let small = SessionPicker.screen(st, cols: 60, rows: 12, now: t0)
        XCTAssertLessThanOrEqual(small.count, 12)
        XCTAssertTrue(small.contains { $0.hasPrefix(" ▸ s25") })
        XCTAssertTrue(small.contains { $0.contains("more: ↑↓") })
        // Filtered to nothing, and no sessions at all.
        var f = SessionPicker.State(all: many); f.filter = "zz"
        XCTAssertTrue(SessionPicker.screen(f, cols: 80, rows: 12, now: t0).joined().contains("no session's name has \"zz\""))
        XCTAssertTrue(SessionPicker.screen(SessionPicker.State(all: []), cols: 80, rows: 12, now: t0).joined().contains("no sessions"))
    }

    func testTheWordmarkHeaderOnlyWithRoomAndWhenAsked() {
        let many = SessionPicker.rows([("@mac", (0..<30).map { row("s\($0)", $0 == 0 ? .waiting : nil) })])
        var st = SessionPicker.State(all: many)
        st.chosen = 29
        let mark = NotRunningPanel.wordmark[1]
        let big = SessionPicker.screen(st, cols: 80, rows: 24, now: t0, wordmark: true, version: "9.9.9")
        let text = big.joined(separator: "\n")
        XCTAssertTrue(text.contains(mark), "the wordmark, as the Ctrl-] menu draws it")
        XCTAssertTrue(text.contains("Dozable™") && text.contains("v9.9.9"))
        XCTAssertTrue(text.contains("╱"), "the hatch fields")
        XCTAssertTrue(big.contains { $0.hasPrefix(" Sessions") && $0.contains("1 waiting on you") }, "the title under it")
        XCTAssertLessThanOrEqual(big.count, 24)
        XCTAssertTrue(big.allSatisfy { $0.count <= 79 })
        XCTAssertTrue(big.contains { $0.hasPrefix(" ▸ s29") }, "the chosen row still on screen")
        XCTAssertTrue(big.last?.contains("enter attach") == true)
        // Off, or a terminal too small for it: the one-line title.
        for lines in [SessionPicker.screen(st, cols: 80, rows: 24, now: t0, wordmark: false, version: "9.9.9"),
                      SessionPicker.screen(st, cols: 47, rows: 24, now: t0, wordmark: true),
                      SessionPicker.screen(st, cols: 80, rows: 17, now: t0, wordmark: true)] {
            XCTAssertFalse(lines.joined().contains(mark))
            XCTAssertTrue(lines[0].hasPrefix(" Dozable · sessions"))
        }
    }

    func testPlainListAndJSONListing() throws {
        let rows = SessionPicker.rows([("@mac", [row("shell")]), ("lab", [row("claude", .waiting, at: 0)])])
        let plain = SessionPicker.plain(rows, now: t0.addingTimeInterval(60))
        let lines = plain.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines[0].hasPrefix("PLACE"))
        XCTAssertTrue(lines[1].hasPrefix("lab") && lines[1].contains("claude") && lines[1].contains("waiting on you · 1 min"))
        XCTAssertTrue(lines[2].hasPrefix("@mac"))
        XCTAssertEqual(SessionPicker.plain([], now: t0), "")

        let l = SessionPicker.listing(rows)
        XCTAssertEqual(l.sessions.map(\.session), ["claude", "shell"])
        XCTAssertEqual(l.sessions[0].place, "lab")
        XCTAssertEqual(l.sessions[0].state, "waiting")
        XCTAssertEqual(l.sessions[0].words, "waiting on you")
        XCTAssertEqual(l.sessions[0].since, t0)
        XCTAssertNil(l.sessions[1].state)
        let data = try HostWire.encoder.encode(l)
        XCTAssertEqual(try HostWire.decoder.decode(SessionPicker.Listing.self, from: data), l)
    }

    /// `doz attach` takes no name now; `doz a` is the same command; `-w` / `--waiting` the direct jump.
    func testBareAttachTheShortFormAndWaiting() throws {
        let bare = try XCTUnwrap(DozableCommand.parseAsRoot(["attach"]) as? Attach)
        XCTAssertNil(bare.name)
        XCTAssertFalse(bare.waiting)
        let short = try XCTUnwrap(DozableCommand.parseAsRoot(["a", "-w"]) as? Attach)
        XCTAssertNil(short.name)
        XCTAssertTrue(short.waiting)
        XCTAssertTrue(try XCTUnwrap(DozableCommand.parseAsRoot(["attach", "--waiting"]) as? Attach).waiting)
        let named = try XCTUnwrap(DozableCommand.parseAsRoot(["a", "--", "@mac", "-odd"]) as? Attach)
        XCTAssertEqual(named.name, "@mac")
        XCTAssertEqual(named.session, "-odd", "after --, a session name is never an option (the menu's terminal passes it so)")
    }

    func testTheEmptyOfferStartsAHoldOrLeaves() {
        XCTAssertEqual(SessionPicker.startChoice(.char("h")), ["hold"])
        XCTAssertEqual(SessionPicker.startChoice(.char("c")), ["hold", "claude"])
        XCTAssertNil(SessionPicker.startChoice(.escape))
        XCTAssertNil(SessionPicker.startChoice(.char("x")))
    }
}
