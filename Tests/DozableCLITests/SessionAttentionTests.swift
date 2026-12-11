import Foundation
import DozableKit
import XCTest
@testable import DozableHost

/// 859: what a session's agent needs from you — the pure mapping (`Attention.of`, every row of the probe's table), the
/// daemon keeping it on the record (debounce timers, a look, the summary, the notice) and the privacy filter.
final class SessionAttentionTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    private func st(_ state: ProgramStatus.State, kind: ProgramStatus.Kind? = nil, at s: TimeInterval = 0, app: String = "claude-code",
                    message: String? = nil) -> SessionStatus {
        SessionStatus(session: "main", state: state, app: app, kind: kind, message: message, updatedAt: at(s))
    }
    private func of(_ s: SessionStatus?, now: TimeInterval, looked: TimeInterval? = nil, watched: TimeInterval? = -100,
                    running: Bool = true) -> (value: SessionAttention?, nextChange: Date?) {
        Attention.of(status: s, now: at(now), lookedAt: looked.map(at), watchedSince: watched.map(at), running: running)
    }

    func testWorkingAndIdleAreAtOnce() {
        XCTAssertEqual(of(st(.working), now: 0).value?.state, .working)
        XCTAssertNil(of(st(.working), now: 0).nextChange)
        XCTAssertEqual(of(st(.idle), now: 0).value?.state, .idle)
    }

    func testAPermissionOrAQuestionWaitsAfterHalfASecond() {
        for k in [ProgramStatus.Kind.permission, .question] {
            let early = of(st(.blocked, kind: k), now: 0.49)
            XCTAssertEqual(early.value?.state, .working, "inside its debounce a block reads working")
            XCTAssertEqual(early.nextChange, at(0.5))
            let late = of(st(.blocked, kind: k), now: 0.5)
            XCTAssertEqual(late.value?.state, .waiting)
            XCTAssertEqual(late.value?.reason, k)
            XCTAssertEqual(late.value?.since, at(0.5))
            XCTAssertNil(late.nextChange)
        }
    }

    func testASignInWaitsAfterFourSecondsAndNeverInTheFirstFive() {
        // Long after the watcher began: 4 s.
        XCTAssertEqual(of(st(.blocked, kind: .auth, at: 100), now: 103.9).value?.state, .idle)
        XCTAssertEqual(of(st(.blocked, kind: .auth, at: 100), now: 103.9).nextChange, at(104))
        XCTAssertEqual(of(st(.blocked, kind: .auth, at: 100), now: 104).value?.state, .waiting)
        XCTAssertEqual(of(st(.blocked, kind: .auth, at: 100), now: 104).value?.reason, .auth)
        // agy's start: the block a moment after the watcher began — never within 5 s of it.
        let blip = of(st(.blocked, kind: .auth, at: 0.2), now: 4.3, watched: 0)
        XCTAssertEqual(blip.value?.state, .idle)
        XCTAssertEqual(blip.nextChange, at(5))
        XCTAssertEqual(of(st(.blocked, kind: .auth, at: 0.2), now: 5, watched: 0).value?.state, .waiting)
    }

    func testDoneIsYourTurnUntilLookedAt() {
        XCTAssertEqual(of(st(.done, at: 10), now: 20).value?.state, .yourTurn)
        XCTAssertEqual(of(st(.done, at: 10), now: 20, looked: 9).value?.state, .yourTurn, "a look before it finished does not count")
        let looked = of(st(.done, at: 10), now: 20, looked: 12).value
        XCTAssertEqual(looked?.state, .idle)
        XCTAssertEqual(looked?.since, at(12))
        XCTAssertEqual(of(st(.done, at: 10), now: 20, looked: 10).value?.state, .idle, "the same moment counts")
    }

    func testAnErrorIsYourTurnSaidAsSuch() {
        let a = of(st(.error, at: 3), now: 4).value
        XCTAssertEqual(a?.state, .yourTurn)
        XCTAssertEqual(a?.error, true)
        XCTAssertEqual(a?.words, "stopped with an error")
        XCTAssertNil(of(st(.done, at: 3), now: 4).value?.error)
    }

    func testEscAfterABlockIsIdleAndNotYourTurn() {
        // The probe: declining a block gives `idle`, which replaces the record.
        XCTAssertEqual(of(st(.idle, at: 5), now: 6).value?.state, .idle)
    }

    func testNothingReportedIsNoAttentionAndAnEndedProgramIsIdle() {
        XCTAssertNil(of(nil, now: 0).value)
        XCTAssertNil(of(nil, now: 0).nextChange)
        XCTAssertEqual(of(st(.done), now: 1, running: false).value?.state, .idle)
        XCTAssertEqual(of(st(.blocked, kind: .question), now: 9, running: false).value?.state, .idle)
    }

    func testTheKindComesFromTheKindNeverTheMessage() {
        // agy's trust prompt: blocked:permission with a message that names trust — waiting after 0.5 s like any permission.
        let a = of(st(.blocked, kind: .permission, message: "Sign in required"), now: 0.5).value
        XCTAssertEqual(a?.reason, .permission)
    }

    func testTheWords() {
        XCTAssertEqual(SessionAttention(state: .waiting, reason: .permission, since: t0).words, "waiting on you · permission")
        XCTAssertEqual(SessionAttention(state: .waiting, reason: .auth, since: t0).words, "waiting on you · sign-in")
        XCTAssertEqual(SessionAttention(state: .yourTurn, since: t0).words, "your turn")
        XCTAssertEqual(SessionAttention(state: .working, since: t0).words, "working")
        XCTAssertEqual(SessionAttention(state: .idle, reason: .question, since: t0).reason, nil, "a reason only while waiting")
        XCTAssertEqual(AgentStatusRules.attentionLine(SessionAttention(state: .waiting, reason: .question, since: t0), now: at(125)),
                       "waiting on you (question) for 2m")
        XCTAssertEqual(AgentStatusRules.attentionLine(SessionAttention(state: .yourTurn, since: t0), now: at(12)), "your turn for 12s")
    }

    // MARK: privacy (C1)

    func testADoneMessageIsDroppedForEveryProgram() {
        for app in ["claude-code", "antigravity", "pi", "grok-build"] {
            let p = ProgramStatus(state: .done, app: app, message: "SECRET-ANSWER", title: "a title")
            XCTAssertNil(SessionStatus(session: "s", p).message, app)
        }
    }

    func testAgysWorkingMessageAndTitleAreDroppedAndClaudesQuestionIsKept() {
        let agy = SessionStatus(session: "s", ProgramStatus(state: .working, app: "antigravity", message: "A made-up topic", title: "Topic"))
        XCTAssertNil(agy.message)
        XCTAssertNil(agy.title)
        let agyBlocked = SessionStatus(session: "s", ProgramStatus(state: .blocked, app: "antigravity", kind: .permission, message: "Approve Bash: curl"))
        XCTAssertEqual(agyBlocked.message, "Approve Bash: curl")
        let claude = SessionStatus(session: "s", ProgramStatus(state: .blocked, app: "claude-code", kind: .question, message: "answer: red or blue?"))
        XCTAssertEqual(claude.message, "answer: red or blue?")
        let claudeWorking = SessionStatus(session: "s", ProgramStatus(state: .working, app: "claude-code", message: "Writing x.txt", title: "Alpha"))
        XCTAssertEqual(claudeWorking.message, "Writing x.txt")
        XCTAssertEqual(claudeWorking.title, "Alpha")
        let failed = SessionStatus(session: "s", ProgramStatus(state: .error, app: "antigravity", message: "rate limited"))
        XCTAssertEqual(failed.message, "rate limited")
    }

    func testSameReportIgnoresTheAttention() {
        var a = st(.done, at: 1), b = st(.done, at: 1)
        a.attention = SessionAttention(state: .yourTurn, since: t0)
        b.attention = SessionAttention(state: .idle, since: t0)
        XCTAssertTrue(a.sameReport(as: b))
    }

    // MARK: the daemon

    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("doz-attention-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testTheDaemonKeepsItOnTheRecordAndALookEndsYourTurn() async throws {
        let core = HostCore(store: DozableStore(root: root), readOnly: true, version: "t")
        await core.setStatus("box", session: "main", SessionStatus(session: "main", state: .done, app: "claude-code", updatedAt: Date()))
        var kept = await core.statuses["box"]?["main"]
        XCTAssertEqual(kept?.attention?.state, .yourTurn)
        var sum = await core.attentionSummary()
        XCTAssertEqual(sum.yourTurn, 1)
        XCTAssertEqual(sum.yourTurnSessions, ["box/main"])
        await core.sessionLooked("box", session: "main", at: Date().addingTimeInterval(1))
        kept = await core.statuses["box"]?["main"]
        XCTAssertEqual(kept?.attention?.state, .idle)
        sum = await core.attentionSummary()
        XCTAssertEqual(sum.yourTurn, 0)
    }

    func testADebounceRunsOutByItselfAndTellsOnce() async throws {
        let core = HostCore(store: DozableStore(root: root), readOnly: true, version: "t")
        let events = core.subscribe()
        await core.setStatus("box", session: "main", SessionStatus(session: "main", state: .blocked, app: "claude-code", kind: .question,
                                                                   updatedAt: Date()))
        let first = await core.statuses["box"]?["main"]?.attention
        XCTAssertEqual(first?.state, .working, "inside its half second")
        let deadline = Date().addingTimeInterval(3)
        var waited: SessionAttention?
        while Date() < deadline {
            if let a = await core.statuses["box"]?["main"]?.attention, a.state == .waiting { waited = a; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(waited?.state, .waiting)
        XCTAssertEqual(waited?.reason, .question)
        // Two events: the report, then the debounce running out — each carrying the same report.
        var seen: [SessionAttention.State?] = []
        for await e in events where e.kind == .sessionStatus {
            seen.append(e.sessionStatus?.attention?.state)
            if seen.count == 2 { break }
        }
        XCTAssertEqual(seen, [.working, .waiting])
        let notice = await core.attentionNotice("other", session: "x")
        XCTAssertEqual(notice.others, 1)
        XCTAssertEqual(notice.firstOther, "box/main")
        let mine = await core.attentionNotice("box", session: "main")
        XCTAssertEqual(mine.here?.state, .waiting)
        XCTAssertEqual(mine.others, 0)
    }

    func testTheNoticeRoundTripsAndCarriesNoText() throws {
        let n = AttentionNotice(here: SessionAttention(state: .waiting, reason: .permission, since: t0), others: 2, firstOther: "box/main")
        let frame = ClientWire.attentionNotice(n)
        var bytes = [UInt8](frame)
        let notices = ClientWire.takeNotices(&bytes)
        XCTAssertTrue(bytes.isEmpty)
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(ClientWire.attention(notices[0]), n)
        XCTAssertNil(ClientWire.attention(BridgeNotice("open", "x")))
    }

    func testTheSummaryForAnotherComputerLeavesThisMacOut() {
        let s = AttentionSummary(waiting: [.init(place: "@mac", session: "a", reason: .question, since: t0),
                                           .init(place: "box", session: "b", reason: nil, since: t0)],
                                 yourTurn: 2, yourTurnSessions: ["@mac/c", "box/d"])
        let remote = s.only { $0 != "@mac" }
        XCTAssertEqual(remote.waiting.map(\.session), ["b"])
        XCTAssertEqual(remote.yourTurn, 1)
        XCTAssertEqual(remote.yourTurnSessions, ["box/d"])
    }

    func testFocusInIsALookThoughItIsAReply() {
        XCTAssertTrue(TerminalReplies.only(Data("\u{1B}[I".utf8)))
        XCTAssertTrue(TerminalReplies.hasFocusIn(Data("\u{1B}[I".utf8)))
        XCTAssertFalse(TerminalReplies.hasFocusIn(Data("\u{1B}[O".utf8)))
    }
}

/// 859: the four settings — in the closed schema, their defaults (the title on; the bell, the notification and the
/// dashboard's desktop notification off), their env vars, and `ui.motion` saying it stops the frame's blink.
final class AttentionSettingsTests: XCTestCase {
    func testTheFourKeysAndTheirDefaults() {
        let s = DozableSettings(text: nil)
        XCTAssertEqual(s.string(SettingKey.attentionTitle), "on")
        XCTAssertEqual(s.string(SettingKey.attentionBell), "off")
        XCTAssertEqual(s.string(SettingKey.attentionNotify), "off")
        XCTAssertFalse(s.bool(SettingKey.desktopNotifications))
        XCTAssertEqual(DozableSettings.definition(SettingKey.attentionTitle)?.environment, "DOZ_ATTENTION_TITLE")
        XCTAssertEqual(DozableSettings.definition(SettingKey.attentionBell)?.environment, "DOZ_ATTENTION_BELL")
        XCTAssertEqual(DozableSettings.definition(SettingKey.attentionNotify)?.environment, "DOZ_ATTENTION_NOTIFY")
        XCTAssertTrue(DozableSettings.definition(SettingKey.motion)?.summary.contains("blink") == true)
        let on = DozableSettings(text: "[ui]\nattention_bell = \"on\"\nattention_title = \"off\"\n")
        XCTAssertEqual(on.string(SettingKey.attentionBell), "on")
        XCTAssertEqual(on.string(SettingKey.attentionTitle), "off")
        let env = DozableSettings(text: nil, environment: ["DOZ_ATTENTION_NOTIFY": "on"])
        XCTAssertEqual(env.string(SettingKey.attentionNotify), "on")
    }
}
