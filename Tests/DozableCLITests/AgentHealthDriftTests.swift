import XCTest
@testable import DozableHost

/// 791m: re-discovery (find-conversation), a second holder (M6), a `/rename` carried (M2), who acts and the health grant.
final class AgentHealthDriftTests: XCTestCase {
    var root: URL!

    override func setUp() {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ahd-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func line(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self) }

    func testTheSummaryReadsTheFirstAndLastLinesTheNameAndTheFolder() {
        let text = [
            line(["type": "user", "cwd": "/w/town", "message": ["role": "user", "content": "<command-name>/clear</command-name>"]]),
            line(["type": "user", "isMeta": true, "message": ["content": "a reminder"]]),
            line(["type": "user", "message": ["content": "build the station\nplease"]]),
            "not json",
            line(["type": "assistant", "message": ["content": [["type": "tool_use"], ["type": "text", "text": "Done: the station is built."]]]]),
            line(["type": "custom-title", "customTitle": "town planner"]),
        ].joined(separator: "\n") + "\n"
        let s = ClaudeConversations.summary(head: Data(text.utf8), tail: Data())
        XCTAssertEqual(s.first, "build the station please")
        XCTAssertEqual(s.last, "Done: the station is built.")
        XCTAssertEqual(s.name, "town planner")
        XCTAssertEqual(s.cwd, "/w/town")
    }

    func testTheListIsNewestFirstAndMarksTheHolderAndTheCurrentOne() throws {
        let projects = root.appendingPathComponent("projects").path
        let folder = "/w/town"
        let dir = projects + "/" + MacPlace.claudeProjectFolderName(folder)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let a = "11111111-1111-4111-8111-111111111111", b = "22222222-2222-4222-8222-222222222222"
        try (line(["type": "user", "message": ["content": "old"]]) + "\n").write(toFile: dir + "/\(a).jsonl", atomically: true, encoding: .utf8)
        try (line(["type": "user", "message": ["content": "new"]]) + "\n").write(toFile: dir + "/\(b).jsonl", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: dir + "/\(a).jsonl")
        try "x".write(toFile: dir + "/not-an-id.jsonl", atomically: true, encoding: .utf8)
        let l = ClaudeConversations.list(folders: [folder], projects: projects, holders: [a: [4242]], current: b)
        XCTAssertEqual(l.map(\.id), [b, a])
        XCTAssertEqual(l[0].current, true)
        XCTAssertEqual(l[1].heldBy, 4242)
        XCTAssertEqual(l[0].firstLine, "new")
    }

    func testALinkIsNeverFollowed() throws {
        let projects = root.appendingPathComponent("projects").path
        let dir = projects + "/" + MacPlace.claudeProjectFolderName("/w/x")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("secret").path
        try "{\"type\":\"user\",\"message\":{\"content\":\"secret\"}}\n".write(toFile: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: dir + "/33333333-3333-4333-8333-333333333333.jsonl", withDestinationPath: target)
        XCTAssertTrue(ClaudeConversations.list(folders: ["/w/x"], projects: projects).isEmpty)
    }

    func testHoldersAreLiveRecordsAndTwoRecordsOfOneIdAreTwoHolders() throws {
        let sessions = root.appendingPathComponent("sessions").path
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        let id = "44444444-4444-4444-8444-444444444444"
        for pid in [101, 102, 103] {
            try "{\"pid\":\(pid),\"sessionId\":\"\(id)\"}".write(toFile: sessions + "/\(pid).json", atomically: true, encoding: .utf8)
        }
        // The secret beside each record is never read (its name is not `<pid>.json`).
        try "{\"sessionId\":\"\(id)\"}".write(toFile: sessions + "/104.abcd.key", atomically: true, encoding: .utf8)
        let h = ClaudeConversations.holders(sessions: sessions, alive: { $0 != 103 })
        XCTAssertEqual(h[id]?.sorted(), [101, 102])
    }

