import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 828: `doz hold` — the session's name from the folder (the dashboard's slug, the hash when too long, the parent
/// fallback), what a bare hold runs (one resolver), the built-in configs, and the decision table: attach, the not-running
/// panel, refuse, start. All pure: no daemon, no store.
final class HoldTests: XCTestCase {
    // MARK: naming

    func testTheSlugIsTheDashboards() {
        XCTAssertEqual(HoldNaming.slug("my-app"), "my-app")
        XCTAssertEqual(HoldNaming.slug("My App"), "my-app")
        XCTAssertEqual(HoldNaming.slug("deck.factory"), "deck-factory")
        XCTAssertEqual(HoldNaming.slug("  Hello,  World!! "), "hello-world")
        XCTAssertEqual(HoldNaming.slug(".config"), "config")
        XCTAssertEqual(HoldNaming.slug("a_b"), "a-b")
        XCTAssertEqual(HoldNaming.slug("a--b"), "a--b", "a dash typed stays (as the dashboard's)")
        XCTAssertEqual(HoldNaming.slug("Café"), "caf")
        XCTAssertEqual(HoldNaming.slug("日本"), "")
    }

    func testTheFolderNamesTheSession() throws {
        XCTAssertEqual(try HoldNaming.folderName("/Users/x/Developer/my-app", suffix: nil), "my-app")
        XCTAssertEqual(try HoldNaming.folderName("/Users/x/Developer/my-app", suffix: "claude"), "my-app-claude")
        XCTAssertEqual(try HoldNaming.folderName("/Users/x/My Project.v2", suffix: nil), "my-project-v2")
        XCTAssertEqual(try HoldNaming.folderName("/", suffix: nil), HoldNaming.fallback, "a folder whose name slugs to nothing")
        XCTAssertEqual(try HoldNaming.folderName("/x/日本", suffix: "web"), "hold-web")
    }

    func testALongNameIsHashedAndKeepsItsSuffix() throws {
        let long = "/Users/x/" + String(repeating: "abcdefghij", count: 5)
        let a = try HoldNaming.folderName(long, suffix: nil)
        XCTAssertEqual(a.count, MacPlace.maximumSessionName)
        XCTAssertNoThrow(try MacPlace.validateSessionName(a))
        let b = try HoldNaming.folderName(long + "x", suffix: nil)
        XCTAssertNotEqual(a, b, "two long names that share a start stay apart")
        XCTAssertEqual(a, try HoldNaming.folderName(long, suffix: nil), "the same folder, the same name")
        let c = try HoldNaming.folderName(long, suffix: "claude")
        XCTAssertTrue(c.hasSuffix("-claude"), c)
        XCTAssertLessThanOrEqual(c.count, MacPlace.maximumSessionName)
        XCTAssertNoThrow(try MacPlace.validateSessionName(c))
        XCTAssertThrowsError(try HoldNaming.folderName("/x/app", suffix: String(repeating: "n", count: 30)), "a NAME that leaves no room")
    }

    func testTheParentFallback() {
        XCTAssertEqual(HoldNaming.parentName("/Users/x/work/my-app", suffix: nil), "work-my-app")
        XCTAssertEqual(HoldNaming.parentName("/Users/x/Other Work/my-app", suffix: "claude"), "other-work-my-app-claude")
        XCTAssertNil(HoldNaming.parentName("/my-app", suffix: nil), "no parent with a name")
        XCTAssertNil(HoldNaming.parentName("/x/日本/app", suffix: nil))
    }

    // MARK: what runs

    func testABareHoldIsTheLoginShellAndSaysSo() throws {
        let r = HoldDefault.resolve(folder: "/x", environment: ["SHELL": "/bin/bash"])
        XCTAssertEqual(r.argv, ["/bin/bash", "-l"])
        XCTAssertEqual(r.source, "your login shell")
        XCTAssertEqual(HoldDefault.resolve(folder: "/x", environment: [:]).argv, ["/bin/zsh", "-l"])
        XCTAssertEqual(HoldDefault.resolve(folder: "/x", environment: ["SHELL": "bash"]).argv, ["/bin/zsh", "-l"], "a relative SHELL is not used")
        XCTAssertEqual(try HoldCommand.resolve(name: nil, extra: [], folder: "/x", environment: ["SHELL": "/bin/sh"]),
                       HoldDefault.resolve(folder: "/x", environment: ["SHELL": "/bin/sh"]), "bare hold goes through the one resolver")
    }

