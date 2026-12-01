import Foundation
import XCTest
@testable import DozableHost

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
