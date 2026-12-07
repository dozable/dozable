import XCTest
@testable import DozableHost
import DozableKit

/// 790c: what a Claude Code agent's screen says (`Tests/Fixtures/claude-screens/`, Claude Code 2.1.332), read from its
/// bottom 15 rows; the Remote Control nudge's decision table; the effective permission mode (F6).
final class ClaudeScreenSignalsTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/claude-screens")
    func screen(_ name: String) throws -> ClaudeScreenSignals.Read {
        ClaudeScreenSignals.read(try String(contentsOf: Self.fixtures.appendingPathComponent(name + ".txt"), encoding: .utf8))
    }

    static func grid(_ name: String) throws -> ScreenGrid {
        try JSONDecoder().decode(ScreenGrid.self, from: Data(contentsOf: fixtures.appendingPathComponent(name + ".grid.json")))
    }

    /// 791 (S-F1): after a reply Claude Code offers the next command in its empty box, drawn dim (the cursor, inverse, on
    /// its first letter). Read from the cells, that box is empty — the agent is idle; the same words in normal intensity
    /// are a typed draft. The text alone cannot tell them apart (it stays "unsent"), and cells of another moment's screen
    /// are not read.
    func testAPromptSuggestionInDimTextIsIdleAndATypedDraftIsNot() throws {
        let text = try String(contentsOf: Self.fixtures.appendingPathComponent("suggestion-dim.txt"), encoding: .utf8)
        XCTAssertFalse(ClaudeScreenSignals.read(text).idle, "the text alone: unsent input")
        let dim = ClaudeScreenSignals.read(text, grid: try Self.grid("suggestion-dim"))
        XCTAssertTrue(dim.promptFound && dim.promptEmpty && dim.idle, "a dim suggestion is an empty box")
        XCTAssertTrue(ClaudeScreenSignals.read(text, grid: try Self.grid("suggestion-grey")).idle, "in the placeholder's grey, too")
        let typed = ClaudeScreenSignals.read(text, grid: try Self.grid("draft-typed"))
        XCTAssertTrue(typed.promptFound && !typed.promptEmpty && !typed.idle, "the same words typed: unsent input")
        // A grid of another moment (its prompt row says something else): the text's rule.
        var other = try Self.grid("suggestion-dim")
        other.lines[3] = [ScreenGrid.Run(col: 0, text: "❯ ", cells: 2), ScreenGrid.Run(col: 2, text: "ls", flags: 8, cells: 2)]
        XCTAssertFalse(ClaudeScreenSignals.read(text, grid: other).idle)
        // A typed draft with a dim completion after it: still unsent.
        var ghost = try Self.grid("draft-typed")
        ghost.lines[3] = [ScreenGrid.Run(col: 0, text: "❯ ", cells: 2), ScreenGrid.Run(col: 2, text: "echo", cells: 4),
                          ScreenGrid.Run(col: 6, text: #" "$(date +%H:%M) v2" >> notes.txt"#, flags: 8, cells: 33)]
        XCTAssertFalse(ClaudeScreenSignals.read(text, grid: ghost).idle)
        // Not a grey: a coloured run, the default colour, a near-white or a near-black.
        for fg in ["#5f87ff", "#e0e0e0", "#202020"] {
            XCTAssertFalse(ClaudeScreenSignals.isSuggestion(ScreenGrid.Run(col: 0, text: "x", fg: fg, cells: 1)), fg)
        }
        XCTAssertFalse(ClaudeScreenSignals.isSuggestion(ScreenGrid.Run(col: 0, text: "x", cells: 1)))
        XCTAssertTrue(ClaudeScreenSignals.isSuggestion(ScreenGrid.Run(col: 0, text: "x", fg: "#808080", cells: 1)))
    }

    /// 816 (791.B14): the prompt box's input says which it holds — a manager reading the screen mistook Claude's dimmed
    /// suggestion for a draft, and a restart must keep a draft and drop a suggestion.
    func testThePromptBoxsInputTellsASuggestionFromADraft() throws {
        let text = try String(contentsOf: Self.fixtures.appendingPathComponent("suggestion-dim.txt"), encoding: .utf8)
        let dim = try XCTUnwrap(ClaudeScreenSignals.read(text, grid: try Self.grid("suggestion-dim")).input)
        XCTAssertTrue(dim.suggested)
        XCTAssertFalse(dim.text.isEmpty, "the suggestion's words are given, marked as such")
        let typed = try XCTUnwrap(ClaudeScreenSignals.read(text, grid: try Self.grid("draft-typed")).input)
        XCTAssertFalse(typed.suggested)
        XCTAssertEqual(ClaudeScreenSignals.collapse(typed.text), ClaudeScreenSignals.collapse(dim.text), "the same words, typed")
        var ghost = try Self.grid("draft-typed")
        ghost.lines[3] = [ScreenGrid.Run(col: 0, text: "❯ ", cells: 2), ScreenGrid.Run(col: 2, text: "echo", cells: 4),
                          ScreenGrid.Run(col: 6, text: #" "$(date +%H:%M) v2" >> notes.txt"#, flags: 8, cells: 33)]
        XCTAssertEqual(ClaudeScreenSignals.read(text, grid: ghost).input, PromptInput(text: "echo", suggested: false),
                       "a draft with a dim completion after it: only what was typed")
        XCTAssertEqual(try screen("idle-bypass").input, PromptInput(text: "", suggested: false), "an empty box")
    }

    func testIdleIsTheScreenAlone() throws {
        for name in ["idle-bypass", "idle-placeholder", "done-idle"] {
            let r = try screen(name)
            XCTAssertTrue(r.idle, name)
            XCTAssertFalse(r.working, name)
        }
        XCTAssertFalse(try screen("unsent-input").idle, "text in the prompt box is unsent input")
        let w = try screen("working")
        XCTAssertTrue(w.working)
        XCTAssertFalse(w.idle, "a spinner is a turn under way, however long")
        XCTAssertFalse(try screen("trust").idle, "a question is not idle")
        // A rule wider than the terminal wraps (seen live): the row above the prompt is a lone "─".
        let wrapped = "⏺ done\n\n" + String(repeating: "─", count: 80) + "\n─\n❯ \n" + String(repeating: "─", count: 80) + "\n  footer\n"
        XCTAssertTrue(ClaudeScreenSignals.read(wrapped).idle)
    }

    /// F9: Claude's bypass question at its start — a question (never idle), never account trouble, never answered.
    func testTheBypassQuestion() throws {
        let r = try screen("bypass-question")
        XCTAssertTrue(r.bypassQuestion)
        XCTAssertEqual(r.question, "Claude asks you to accept bypass permissions")
        XCTAssertFalse(r.idle)
        XCTAssertNil(r.accountTrouble)
        XCTAssertNil(try screen("idle-bypass").question, "the footer alone asks nothing")
        var rc = r; rc.rcDropped = true
        XCTAssertEqual(RemoteControlNudge.decide(rc, mode: "reconnect", asked: true, settled: true, history: .init(), now: Date()), .wait("its prompt is not on screen"))
    }

    /// 791m: the first-run "Security notes … Press enter to continue" screen is a question: never answered, not idle.
    func testTheFirstRunSecurityNotes() throws {
        let r = try screen("security-notes")
        XCTAssertTrue(r.securityNotes)
        XCTAssertEqual(r.question, "Claude shows its first-run security notes and waits for Enter")
        XCTAssertFalse(r.idle)
        XCTAssertFalse(r.bypassQuestion)
        XCTAssertFalse(try screen("idle-bypass").securityNotes)
        XCTAssertFalse(try screen("trust").securityNotes)
    }

    func testBypassFromTheFooter() throws {
        XCTAssertTrue(try screen("idle-bypass").bypassOn)
        XCTAssertFalse(try screen("working").bypassOn, "accept edits is not bypass")
    }

    func testRemoteControlSignals() throws {
        XCTAssertTrue(try screen("rc-disconnected").rcDropped)
        XCTAssertTrue(try screen("rc-device-switched").rcDropped, "the owner's /login elsewhere drops it, with no restart")
        XCTAssertTrue(try screen("rc-unavailable").rcUnavailable)
        let p = try screen("rc-policy")
        XCTAssertTrue(p.rcPolicyOff)
        XCTAssertFalse(p.rcDropped || p.rcUnavailable)
    }

    func testAccountTroubleIsOnlyAnErrorOnScreen() throws {
        for name in ["auth-expired", "auth-expired-wrapped", "oauth-failed", "spent", "credit"] {
            XCTAssertNotNil(try screen(name).accountTrouble, name)
        }
        XCTAssertNil(try screen("rc-device-switched").accountTrouble, "an account switch is not account trouble")
        XCTAssertNil(try screen("login-expires").accountTrouble, "a login that expires later is a mark, not trouble")
        XCTAssertEqual(try screen("login-expires").loginExpiresInDays, 3)
        XCTAssertNil(try screen("scrolled-past").accountTrouble, "an error that scrolled past the bottom 15 rows is history")
        XCTAssertTrue(try screen("trust").trustPrompt)
    }

    // MARK: the nudge

    func testTheSendDecisionTable() throws {
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        let dropped = try screen("rc-disconnected"), unavailable = try screen("rc-unavailable")
        var busy = dropped; busy.working = true
        var typed = dropped; typed.promptEmpty = false
        let h = RemoteControlNudge.History()
        typealias N = RemoteControlNudge
        XCTAssertEqual(N.decide(dropped, mode: "reconnect", asked: true, settled: true, history: h, now: t0), .send("Remote Control disconnected"))
        XCTAssertEqual(N.decide(dropped, mode: "off", asked: true, settled: true, history: h, now: t0), .none, "off: never")
        XCTAssertEqual(N.decide(dropped, mode: "reconnect", asked: false, settled: true, history: h, now: t0), .none, "only an agent that asked for it")
        XCTAssertEqual(N.decide(busy, mode: "reconnect", asked: true, settled: true, history: h, now: t0), .wait("it is working"))
        XCTAssertEqual(N.decide(typed, mode: "reconnect", asked: true, settled: true, history: h, now: t0), .wait("its prompt holds text"))
        if case .wait = N.decide(dropped, mode: "reconnect", asked: true, settled: false, history: h, now: t0) {} else { XCTFail("a resume gets minutes") }
        XCTAssertEqual(N.decide(try screen("rc-policy"), mode: "reconnect", asked: true, settled: true, history: h, now: t0), .none)
        XCTAssertEqual(N.decide(try screen("idle-bypass"), mode: "reconnect", asked: true, settled: true, history: h, now: t0), .none, "nothing wrong")
        var trouble = dropped; trouble.accountTrouble = "x"
        XCTAssertEqual(N.decide(trouble, mode: "reconnect", asked: true, settled: true, history: h, now: t0), .none, "account trouble: nothing typed")
        // Unavailable: once per run.
        let once = N.sent(h, now: t0)
        XCTAssertEqual(N.decide(unavailable, mode: "reconnect", asked: true, settled: true, history: h, now: t0), .send("Remote Control did not come back after its restart"))
        XCTAssertEqual(N.decide(unavailable, mode: "reconnect", asked: true, settled: true, history: once, now: t0.addingTimeInterval(3600)), .none)
        // Dropped: at most once in 10 minutes, 3 an hour.
        XCTAssertEqual(N.decide(dropped, mode: "reconnect", asked: true, settled: true, history: once, now: t0.addingTimeInterval(300)), .wait("one nudge in 10 minutes"))
        var three = N.sent(N.sent(once, now: t0.addingTimeInterval(700)), now: t0.addingTimeInterval(1400))
        XCTAssertEqual(N.decide(dropped, mode: "reconnect", asked: true, settled: true, history: three, now: t0.addingTimeInterval(2100)), .wait("3 nudges this hour"))
        XCTAssertEqual(N.decide(dropped, mode: "reconnect", asked: true, settled: true, history: three, now: t0.addingTimeInterval(3700)), .send("Remote Control disconnected"))
        three = N.sent(three, now: t0.addingTimeInterval(3700))
        XCTAssertEqual(three.sent.count, 3, "only the last hour's are kept")
    }

    // MARK: F6

    func testBypassFromSettingsUnderAScratchHome() throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("doz-f6-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        let config = home.appendingPathComponent("claude"), work = home.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let env = ["DOZ_TEST_GUARD": "1", "DOZ_TEST_CLAUDE_CONFIG": config.path]
        typealias P = ClaudePermissionMode
        XCTAssertEqual(P.effective(argv: ["claude"], workdir: work.path, environment: env).bypass, false)
        try Data(#"{"permissions":{"defaultMode":"bypassPermissions"}}"#.utf8).write(to: config.appendingPathComponent("settings.json"))
        let user = P.effective(argv: ["claude"], workdir: work.path, environment: env)
        XCTAssertEqual(user, .init(mode: "bypassPermissions", bypass: true, from: "settings"))
        XCTAssertEqual(user.words, "bypass: from its settings")
        // The nearer settings win: the project's acceptEdits over the user's bypass; then local's bypass over the project's.
        try Data(#"{"permissions":{"defaultMode":"acceptEdits"}}"#.utf8).write(to: work.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(P.effective(argv: ["claude"], workdir: work.path, environment: env).bypass, false)
        try Data(#"{"permissions":{"defaultMode":"bypassPermissions"}}"#.utf8).write(to: work.appendingPathComponent(".claude/settings.local.json"))
        XCTAssertEqual(P.effective(argv: ["claude"], workdir: work.path, environment: env).from, "settings")
        // Its command decides over its settings either way.
        XCTAssertEqual(P.effective(argv: ["claude", "--permission-mode", "plan"], workdir: work.path, environment: env).bypass, false)
        XCTAssertEqual(P.effective(argv: ["claude", "--dangerously-skip-permissions"], workdir: "/nowhere", environment: env).from, "command")
        // A guarded run with no seam reads no user settings; the screen still says it.
        let bare = ["DOZ_TEST_GUARD": "1"]
        XCTAssertNil(P.configDir(bare))
        XCTAssertEqual(P.effective(argv: ["claude"], workdir: "/nowhere", environment: bare, screenBypass: true), .init(mode: "bypassPermissions", bypass: true, from: "screen"))
        XCTAssertEqual(P.effective(argv: ["/bin/sh"], workdir: work.path, environment: env).bypass, false, "only Claude Code reads Claude's settings")
        // A link is never followed.
        let link = home.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: link.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.appendingPathComponent(".claude/settings.json").path, withDestinationPath: config.appendingPathComponent("settings.json").path)
        XCTAssertNil(P.settingsMode(workdir: link.path, configDir: nil))
    }

    func testTheConsentCommandCarriesTheEffectiveMode() {
        let a = StartConsent.normalise(argv: ["claude"], workdir: "/tmp", fenced: false, mode: "bypassPermissions")
        XCTAssertEqual(a.permissionMode, "bypassPermissions")
        XCTAssertNotEqual(a.sha256, StartConsent.normalise(argv: ["claude"], workdir: "/tmp", fenced: false).sha256)
        let eff = ClaudePermissionMode.Effective(mode: "bypassPermissions", bypass: true, from: "settings")
        XCTAssertNotNil(StartConsent.keeperRefusal(StartConsent.File(), subject: "@mac/a", argv: ["claude"], workdir: "/tmp", fenced: false,
                                                   command: "doz", effective: eff), "bypass from its settings needs a consent too")
    }

    /// 795 (D-F9): Dozable's own 401 for a locked login keychain is said as that, not "its login has expired" — Claude Code
    /// prints "Please run /login" beside it.
    func testALockedKeychainIsNotAnExpiredLogin() {
        let locked = ClaudeScreenSignals.read("API Error: 401 {\"error\":\"doz could not read this Mac's Claude login (Claude Code-credentials): the login keychain is locked: open Keychain Access and unlock it, or log out and in\"} · Please run /login\n")
        XCTAssertEqual(locked.accountTrouble, ClaudeLogin.keychainLockedWords)
        let other = ClaudeScreenSignals.read("API Error: 401 doz could not read this Mac's Claude login (Claude Code-credentials) — doz doctor says why · Please run /login\n")
        XCTAssertEqual(other.accountTrouble, "this Mac's Claude login could not be read — doz doctor says why")
        XCTAssertEqual(ClaudeScreenSignals.read("Please run /login\n").accountTrouble, "its login has expired — sign in again on the Mac (claude, then /login)")
    }
}