    func testTheConfigsAndTheCommand() throws {
        XCTAssertEqual(HoldConfigs.names, ["claude", "codex", "agy"])
        XCTAssertNil(HoldConfigs.lookup("web"))
        let c = try HoldCommand.resolve(name: "claude", extra: ["--model", "opus"], folder: "/x", environment: [:])
        XCTAssertEqual(c.argv, ["claude", "--model", "opus"], "words after -- are appended")
        XCTAssertEqual(c.source, "the built-in claude")
        XCTAssertEqual(try HoldCommand.resolve(name: "codex", extra: [], folder: "/x", environment: [:]).argv, ["codex"])
        let w = try HoldCommand.resolve(name: "web", extra: ["python3", "-m", "http.server"], folder: "/x", environment: [:])
        XCTAssertEqual(w.argv, ["python3", "-m", "http.server"])
        XCTAssertEqual(w.source, HoldCommand.yourCommand)
        XCTAssertEqual(try HoldCommand.resolve(name: nil, extra: ["top"], folder: "/x", environment: [:]).argv, ["top"])
        XCTAssertThrowsError(try HoldCommand.resolve(name: "web", extra: [], folder: "/x", environment: [:])) { e in
            let m = (e as? HostError)?.message ?? ""
            XCTAssertTrue(m.contains("claude, codex") && m.contains("doz hold web -- CMD"), m)
        }
    }

    // MARK: the decision table

    let here = "/nonexistent-hold-test/work/my-app"
    let there = "/nonexistent-hold-test/other/my-app"
    let held = MacHeld(source: "your login shell")

    func decide(_ sessions: [HoldSessionFact], primary: String = "my-app", fallback: String? = "work-my-app",
                asked: [String]? = ["/bin/zsh", "-l"]) -> HoldDecision {
        HoldDecision.decide(primary: primary, fallback: fallback, folder: here, asked: asked, sessions: sessions)
    }

    func testNoneStarts() {
        XCTAssertEqual(decide([]), .start(session: "my-app"))
        XCTAssertEqual(decide([HoldSessionFact(name: "other", folder: here, running: true, hold: held)]), .start(session: "my-app"))
    }

    func testItsOwnRunningSessionHereIsAttached() {
        let s = HoldSessionFact(name: "my-app", folder: here + "/", running: true, hold: held, argv: ["/bin/zsh", "-l"])
        XCTAssertEqual(decide([s]), .attach(session: "my-app", running: nil), "the same folder, however it is spelled")
        // A different command given now is not used: what runs is said.
        XCTAssertEqual(decide([s], asked: ["top"]), .attach(session: "my-app", running: ["/bin/zsh", "-l"]))
        // A name of your own with no `-- CMD` (nothing asked) comes back to its session, with no note.
        XCTAssertEqual(decide([s], asked: nil), .attach(session: "my-app", running: nil))
        // Claude Code is started named after its session: the same command, so no note.
        let c = HoldSessionFact(name: "my-app", folder: here, running: true, hold: held, argv: ["claude", "--name", "my-app"])
        XCTAssertEqual(decide([c], asked: ["claude"]), .attach(session: "my-app", running: nil))
        XCTAssertEqual(decide([], asked: nil), .start(session: "my-app"), "only starting one needs a command (the caller refuses then)")
    }

    func testItsOwnEndedOrGoneSessionHereShowsThePanel() {
        XCTAssertEqual(decide([HoldSessionFact(name: "my-app", folder: here, running: false, hold: held, exitCode: 3)]), .panel(session: "my-app"))
        XCTAssertEqual(decide([HoldSessionFact(name: "my-app", folder: here, running: false, hold: held, gone: true)]), .panel(session: "my-app"))
    }

    func testASessionHoldDidNotMakeIsRefusedNamingItsOwner() {
        guard case .refuse(let a) = decide([HoldSessionFact(name: "my-app", folder: here, running: true, argv: ["sh"])]) else { return XCTFail() }
        XCTAssertTrue(a.contains("opened by doz run") && a.contains("doz attach @mac my-app"), a)
        guard case .refuse(let w) = decide([HoldSessionFact(name: "my-app", folder: here, running: true, workspace: "site")]) else { return XCTFail() }
        XCTAssertTrue(w.contains("workspace site's"), "never a workspace's worker under hold's defaults: \(w)")
        guard case .refuse = decide([HoldSessionFact(name: "my-app", folder: here, running: false)]) else { return XCTFail("ended, not hold's") }
    }

