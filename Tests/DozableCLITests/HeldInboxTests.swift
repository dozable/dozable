import Foundation
import XCTest
@testable import DozableHost
import DozableChat

/// 795 (D-F7): every Claude Code agent Dozable holds a session for on this Mac — worker or manager, fenced or not — is
/// reached by inbox bound to that session, at every (re)open; never a webhook bot, never another kind, never another
/// program's session.
final class HeldInboxTests: BotTestCase {
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    func participant(_ n: String, kind: String = "claude-session", deliver: String? = nil, session: String? = nil) -> ChatDirectory.Participant {
        .init(name: n, kind: kind, added: "now", deliver: deliver, webhook: deliver == "webhook" ? "hook" : nil, session: session)
    }

    func workspace(_ n: String, agents: [WorkspaceAgent]) -> WorkspaceRecord {
        var w = WorkspaceRecord(name: n, createdAt: at, brief: WorkspaceBrief(sha256: "", bytes: 0, updatedAt: at), folders: [])
        w.agents = agents
        return w
    }

    // MARK: 807: whose own session bypasses (pure)

    /// The chat server attests "bypass" only into a session that is one: No-fence, Claude Code, bypassed by its command or
    /// as seen since (its settings, its screen). Never a fenced one, one that prompts, another program, or one with no record.
    func testOnlyANoFenceBypassedClaudeSessionIsListed() {
        var seen = MacSessionRecord(argv: ["claude", "--resume", "x"], workdir: "/tmp", openedAt: at)
        seen.bypassFrom = "screen"
        var fenced = MacSessionRecord(argv: ["claude", "--dangerously-skip-permissions"], workdir: "/tmp", openedAt: at, bypassed: true)
        fenced.fence = MacFenceRecord(profile: "agent", keychain: false, readable: [], writable: [], sessionFolder: "/tmp/f",
                                      grants: MacFenceGrants(profile: "agent", keychain: false, readable: [], writable: []), tag: "t", templateVersion: 1,
                                      profileSHA256: "x", gitBaseline: nil, stoppedForGit: nil, stoppedPids: nil)
        let records: [String: MacSessionRecord] = [
            "moved": MacSessionRecord(argv: ["claude", "--dangerously-skip-permissions", "--resume", "x"], workdir: "/tmp", openedAt: at, bypassed: true),
            "seen": seen,
            "fenced": fenced,
            "prompts": MacSessionRecord(argv: ["claude", "--permission-mode", "dontAsk"], workdir: "/tmp", openedAt: at),
            "shell": MacSessionRecord(argv: ["sh", "--dangerously-skip-permissions"], workdir: "/tmp", openedAt: at, bypassed: true),
        ]
        let ps = [("test-peer2", "moved"), ("b", "seen"), ("c", "fenced"), ("d", "prompts"), ("e", "shell"), ("f", "none"), ("test-peer2", "moved")]
        XCTAssertEqual(HeldInbox.bypassed(participants: ps.map { (name: $0.0, session: $0.1) }, records: records), ["b", "test-peer2"])
    }

    // MARK: who is delivered into a session (pure)

    func testEveryAgentDeliveredIntoTheSessionIsFound() throws {
        let manager = WorkspaceAgent(name: "mira", role: "manager", place: .macSession("town"), startedBy: "you", startedAt: at, bot: "mira")
        var anon = WorkspaceAgent(name: "bot2", role: "worker", place: .macSession("town-bot2"), startedBy: "doz", startedAt: at)
        anon.anonymous = true
        let named = WorkspaceAgent(name: "ivy", role: "worker", place: .macSession("town-ivy"), startedBy: "doz", startedAt: at, bot: "ivy")
        var ended = WorkspaceAgent(name: "old", role: "worker", place: .macSession("town-ivy"), startedBy: "doz", startedAt: at)
        ended.endedAt = at
        let elsewhere = WorkspaceAgent(name: "vm", role: "worker", place: .sandbox("town-ivy"), startedBy: "doz", startedAt: at, bot: "vm")
        let ws = [workspace("town", agents: [manager, anon, named, ended, elsewhere])]
        var g = GroupRecord(name: "studio", createdAt: at)
        g.manager = GroupManager(bot: "conductor", isolation: "fenced", session: "studio", at: at)

        XCTAssertEqual(HeldInbox.participants(session: "town", agent: nil, secrets: [], workspaces: ws, groups: [g]), ["mira"])
        XCTAssertEqual(HeldInbox.participants(session: "town-bot2", agent: nil, secrets: [], workspaces: ws, groups: [g]), ["bot2"],
                       "an anonymous worker is its own participant")
        XCTAssertEqual(HeldInbox.participants(session: "town-ivy", agent: nil, secrets: [], workspaces: ws, groups: [g]), ["ivy"],
                       "an ended worker and a sandbox's agent of the same name are not")
        XCTAssertEqual(HeldInbox.participants(session: "studio", agent: nil, secrets: [], workspaces: ws, groups: [g]), ["conductor"])
        // The record's agent (791n) and a fenced session's bot launch secrets, once each, in order.
        let secret = LaunchSecret(variable: "CHAT_TOKEN", host: "h", port: 1, fingerprint: "f", bot: "kit")
        XCTAssertEqual(HeldInbox.participants(session: "x", agent: "jun", secrets: [secret, secret], workspaces: ws, groups: []), ["jun", "kit"])
    }

