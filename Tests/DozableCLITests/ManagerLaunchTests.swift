import DozableKit
import Foundation
import XCTest
@testable import DozableHost

/// The manager's launch plan: argv and environment per isolation and program, no token anywhere, CHAT_URL per isolation,
/// the session-name table, isolation resolution (unfenced never by default), resume, unknown programs refused; START and
/// the kick-off's text.
final class ManagerLaunchTests: XCTestCase {
    let start = "/s/etc/manager/start.md"
    let token = "dzc_" + String(repeating: "a", count: 40)

    func plan(_ i: ManagerIsolation, agent: String = "claude-code", model: String? = nil, port: Int = 8790) throws -> ManagerLaunch.Plan {
        try ManagerLaunch.plan(isolation: i, agent: agent, model: model, bot: "mira", startFile: start, pagePort: port,
                               fingerprint: BotTokens.fingerprint(token), tokenFile: i == .unfenced ? "/t/doz-1/manager-demo/chat-token" : nil)
    }

    func testFencedClaude() throws {
        let p = try plan(.fenced, model: "opus", port: 41000)
        // 798 (D-F13): a fenced manager may use every tool, as a fenced worker may — the fence is its limit.
        XCTAssertEqual(p.argv, ["claude", "--model", "opus", "Read \(start) and do what it says.", "--permission-mode", "dontAsk",
                                "--allowedTools", "Bash(dozchat:*)"] + WorkerLaunch.fencedAllowedTools + ["Read(/\(start))"])
        XCTAssertEqual(p.argv.last, "Read(/\(start))", "the allow-list is last")
        XCTAssertEqual(p.environment, ["CHAT_URL": "http://host.dozable.internal:41000"])
        XCTAssertEqual(p.hostPorts, [41000])
        let s = try XCTUnwrap(p.secret)
        XCTAssertEqual(s.variable, "CHAT_TOKEN")
        XCTAssertEqual(s.fileVariable, "CHAT_TOKEN_FILE")
        XCTAssertEqual(s.bot, "mira")
        XCTAssertNil(s.keychainService, "a bot-held secret has no item of its own")
        XCTAssertEqual(s.destination, "host.dozable.internal:41000")
        XCTAssertEqual(s.fingerprint, BotTokens.fingerprint(token))
    }

    func testVM() throws {
        let p = try plan(.vm, model: "opus")
        XCTAssertEqual(p.argv, ["claude", "Read \(start) and do what it says."], "the model rides on the create; no dontAsk")
        XCTAssertEqual(p.environment["CHAT_URL"], "http://host.dozable.internal:8790")
        XCTAssertNotNil(p.secret?.bot)
    }

    func testUnfenced() throws {
        var p = try plan(.unfenced)
        XCTAssertFalse(p.argv.contains("dontAsk"), "no dontAsk: anything beyond dozchat asks")
        XCTAssertEqual(p.argv.suffix(3), ["--allowedTools", "Bash(dozchat:*)", "Read(/\(start))"])
        XCTAssertEqual(p.environment, ["CHAT_TOKEN_FILE": "/t/doz-1/manager-demo/chat-token", "CHAT_URL": "http://127.0.0.1:8790"],
                       "771: CHAT_URL on the default port too — never left to dozchat's guess")
        XCTAssertNil(p.secret)
        XCTAssertEqual(p.hostPorts, [])
        p = try plan(.unfenced, port: 41000)
        XCTAssertEqual(p.environment["CHAT_URL"], "http://127.0.0.1:41000")
        XCTAssertThrowsError(try ManagerLaunch.plan(isolation: .unfenced, agent: "claude-code", model: nil, bot: "m", startFile: start,
                                                    pagePort: 1, fingerprint: "x", tokenFile: nil))
    }

    func testCodexAndUnknownPrograms() throws {
        let p = try plan(.fenced, agent: "codex", model: "o3")
        XCTAssertEqual(p.argv, ["codex", "--model", "o3", "Read \(start) and do what it says."])
        XCTAssertEqual(ManagerLaunch.program(agent: "openai/codex@1.2"), "codex")
        XCTAssertEqual(ManagerLaunch.program(agent: "anthropic/claude-code@2"), "claude")
        XCTAssertNil(ManagerLaunch.program(agent: "pi"))
        XCTAssertThrowsError(try plan(.fenced, agent: "pi"))
    }