    func testARenameIsCarriedIntoTheCommand() {
        let argv = ["claude", "--dangerously-skip-permissions", "--name", "town", "--model", "opus"]
        XCTAssertEqual(MacPlace.displayName(argv), "town")
        XCTAssertEqual(MacPlace.withDisplayName(argv, "planner"), ["claude", "--dangerously-skip-permissions", "--name", "planner", "--model", "opus"])
        XCTAssertEqual(MacPlace.withDisplayName(["env", "A=1", "claude", "--name=x"], "y"), ["env", "A=1", "claude", "--name=y"])
        XCTAssertEqual(MacPlace.withDisplayName(["claude", "-c", "--", "p"], "y"), ["claude", "-c", "--name", "y", "--", "p"])
        XCTAssertEqual(MacPlace.withDisplayName(["sh", "-c", "x"], "y"), ["sh", "-c", "x"])
        XCTAssertTrue(MacPlace.carriesName(argv, held: ("planner", "user")))
        XCTAssertFalse(MacPlace.carriesName(argv, held: ("town", "user")))
        XCTAssertFalse(MacPlace.carriesName(["claude"], held: ("fluffy-otter", "auto")), "a name Claude made up is not carried")
        XCTAssertTrue(MacPlace.carriesName(["claude"], held: ("planner", "user")))
        let held = MacPlace.claudeHeldName(json: Data(#"{"sessionId":"x","name":"planner","nameSource":"user","status":"idle"}"#.utf8))
        XCTAssertEqual(held?.name, "planner")
        XCTAssertNil(MacPlace.claudeHeldName(json: Data(#"{"name":"a\nb"}"#.utf8)))
    }

    func testWhoActsAndRuleTwo() {
        XCTAssertEqual(Acting.you.words, "you")
        XCTAssertEqual(Acting.runsAsYou("gm").words, "gm for you")
        XCTAssertEqual(Acting.claudeCode("abcdef0123456789").words, "a Claude Code agent (session abcdef01) for you")
        XCTAssertEqual(Acting.agent(workspace: "town", name: "diag", trusted: true).words, "diag (trusted) for you")
        // A Fenced helper keeps a Fenced helper; never a No-fence or bypassed one; a trusted agent and you keep anything.
        let helper = Acting.agent(workspace: "town", name: "ed", trusted: false)
        XCTAssertNil(ActingFor.keepRefusal(helper, agent: "x", fenced: true, bypass: false, agentsActAsYou: true))
        XCTAssertNotNil(ActingFor.keepRefusal(helper, agent: "x", fenced: false, bypass: false, agentsActAsYou: true))
        let r = ActingFor.keepRefusal(helper, agent: "x", fenced: false, bypass: true, agentsActAsYou: true)
        XCTAssertTrue(r?.contains("only you, an agent that runs as you, or a trusted agent (superadmin)") == true, r ?? "")
        XCTAssertNil(ActingFor.keepRefusal(.agent(workspace: "t", name: "gm", trusted: true), agent: "x", fenced: false, bypass: true, agentsActAsYou: true))
        XCTAssertNil(ActingFor.keepRefusal(.claudeCode(nil), agent: "x", fenced: false, bypass: true, agentsActAsYou: true))
        XCTAssertNotNil(ActingFor.keepRefusal(.claudeCode(nil), agent: "x", fenced: false, bypass: true, agentsActAsYou: false), "the switch off")
        XCTAssertNil(ActingFor.keepRefusal(.you, agent: "x", fenced: false, bypass: true, agentsActAsYou: false))
        XCTAssertNil(ActingFor.personOnlyRefusal(.you, what: "x"))
        XCTAssertNotNil(ActingFor.personOnlyRefusal(.claudeCode(nil), what: "x"))
    }

    func testRuleThreeOnlyMorePowerVoidsAKeep() {
        let kept = StartConsent.normalise(argv: ["claude", "--model", "opus"], workdir: "/w", fenced: true)
        XCTAssertNil(ActingFor.raised(from: kept, to: StartConsent.normalise(argv: ["claude", "--model", "sonnet", "--name", "n", "--resume", "x"], workdir: "/w", fenced: true)))
        XCTAssertNotNil(ActingFor.raised(from: kept, to: StartConsent.normalise(argv: ["claude"], workdir: "/w", fenced: false)))
        XCTAssertNotNil(ActingFor.raised(from: kept, to: StartConsent.normalise(argv: ["claude", "--dangerously-skip-permissions"], workdir: "/w", fenced: true)))
        XCTAssertNotNil(ActingFor.raised(from: kept, to: StartConsent.normalise(argv: ["codex"], workdir: "/w", fenced: true)))
        XCTAssertNotNil(ActingFor.raised(from: kept, to: StartConsent.normalise(argv: ["claude"], workdir: "/elsewhere", fenced: true)))
        // Narrowing never voids it.
        let wide = StartConsent.normalise(argv: ["claude", "--dangerously-skip-permissions"], workdir: "/w", fenced: false)
        XCTAssertNil(ActingFor.raised(from: wide, to: StartConsent.normalise(argv: ["claude"], workdir: "/w", fenced: true)))
    }

    func testTheHealthGrantClassifiesTheVerbsOnThisMac() {
        for op in [HostOp.sessionRestart, .sessionEnd, .sessionKeep, .sessionFindConversation] {
            var r = HostRequest(op, name: MacPlace.name)
            r.session = "ed"
            XCTAssertEqual(ActionClasses.classify(r), .needs(["agent.health"], .place("mac:ed")), op.rawValue)
        }
        XCTAssertEqual(ActionClasses.classify(HostRequest(.sessionRestart, name: "box")), .needs(["agent.start"], .place("sandbox:box")))
        XCTAssertEqual(RoleTable.answer("manager", "agent.health"), .ask, "granted, not assumed (H6)")
        XCTAssertEqual(RoleTable.answer("trusted-manager", "agent.health"), .allow)
        XCTAssertNotNil(RoleTable.grantRefusal("superadmin", scope: .workspace("town"), subject: .agent("town", "gm")))
        XCTAssertNil(RoleTable.grantRefusal("superadmin", scope: .everywhere, subject: .agent("town", "gm")))
    }

    func testDoneForYouIsNewestFirstAnUndoIsALaterLineAndTheDigestHoldsWhatMatters() throws {
        let store = DozableStore(root: root)
        var a = DoneForYouEntry(id: "a1", at: Date(timeIntervalSinceNow: -60), by: "gm for you", act: "kept ed running (No fence)", subject: "@mac/ed")
        a.highImpact = true; a.undoOp = HostOp.sessionKeep.rawValue; a.undoSession = "ed"
        let b = DoneForYouEntry(id: "b2", at: Date(), by: "gm for you", act: "kept fa running", subject: "@mac/fa")
        DoneForYou.append(store, a)
        DoneForYou.append(store, b)
        XCTAssertEqual(DoneForYou.read(store).map(\.id), ["b2", "a1"])
        XCTAssertTrue(DoneForYou.read(store)[1].undoable)
        XCTAssertEqual(DoneForYou.digest(DoneForYou.read(store), since: Date(timeIntervalSinceNow: -3600)), ["gm for you: kept ed running (No fence)"])
        a.undoneAt = Date()
        DoneForYou.append(store, a)
        XCTAssertFalse(DoneForYou.read(store).first { $0.id == "a1" }!.undoable)
        XCTAssertTrue(DoneForYou.digest(DoneForYou.read(store), since: .distantPast).isEmpty, "an undone act is not in the digest")
        let attrs = try FileManager.default.attributesOfItem(atPath: DoneForYou.url(store).path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testTheRelaysHealthCallsAreTheGatedOperations() throws {
        let read = try AgentRelay.request(AgentRelayRequest(participant: "gm", route: "health", query: ["agent": "ed"]), workspace: "town", name: "gm", body: nil)
        XCTAssertEqual(read.op, .agentStatus)
        XCTAssertEqual(read.statusQuery, AgentStatusQuery(workspace: "town", agent: "ed"))
        XCTAssertEqual(read.actAs, "town/gm")
        let a = AgentRelayRequest(participant: "gm", route: "health-act",
                                  body: .object(["action": .string("restart"), "session": .string("ed"), "conversation": .string("x")]))
        let act = try AgentRelay.request(a, workspace: "town", name: "gm", body: try AgentRelay.body(a))
        XCTAssertEqual(act.op, .sessionRestart)
        XCTAssertEqual(act.session, "ed")
        XCTAssertEqual(act.conversation, "x")
        XCTAssertEqual(act.actAs, "town/gm")
        let bad = AgentRelayRequest(participant: "gm", route: "health-act", body: .object(["action": .string("rm"), "session": .string("ed")]))
        XCTAssertThrowsError(try AgentRelay.request(bad, workspace: "town", name: "gm", body: try AgentRelay.body(bad)))
        let extra = AgentRelayRequest(participant: "gm", route: "health-act", body: .object(["action": .string("end"), "argv": .string("x")]))
        XCTAssertThrowsError(try AgentRelay.body(extra), "an unknown field is refused")
    }
}