    func testOnlyAClaudeSessionOnPollOrAnotherSessionMoves() {
        var d = ChatDirectory(human: "ada")
        d.participants = [participant("poller"), participant("here", deliver: "inbox", session: "s"),
                          participant("there", deliver: "inbox", session: "other"), participant("hooked", deliver: "webhook"),
                          participant("codex", kind: "agent"), participant("ada")]
        let m = HeldInbox.moves(session: "s", candidates: ["poller", "here", "there", "hooked", "codex", "ada", "absent"], directory: d)
        XCTAssertEqual(m, [HeldInbox.Move(name: "poller", was: "poll"), HeldInbox.Move(name: "there", was: "inbox")])
        XCTAssertTrue(HeldInbox.why(m[0], session: "s").contains("never polls"))
    }

    func testTheWorkersStartSaysInboxForAClaudeCodeWorkerOnThisMac() {
        XCTAssertTrue(HeldInbox.willBeReachedByInbox(isolation: .fenced, agent: "claude-code", deliver: nil, stub: false))
        XCTAssertTrue(HeldInbox.willBeReachedByInbox(isolation: .unfenced, agent: "anthropic/claude-code@2", deliver: "poll", stub: false))
        XCTAssertFalse(HeldInbox.willBeReachedByInbox(isolation: .vm, agent: "claude-code", deliver: nil, stub: false), "never in a Sandbox")
        XCTAssertFalse(HeldInbox.willBeReachedByInbox(isolation: .fenced, agent: "codex", deliver: nil, stub: false))
        XCTAssertFalse(HeldInbox.willBeReachedByInbox(isolation: .fenced, agent: "claude-code", deliver: "webhook", stub: false))
        XCTAssertFalse(HeldInbox.willBeReachedByInbox(isolation: .fenced, agent: "claude-code", deliver: nil, stub: true), "the stub agent polls")
    }

    // MARK: the daemon's (re)open

    func newBot(_ c: HostCore, _ name: String, agent: String = "claude-code", deliver: String = "poll") async throws {
        _ = try change(await ask(c, .botNew, name) { $0.agent = agent; $0.isolation = "unfenced"; $0.deliver = deliver })
    }

    func testAnOpenedClaudeSessionMovesItsAgentToInboxKeepingItsToken() async throws {
        let c = await core()
        try await newBot(c, "ivy")
        let hash = chat.lock.withLock { chat.hashes["ivy"] }
        await c.mac.record("town-ivy", MacSessionRecord(argv: ["claude", "--name", "town-ivy"], workdir: "/tmp", openedAt: Date(), pid: 1))
        await c.mac.updateRecord("town-ivy") { $0.agent = "ivy" }
        let notes = await c.holdClaudeInboxes(session: "town-ivy")
        XCTAssertEqual(notes.count, 1, "\(notes)")
        XCTAssertTrue(notes[0].contains("never polls"), notes[0])
        let p = try XCTUnwrap(try chat.directory().participants.first { $0.name == "ivy" })
        XCTAssertEqual(p.delivery, "inbox")
        XCTAssertEqual(p.inboxSession, "town-ivy")
        XCTAssertEqual(chat.lock.withLock { chat.hashes["ivy"] }, hash, "its token is kept")
        let b = try XCTUnwrap(try botStore.read().bot("ivy"))
        XCTAssertEqual(b.deliver, "inbox")
        XCTAssertEqual(b.session, "town-ivy")
        // Every later (re)open: nothing more to do.
        let again = await c.holdClaudeInboxes(session: "town-ivy")
        XCTAssertEqual(again, [])
    }