    func testNoTokenAnywhere() throws {
        for i in ManagerIsolation.allCases {
            let p = try plan(i)
            let all = p.argv.joined(separator: " ") + p.environment.map { $0.key + "=" + $0.value }.joined() + p.startFile
            XCTAssertFalse(all.contains("dzc_"), "\(i)")
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(p.secret), as: UTF8.self).contains("dzc_"))
        }
        let t = ManagerKickoff.startText(bot: "mira", workspace: "demo", room: "demo", isolation: .fenced, skills: ["review"],
                                         instructions: "Be brief.", brief: "Make the video.", refs: ["https://x.example"])
        XCTAssertFalse(t.contains("dzc_"))
        XCTAssertTrue(t.hasPrefix("You are mira, the manager of the workspace demo.\nYour room in chat: demo\n"))
        for s in ["chat-room-member", "- review", "Be brief.", "CHAT_TOKEN_FILE", "cannot start or stop agents yet", "Make the video.",
                  "References:\n- https://x.example"] {
            XCTAssertTrue(t.contains(s), s)
        }
        let u = ManagerKickoff.startText(bot: "otto", workspace: "solo", room: "solo", isolation: .unfenced, skills: [], instructions: nil,
                                         brief: "B", refs: [])
        XCTAssertTrue(u.contains("You act as the person"))
        XCTAssertEqual(ManagerKickoff.briefPost(brief: "Make it.\n", refs: []), "Make it.")
        XCTAssertEqual(ManagerKickoff.briefPost(brief: "Make it.", refs: ["https://a.example"]), "Make it.\n\nReferences:\n- https://a.example")
    }

    /// An unfenced Claude Code is named after its session: the chat server finds an inbox bot's session by the NAME in its
    /// record, and one started without `--name` records a name it derives (its folder's and some hex) — the 0.60.0 bug: the
    /// manager ran, but its presence said not running, every message to it failed and its `/protocol` was refused.
    func testAnUnfencedClaudeIsNamedAfterItsSession() throws {
        let u = try ManagerLaunch.plan(isolation: .unfenced, agent: "claude-code", model: "opus", bot: "dozboss1", startFile: start, pagePort: 8790,
                                       fingerprint: BotTokens.fingerprint(token), tokenFile: "/t/doz-1/manager-ws/chat-token", session: "ws")
        XCTAssertEqual(Array(u.argv.prefix(5)), ["claude", "--name", "ws", "--model", "opus"])
        XCTAssertEqual(u.argv.suffix(3), ["--allowedTools", "Bash(dozchat:*)", "Read(/\(start))"], "the allow-list stays last")
        // Fenced and VM are not named (their records are not the person's, and never an inbox's).
        for i in [ManagerIsolation.fenced, .vm] {
            let p = try ManagerLaunch.plan(isolation: i, agent: "claude-code", model: nil, bot: "m", startFile: start, pagePort: 8790,
                                           fingerprint: "x", session: "ws")
            XCTAssertFalse(p.argv.contains("--name"), "\(i)")
        }
        // Codex is not Claude Code: never named.
        let c = try ManagerLaunch.plan(isolation: .unfenced, agent: "codex", model: nil, bot: "m", startFile: start, pagePort: 8790,
                                       fingerprint: "x", tokenFile: "/t/f", session: "ws")
        XCTAssertFalse(c.argv.contains("--name"))
        // A worker the same way.
        let w = try WorkerLaunch.plan(isolation: .unfenced, agent: "claude-code", model: nil, bot: "b", startFile: start, pagePort: 8790,
                                      fingerprint: "x", tokenFile: "/t/f", name: "b", shared: false, session: "ws-b")
        XCTAssertEqual(Array(w.argv.prefix(3)), ["claude", "--name", "ws-b"])
        // namedArgv: a session opened before (no name) is named at its next start; a name already there is kept; env kept.
        XCTAssertEqual(AgentLaunch.namedArgv(["claude", "Read x.", "--allowedTools", "Bash(dozchat:*)"], session: "ws"),
                       ["claude", "--name", "ws", "Read x.", "--allowedTools", "Bash(dozchat:*)"])
        XCTAssertEqual(AgentLaunch.namedArgv(["env", "A=1", "/usr/local/bin/claude", "-c"], session: "ws"),
                       ["env", "A=1", "/usr/local/bin/claude", "--name", "ws", "-c"])
        for named in [["claude", "--name", "other"], ["claude", "-n", "other"], ["claude", "--name=other"]] {
            XCTAssertEqual(AgentLaunch.namedArgv(named, session: "ws"), named)
        }
        XCTAssertEqual(AgentLaunch.namedArgv(["codex", "resume", "--last"], session: "ws"), ["codex", "resume", "--last"])
        XCTAssertEqual(AgentLaunch.namedArgv(["claude"], session: ""), ["claude"])
        // A restart keeps the name (a value flag: its value is never read as a flag).
        let r = MacPlace.restartArgv(["claude", "--name", "ws", "Read x."], fresh: false, knownID: nil, transcriptExists: { _ in false },
                                     hasConversation: true)
        XCTAssertEqual(Array(r.argv.prefix(3)), ["claude", "--name", "ws"])
    }

    /// START of an inbox bot never tells it to poll: `dozchat receive` is refused for an inbox participant.
    func testAnInboxBotsStartNeverSaysPoll() {
        let i = ManagerKickoff.startText(bot: "dozboss1", workspace: "ws", room: "ws", isolation: .unfenced, skills: [], instructions: nil,
                                         brief: "B", refs: [], inbox: true)
        XCTAssertFalse(i.contains("dozchat receive"), "an inbox bot's START names no dozchat receive")
        XCTAssertTrue(i.contains("arrives in this session by itself"))
        XCTAssertTrue(i.contains("dozchat send ws"))
        let p = ManagerKickoff.startText(bot: "otto", workspace: "ws", room: "ws", isolation: .unfenced, skills: [], instructions: nil,
                                         brief: "B", refs: [])
        XCTAssertTrue(p.contains("`dozchat receive --wait 60 --ack` to collect what is said to you."))
        let w = WorkerKickoff.startText(name: "b", workspace: "ws", room: "ws", task: "T", director: nil, place: .unfenced, skills: [],
                                        instructions: nil, inbox: true)
        XCTAssertFalse(w.contains("dozchat receive"))
        XCTAssertTrue(w.contains("arrives in this session by itself"))
    }

    func testSessionNames() {
        XCTAssertEqual(ManagerLaunch.sessionName(workspace: "demo"), "demo")
        let w32 = String(repeating: "a", count: 32)
        XCTAssertEqual(ManagerLaunch.sessionName(workspace: w32), w32)
        let w40 = String(repeating: "b", count: 40)
        let n = ManagerLaunch.sessionName(workspace: w40)
        XCTAssertEqual(n.count, 32)
        XCTAssertTrue(n.hasPrefix(String(repeating: "b", count: 27) + "-"))
        XCTAssertNotEqual(n, ManagerLaunch.sessionName(workspace: String(repeating: "b", count: 39)), "the hash tells them apart")
        XCTAssertNoThrow(try MacPlace.validateSessionName(n))
    }

    func testIsolationResolution() throws {
        XCTAssertEqual(try ManagerIsolation.resolve(asked: nil, botDefault: "fenced"), .fenced)
        XCTAssertEqual(try ManagerIsolation.resolve(asked: nil, botDefault: "vm"), .vm)
        XCTAssertEqual(try ManagerIsolation.resolve(asked: nil, botDefault: "unfenced"), .fenced, "never unfenced by default")
        XCTAssertEqual(try ManagerIsolation.resolve(asked: "unfenced", botDefault: "fenced"), .unfenced, "only when named")
        XCTAssertEqual(try ManagerIsolation.resolve(asked: "vm", botDefault: "fenced"), .vm)
        XCTAssertThrowsError(try ManagerIsolation.resolve(asked: "elsewhere", botDefault: "fenced"))
    }

    func testResume() {
        XCTAssertEqual(ManagerLaunch.vmResumeArgv(agent: "claude-code"), ["claude", "--continue"])
        XCTAssertNil(ManagerLaunch.vmResumeArgv(agent: "pi"))
        // On this Mac a start after a stop resumes the conversation recorded at the stop.
        let argv = ["claude", "Read \(start) and do what it says.", "--permission-mode", "dontAsk", "--allowedTools", "Bash(dozchat:*)"]
        let id = "0f0e0d0c-0b0a-4908-8706-050403020100"
        let r = MacPlace.restartArgv(argv, fresh: false, knownID: id, transcriptExists: { _ in true }, hasConversation: true)
        XCTAssertEqual(r.how, .resume(id))
        XCTAssertTrue(r.argv.contains("--resume") && r.argv.contains(id))
        // 827: the conversation already had its start — the prompt is not sent again; the list flag's values stay.
        XCTAssertEqual(r.argv, ["claude", "--permission-mode", "dontAsk", "--allowedTools", "Bash(dozchat:*)", "--resume", id])
        let c = MacPlace.restartArgv(argv, fresh: false, knownID: nil, transcriptExists: { _ in false }, hasConversation: true)
        XCTAssertEqual(c.how, .continued)
        XCTAssertFalse(c.argv.contains(argv[1]), "--continue resumes too: no prompt")
        // Never talked (its id has no transcript), fresh, or --print: the prompt is still its first turn.
        let s = MacPlace.restartArgv(argv, fresh: false, knownID: id, transcriptExists: { _ in false }, hasConversation: true)
        XCTAssertEqual(s.how, .sessionID(id))
        XCTAssertTrue(s.argv.contains(argv[1]))
        XCTAssertTrue(MacPlace.restartArgv(argv, fresh: true, knownID: id, transcriptExists: { _ in true }, hasConversation: true).argv.contains(argv[1]))
        let p = MacPlace.restartArgv(["claude", "-p", "hi", "--resume", id], fresh: false, knownID: nil, transcriptExists: { _ in true }, hasConversation: true)
        XCTAssertEqual(p.argv, ["claude", "-p", "hi", "--resume", id])
        // A prompt between flags, and after a list flag closed by another flag.
        let m = MacPlace.restartArgv(["claude", "--model", "opus", "Go.", "--add-dir", "/a", "/b", "--verbose", "--name", "w"],
                                     fresh: false, knownID: id, transcriptExists: { _ in true }, hasConversation: true)
        XCTAssertEqual(m.argv, ["claude", "--model", "opus", "--add-dir", "/a", "/b", "--verbose", "--name", "w", "--resume", id])
    }

    // MARK: 798 (D-F13) — a restart re-plans the allow-list, never a person's command

    func testARestartReplansAnOldFencedManagersAllowList() {
        let oldSkill = "/opt/homebrew/Cellar/doz-canary/0.60.13/libexec/doz/DozableKit_DozableKit.bundle/skills/chat-room-member/SKILL.md"
        let newSkill = "/opt/homebrew/opt/doz-canary/libexec/doz/DozableKit_DozableKit.bundle/skills/chat-room-member/SKILL.md"
        let stored = ["claude", "--model", "opus", "Read \(start) and do what it says.", "--permission-mode", "dontAsk",
                      "--allowedTools", "Bash(dozchat:*)", "Read(/\(start))", "Read(/\(oldSkill))"]
        let r = AgentLaunch.replannedArgv(stored, fenced: true, startFile: start, readFiles: [newSkill])
        XCTAssertEqual(r, ["claude", "--model", "opus", "Read \(start) and do what it says.", "--permission-mode", "dontAsk",
                           "--allowedTools", "Bash(dozchat:*)"] + WorkerLaunch.fencedAllowedTools + ["Read(/\(start))", "Read(/\(newSkill))"],
                       "every tool, START's rule and the skill at its stable path; the model, mode and prompt kept")
        XCTAssertFalse(r.contains { $0.contains("0.60.13") }, "the old keg is gone from it")
        // Planned twice: the same (nothing doubles).
        XCTAssertEqual(AgentLaunch.replannedArgv(r, fenced: true, startFile: start, readFiles: [newSkill]), r)
    }

    func testARestartKeepsTheWorkersOwnRulesNameBypassAndWhatFollows() {
        let stored = ["claude", "--name", "w-a", "Read \(start) and do what it says.", "--permission-mode", "bypassPermissions",
                      "--allowedTools", "Bash(dozchat:*)", "Bash", "Bash(make:*)", "Read(//data/notes.txt)", "Read(/\(start))", "--resume", "abc"]
        let r = AgentLaunch.replannedArgv(stored, fenced: true, startFile: start, readFiles: [])
        XCTAssertEqual(r, ["claude", "--name", "w-a", "Read \(start) and do what it says.", "--permission-mode", "bypassPermissions",
                           "--allowedTools", "Bash(dozchat:*)"] + WorkerLaunch.fencedAllowedTools
                       + ["Bash(make:*)", "Read(//data/notes.txt)", "Read(/\(start))", "--resume", "abc"])
    }

    func testAnUnfencedAgentGetsNoMoreTools() {
        let stored = ["claude", "--name", "ws", "Read \(start) and do what it says.", "--allowedTools", "Bash(dozchat:*)", "Read(/\(start))"]
        XCTAssertEqual(AgentLaunch.replannedArgv(stored, fenced: false, startFile: start, readFiles: ["/x/SKILL.md"]),
                       stored + ["Read(//x/SKILL.md)"])
    }

    func testAPersonsCommandIsNeverReplanned() {
        for argv in [["claude", "--continue"], ["codex", "resume", "--last"], ["/usr/bin/env", "FOO=1", "claude", "-p", "hi"], ["bash"]] {
            XCTAssertEqual(AgentLaunch.replannedArgv(argv, fenced: true, startFile: start, readFiles: ["/x/SKILL.md"]), argv)
        }
    }
}