    func testTheNameInAnotherFolderFallsBackToTheParent() {
        let other = HoldSessionFact(name: "my-app", folder: there, running: true, hold: held)
        XCTAssertEqual(decide([other]), .start(session: "work-my-app"))
        // The fallback already hold's here: attached.
        let mine = HoldSessionFact(name: "work-my-app", folder: here, running: true, hold: held, argv: ["/bin/zsh", "-l"])
        XCTAssertEqual(decide([other, mine]), .attach(session: "work-my-app", running: nil))
        // Both taken elsewhere: refused, naming both.
        let elsewhere = HoldSessionFact(name: "work-my-app", folder: "/nonexistent-hold-test/third", running: true, hold: held)
        guard case .refuse(let m) = decide([other, elsewhere]) else { return XCTFail() }
        XCTAssertTrue(m.contains("my-app") && m.contains("work-my-app") && m.contains("--session"), m)
    }

    func testAnExplicitSessionInAnotherFolderIsRefused() {
        let other = HoldSessionFact(name: "mine", folder: there, running: true, hold: held)
        guard case .refuse(let m) = decide([other], primary: "mine", fallback: nil) else { return XCTFail() }
        XCTAssertTrue(m.contains("not here") && m.contains("--session"), m)
        XCTAssertEqual(decide([], primary: "mine", fallback: nil), .start(session: "mine"))
    }

    func testTheOwnerColumn() {
        XCTAssertEqual(HoldSessionFact(name: "a", folder: here, running: true, hold: held).owner, "hold")
        XCTAssertEqual(HoldSessionFact(name: "a", folder: here, running: true, workspace: "w").owner, "workspace w")
        XCTAssertEqual(HoldSessionFact(name: "a", folder: here, running: true).owner, "run")
        XCTAssertEqual(HoldSessionFact(name: "a", folder: here, running: false, exitCode: 3).state, "ended (exit 3)")
        XCTAssertEqual(HoldSessionFact(name: "a", folder: here, running: false, gone: true).state, "gone")
    }

    // MARK: the record and the setting

    func testTheMarkIsOptionalAndAnOlderRecordDecodesNil() throws {
        let old = #"{"argv":["sh"],"workdir":"/tmp","openedAt":"2026-01-01T00:00:00Z"}"#
        let rec = try HostWire.decoder.decode(MacSessionRecord.self, from: Data(old.utf8))
        XCTAssertNil(rec.hold)
        var row = SessionRow(SessionInfo(name: "s", command: "sh"))
        MacSessions.fill(&row, rec)
        XCTAssertNil(row.hold)
        var marked = rec
        marked.hold = MacHeld(source: "the built-in claude")
        let back = try HostWire.decoder.decode(MacSessionRecord.self, from: try HostWire.encoder.encode(marked))
        XCTAssertEqual(back.hold?.source, "the built-in claude")
        MacSessions.fill(&row, back)
        XCTAssertEqual(row.hold, MacHeld(source: "the built-in claude"))
        XCTAssertEqual(HoldSessionFact(row).hold, row.hold)
    }

    func testHoldFenceIsInTheSchemaAndOffByDefault() throws {
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.holdFence })
        XCTAssertEqual(d.defaultValue, .string("off"))
        XCTAssertEqual(d.environment, "DOZ_HOLD_FENCE")
        guard case .choice(let c) = d.type else { return XCTFail("a choice") }
        XCTAssertEqual(c, ["off", "on"])
        let mac = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.macFence })
        XCTAssertEqual(mac.defaultValue, .string("on"), "doz run @mac stays fenced")
    }

    func testTheFlagsDecideBeforeTheSetting() throws {
        let off = DozableSettings.load(environment: ["DOZ_HOLD_FENCE": "off"])
        let on = DozableSettings.load(environment: ["DOZ_HOLD_FENCE": "on"])
        XCTAssertFalse(Hold.fencedHold(fenced: false, unfenced: false, settings: off))
        XCTAssertTrue(Hold.fencedHold(fenced: false, unfenced: false, settings: on), "hold.fence on makes it the default")
        XCTAssertTrue(Hold.fencedHold(fenced: true, unfenced: false, settings: off))
        XCTAssertFalse(Hold.fencedHold(fenced: false, unfenced: true, settings: on))
    }

    func testTheRequestCarriesTheHoldVersion() {
        XCTAssertGreaterThanOrEqual(HostProtocol.holdVersion, HostProtocol.keepVersion)
        XCTAssertGreaterThanOrEqual(HostProtocol.holdVersion, HostProtocol.fencedVersion)
        XCTAssertNil(HostProtocol.refusal({ var r = HostRequest(.openSession, name: "@mac"); r.v = HostProtocol.holdVersion; return r }()))
    }
}