    /// 807 (D-F22): a conversation moved in with its permissions bypassed (`--from`, `--no-fence`) is named in the daemon's
    /// file for the chat server, so the person's lines reach it attested; written only when it changes.
    func testABypassedNoFenceInboxSessionIsNamedForTheChatServer() async throws {
        let c = await core()
        try await newBot(c, "peer2")
        await c.mac.record("peer2", MacSessionRecord(argv: ["claude", "--dangerously-skip-permissions", "--resume", "x"], workdir: "/tmp",
                                                     openedAt: Date(), pid: 1, bypassed: true))
        await c.mac.updateRecord("peer2") { $0.agent = "peer2" }
        _ = await c.holdClaudeInboxes(session: "peer2")
        let paths = ChatPaths(store: store)
        try paths.ensureFolder()
        try paths.write("directory.json", try chat.directory().bytes())   // the fake keeps it in memory; the daemon reads the file
        await c.writeHeldInboxes()
        let file = paths.held
        XCTAssertEqual(ChatHeldSessions.read(file)?.bypassed, ["peer2"])
        XCTAssertEqual(ChatHeldSessions.read(file)?.held, [:], "no fenced session")
        // Its bypass gone from the record: the name goes too.
        await c.mac.updateRecord("peer2") { $0.bypassed = nil }
        await c.writeHeldInboxes()
        XCTAssertNil(ChatHeldSessions.read(file)?.bypassed)
    }

    /// 808 (D-F22a): an upgrade's daemon names a bypassed session it ADOPTS — its agent on inbox there already, nothing to
    /// move — in the chat server's file at its start. The file an older build wrote (no `bypassed`) stayed until the agent's
    /// next turn or restart, and the person's first line was held.
    func testADaemonsStartNamesAnAdoptedBypassedSessionForTheChatServer() async throws {
        let c = await core()
        try await newBot(c, "peer2")
        await c.mac.record("test-peer2", MacSessionRecord(argv: ["claude", "--dangerously-skip-permissions", "--resume", "x"], workdir: "/tmp",
                                                          openedAt: Date(), pid: 1, bypassed: true))
        await c.mac.updateRecord("test-peer2") { $0.agent = "peer2" }
        _ = await c.holdClaudeInboxes(session: "test-peer2")
        let paths = ChatPaths(store: store)
        try paths.ensureFolder()
        try paths.write("directory.json", try chat.directory().bytes())
        XCTAssertEqual(try chat.directory().participants.first { $0.name == "peer2" }?.inboxSession, "test-peer2", "on inbox there already")
        // As the older build left it: no `bypassed`.
        try paths.write("held-sessions.json", try HostWire.prettyEncoder.encode(ChatHeldSessions()))
        XCTAssertNil(ChatHeldSessions.read(paths.held)?.bypassed)
        // A new daemon's start (a fresh core, as after `doz daemon restart`).
        let next = await core()
        await next.adoptMacSessions()
        XCTAssertEqual(ChatHeldSessions.read(paths.held)?.bypassed, ["peer2"])
    }

    /// 808: a No-fence bypassed session is named at its open, not only once its conversation is learnt (10 s later).
    func testABypassedSessionIsNamedAtItsOpen() async throws {
        let c = await core()
        try await newBot(c, "peer2")
        await c.mac.record("test-peer2", MacSessionRecord(argv: ["claude", "--dangerously-skip-permissions"], workdir: "/tmp",
                                                          openedAt: Date(), pid: 1, bypassed: true))
        await c.mac.updateRecord("test-peer2") { $0.agent = "peer2" }
        _ = await c.holdClaudeInboxes(session: "test-peer2")
        let paths = ChatPaths(store: store)
        try paths.ensureFolder()
        try paths.write("directory.json", try chat.directory().bytes())
        try? FileManager.default.removeItem(atPath: paths.held)
        await c.macScheduleLearn("test-peer2", after: 3600)
        var named: [String]? = nil
        for _ in 0..<40 {
            named = ChatHeldSessions.read(paths.held)?.bypassed
            if named != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(named, ["peer2"])
    }

    /// 797 (D-F11): a daemon that starts (an upgrade, a restart) moves each ADOPTED Claude Code agent to inbox in its session —
    /// one started by an older build stayed on poll until `sessions restart`.
    func testADaemonsStartMovesEachAdoptedClaudeSessionToInbox() async throws {
        let c = await core()
        try await newBot(c, "lead")
        try await newBot(c, "shelly")
        await c.mac.record("engine-lead", MacSessionRecord(argv: ["claude", "--name", "engine-lead"], workdir: "/tmp", openedAt: Date(), pid: 1))
        await c.mac.updateRecord("engine-lead") { $0.agent = "lead" }
        await c.mac.record("sh", MacSessionRecord(argv: ["/bin/zsh", "-l"], workdir: "/tmp", openedAt: Date(), pid: 2))
        await c.mac.updateRecord("sh") { $0.agent = "shelly" }
        XCTAssertEqual(try chat.directory().participants.first { $0.name == "lead" }?.delivery, "poll", "as an older build left it")
        await c.holdAdoptedClaudeInboxes(["engine-lead", "sh"])
        let p = try XCTUnwrap(try chat.directory().participants.first { $0.name == "lead" })
        XCTAssertEqual(p.delivery, "inbox")
        XCTAssertEqual(p.inboxSession, "engine-lead")
        XCTAssertEqual(try chat.directory().participants.first { $0.name == "shelly" }?.delivery, "poll", "not Claude Code: it polls")
    }

    func testAnotherProgramOrAWebhookBotIsLeftAlone() async throws {
        let c = await core()
        try await newBot(c, "shelly")
        await c.mac.record("sh", MacSessionRecord(argv: ["/bin/zsh", "-l"], workdir: "/tmp", openedAt: Date(), pid: 1))
        await c.mac.updateRecord("sh") { $0.agent = "shelly" }
        let none = await c.holdClaudeInboxes(session: "sh")
        XCTAssertEqual(none, [])
        XCTAssertEqual(try chat.directory().participants.first { $0.name == "shelly" }?.delivery, "poll", "not Claude Code: it polls")
        // The read-only core moves nothing.
        let ro = await core(readOnly: true)
        await c.mac.record("ro", MacSessionRecord(argv: ["claude"], workdir: "/tmp", openedAt: Date(), pid: 1))
        let roNotes = await ro.holdClaudeInboxes(session: "ro")
        XCTAssertEqual(roNotes, [])
    }
}

/// 795 (D-F4): every START says to run each dozchat command on its own, and that one refused command does not mean Bash is
/// blocked — a manager that tried a `for` loop over its members' journals concluded so and stopped.
final class StartCommandRuleTests: XCTestCase {
    func testEveryStartSaysPlainSingleDozchatCommands() {
        let rule = ManagerKickoff.commandRule
        for w in ["loop", "pipe", "`&&`", "`$(…)`", "does not mean Bash is blocked", "plain single dozchat commands"] {
            XCTAssertTrue(rule.contains(w), w)
        }
        let manager = ManagerKickoff.startText(bot: "conductor", workspace: "w", room: "w", isolation: .fenced, skills: [], instructions: nil,
                                               brief: "b", refs: [], inbox: true)
        let worker = WorkerKickoff.startText(name: "ivy", workspace: "w", room: "w", task: "t", director: nil, place: .fenced, skills: [],
                                             instructions: nil, inbox: true)
        XCTAssertTrue(manager.contains(rule))
        XCTAssertTrue(worker.contains(rule))
    }

    /// 797 (D-F12): a manager (a workspace's, a group's) answers only what is addressed to it, or what nobody else in the
    /// room can answer, and never replies only to say it cannot — a group manager answered "ask bot2" beside bot2's answer.
    func testAManagerAnswersOnlyWhatIsItsOwn() async throws {
        let m = ManagerKickoff.roomManners
        for w in ["addressed to you", "nobody else in the room can answer", "names another agent", "Never reply only to say you cannot"] {
            XCTAssertTrue(m.contains(w), w)
        }
        let manager = ManagerKickoff.startText(bot: "lead", workspace: "w", room: "w", isolation: .unfenced, skills: [], instructions: nil,
                                               brief: "b", refs: [], inbox: true)
        XCTAssertTrue(manager.contains(m))
        XCTAssertTrue(manager.contains(ManagerKickoff.commandRule), "the command rule is kept")
        let worker = WorkerKickoff.startText(name: "ivy", workspace: "w", room: "w", task: "t", director: "lead", place: .fenced, skills: [],
                                             instructions: nil, inbox: true)
        XCTAssertFalse(worker.contains(m), "a worker answers its manager")
    }
}
