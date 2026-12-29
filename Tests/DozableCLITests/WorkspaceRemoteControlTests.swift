import DozableChat
import DozableKit
import Foundation
import XCTest
@testable import DozableHost
@testable import DozableCLI

/// 928 (owner, 2026-12-29: "make this configurable — default workspace managers and workers get RC ON by default"): a
/// workspace's manager and workers on this Mac get Remote Control at launch when `agent.workspace_remote_control` AND their
/// program's own setting are on; a space file's explicit `remote_control` wins either way; every other session follows its
/// program's setting alone. The launch is `HostCore.macPreTrust` (every start and restart, fenced and not); the decision
/// `LaunchRemoteControl.decide`; the space file's value travels in `worker-add`'s request onto the agent's record.
final class WorkspaceRemoteControlTests: XCTestCase {
    var root: URL!
    var store: DozableStore { DozableStore(root: root.appendingPathComponent("store")) }
    static let variables = ["DOZ_AGENT_WORKSPACE_REMOTE_CONTROL", "DOZ_AGENT_CLAUDE_REMOTE_CONTROL", "DOZ_AGENT_AGY_REMOTE_CONTROL"]

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/doz-wrc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for v in Self.variables { unsetenv(v) }
    }

    override func tearDownWithError() throws {
        for v in Self.variables { unsetenv(v) }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: the decision and the setting

    func testTheDecision() {
        typealias D = LaunchRemoteControl
        // Any other session: its program's own setting, whatever the workspace setting says.
        XCTAssertTrue(D.decide(program: true, workspaceAgent: false, workspace: false, explicit: nil))
        XCTAssertFalse(D.decide(program: false, workspaceAgent: false, workspace: true, explicit: nil))
        XCTAssertFalse(D.decide(program: false, workspaceAgent: false, workspace: true, explicit: true), "an explicit value is a workspace agent's only")
        // A workspace's manager or worker: both settings.
        XCTAssertTrue(D.decide(program: true, workspaceAgent: true, workspace: true, explicit: nil))
        XCTAssertFalse(D.decide(program: true, workspaceAgent: true, workspace: false, explicit: nil))
        XCTAssertFalse(D.decide(program: false, workspaceAgent: true, workspace: true, explicit: nil), "a program's setting off is off everywhere")
        // Its space file's own value wins.
        XCTAssertTrue(D.decide(program: false, workspaceAgent: true, workspace: false, explicit: true))
        XCTAssertFalse(D.decide(program: true, workspaceAgent: true, workspace: true, explicit: false))
    }

    func testTheSetting() throws {
        XCTAssertEqual(SettingKey.agentWorkspaceRemoteControl, "agent.workspace_remote_control")
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.agentWorkspaceRemoteControl })
        XCTAssertEqual(d.defaultValue, .bool(true), "on by default (the owner)")
        XCTAssertEqual(d.environment, "DOZ_AGENT_WORKSPACE_REMOTE_CONTROL")
        XCTAssertEqual(d.applies, .nextSession)
        XCTAssertTrue(d.summary.contains("space file's remote_control wins"), d.summary)
        XCTAssertTrue(DozableSettings.load(environment: [:]).bool(SettingKey.agentWorkspaceRemoteControl))
        XCTAssertFalse(DozableSettings.load(environment: ["DOZ_AGENT_WORKSPACE_REMOTE_CONTROL": "false"]).bool(SettingKey.agentWorkspaceRemoteControl))
        XCTAssertTrue(DozableSettings.render(values: [:]).contains("workspace_remote_control = true"), "listed in doz.toml with its default")
    }

    // MARK: the launch (every start and restart goes through macPreTrust)

    func core() -> HostCore {
        HostCore(store: store, readOnly: false, version: "t", services: .forHost(environment: ["DOZ_TEST_CREDENTIALS": "memory"]),
                 newStoreDefaultAccount: "none")
    }

    /// A workspace with a manager, three workers (one says nothing, one `remote_control: false`, one `true`) and an adopted
    /// agent (the person's own session: its program's setting alone).
    func writeWorkspace() throws {
        var rec = WorkspaceRecord(name: "w", createdAt: Date(), brief: WorkspaceBrief(sha256: "", bytes: 0, updatedAt: Date()), folders: [], rooms: [])
        rec.agents.append(WorkspaceAgent(name: "gm", role: "manager", place: .macSession("w-gm"), startedAt: Date(), bot: "gm", isolation: "fenced"))
        for (name, rc) in [("bot1", nil), ("off", false), ("on", true)] as [(String, Bool?)] {
            var a = WorkspaceAgent(name: name, role: "worker", place: .macSession("w-" + name), startedAt: Date(), isolation: "unfenced")
            a.task = "a task"
            a.remoteControl = rc
            rec.agents.append(a)
        }
        rec.agents.append(WorkspaceAgent(name: "held", place: .macSession("w-held"), startedAt: Date()))
        try WorkspaceStore(store: store).write(rec)
    }

    func launched(_ c: HostCore, _ s: String, _ argv: [String], fenced: Bool, workspaceAgent: Bool) async -> Bool {
        // No folder: no pre-trust (nothing of the Mac's is read or written) — the launch settings alone.
        let r = await c.macPreTrust(session: s, workdir: nil, argv: argv, fenced: fenced, who: .you, workspaceAgent: workspaceAgent)
        return AgentHousekeeping.asksRemoteControl(r.argv ?? [])
    }

    static let claude = ["claude", "--name", "x"]
    static let agy = ["agy", "--dangerously-skip-permissions"]

    /// What a launch can turn on: everything but a fenced Claude Code, whose login Claude Code gives no Remote Control.
    static func can(_ argv: [String], fenced: Bool) -> Bool { !(fenced && argv[0] == "claude") }

    func testByDefaultManagersAndWorkersGetIt() async throws {
        try writeWorkspace()
        let c = core()
        for fenced in [true, false] {
            for argv in [Self.claude, Self.agy] {
                let what = "\(argv[0]) fenced=\(fenced)", can = Self.can(argv, fenced: fenced)
                let gm = await launched(c, "w-gm", argv, fenced: fenced, workspaceAgent: true)
                XCTAssertEqual(gm, can, "the manager: \(what)")
                let w = await launched(c, "w-bot1", argv, fenced: fenced, workspaceAgent: true)
                XCTAssertEqual(w, can, "a worker: \(what)")
                let free = await launched(c, "solo", argv, fenced: fenced, workspaceAgent: false)
                XCTAssertEqual(free, can, "a held session: \(what)")
                let off = await launched(c, "w-off", argv, fenced: fenced, workspaceAgent: true)
                XCTAssertFalse(off, "its space file says remote_control: false: \(what)")
            }
        }
        // A command that asks already is never given it twice.
        let r = await c.macPreTrust(session: "w-bot1", workdir: nil, argv: ["claude", "--remote-control"], who: .you, workspaceAgent: true)
        XCTAssertEqual(r.argv?.filter { $0 == "--remote-control" }.count, 1)
        // Codex has no Remote Control of its own: nothing added.
        let codex = await c.macPreTrust(session: "w-bot1", workdir: nil, argv: ["codex"], who: .you, workspaceAgent: true)
        XCTAssertEqual(codex.argv, ["codex"])
    }

    func testTheWorkspaceSettingOffLeavesThemOutButNotOtherSessions() async throws {
        setenv("DOZ_AGENT_WORKSPACE_REMOTE_CONTROL", "false", 1)
        try writeWorkspace()
        let c = core()
        for fenced in [true, false] {
            for argv in [Self.claude, Self.agy] {
                let what = "\(argv[0]) fenced=\(fenced)", can = Self.can(argv, fenced: fenced)
                let gm = await launched(c, "w-gm", argv, fenced: fenced, workspaceAgent: true)
                XCTAssertFalse(gm, "the manager: \(what)")
                let w = await launched(c, "w-bot1", argv, fenced: fenced, workspaceAgent: true)
                XCTAssertFalse(w, "a worker: \(what)")
                let on = await launched(c, "w-on", argv, fenced: fenced, workspaceAgent: true)
                XCTAssertEqual(on, can, "its space file says remote_control: true — it wins (where it can): \(what)")
                let free = await launched(c, "solo", argv, fenced: fenced, workspaceAgent: false)
                XCTAssertEqual(free, can, "a held session follows its program's setting: \(what)")
            }
        }
    }

    func testAProgramsSettingOffIsOffForItsWorkspaceAgentsToo() async throws {
        setenv("DOZ_AGENT_CLAUDE_REMOTE_CONTROL", "false", 1)
        try writeWorkspace()
        let c = core()
        let claudeWorker = await launched(c, "w-bot1", Self.claude, fenced: false, workspaceAgent: true)
        XCTAssertFalse(claudeWorker)
        let claudeHeld = await launched(c, "solo", Self.claude, fenced: false, workspaceAgent: false)
        XCTAssertFalse(claudeHeld)
        let agyWorker = await launched(c, "w-bot1", Self.agy, fenced: true, workspaceAgent: true)
        XCTAssertTrue(agyWorker, "agy's own setting is still on")
        let explicit = await launched(c, "w-on", Self.claude, fenced: false, workspaceAgent: true)
        XCTAssertTrue(explicit, "its space file's true still wins")
        // An adopted agent is the person's own session: never a workspace's value (it has none).
        let held = await c.workspaceRemoteControl(session: "w-held")
        XCTAssertNil(held)
        let on = await c.workspaceRemoteControl(session: "w-on")
        XCTAssertEqual(on, true)
    }

    /// A fenced Claude Code gets this Mac's login as `CLAUDE_CODE_OAUTH_TOKEN`, which Claude Code counts as inference-only (no
    /// Remote Control): the launch never adds it (it would never connect), the start says why, and the fence's quiet switch stays on. Its own command's
    /// `--remote-control` is its own (kept, and then not quiet). `-p` and a subcommand get nothing said.
    func testAFencedClaudeIsNotGivenItAndIsToldWhy() async throws {
        try writeWorkspace()
        let c = core()
        for (s, ws) in [("w-bot1", true), ("w-on", true), ("solo", false)] {
            let r = await c.macPreTrust(session: s, workdir: nil, argv: Self.claude, fenced: true, who: .you, workspaceAgent: ws)
            XCTAssertEqual(r.argv, Self.claude, s)
            XCTAssertTrue(r.note?.contains("Remote Control not turned on: a fenced Claude Code signs in with this Mac's own login") == true, "\(s): \(r.note ?? "nil")")
            XCTAssertEqual(AgentHousekeeping.quiet([:], argv: r.argv ?? [])[AgentHousekeeping.quietVariable], "1", "\(s): quiet")
        }
        let own = await c.macPreTrust(session: "solo", workdir: nil, argv: ["claude", "--remote-control"], fenced: true, who: .you)
        XCTAssertEqual(own.argv, ["claude", "--remote-control"], "its own flag is kept")
        XCTAssertNil(own.note)
        XCTAssertNil(AgentHousekeeping.quiet([:], argv: own.argv ?? [])[AgentHousekeeping.quietVariable])
        let p = await c.macPreTrust(session: "solo", workdir: nil, argv: ["claude", "-p", "x"], fenced: true, who: .you)
        XCTAssertNil(p.note, "nothing would have been added: nothing said")
        // Not fenced: added, nothing said; a fenced agy: added.
        let unf = await c.macPreTrust(session: "solo", workdir: nil, argv: Self.claude, fenced: false, who: .you)
        XCTAssertEqual(unf.argv, Self.claude + ["--remote-control"])
        XCTAssertNil(unf.note)
        XCTAssertNil(LaunchRemoteControl.notInFence(AntigravityAgent(), fenced: true))
        XCTAssertNil(LaunchRemoteControl.notInFence(ClaudeCodeAgent(), fenced: false))
    }

    // MARK: the record and the space file

    func testTheRecordKeepsItsValue() throws {
        try writeWorkspace()
        let rec = try XCTUnwrap(try WorkspaceStore(store: store).read("w"))
        XCTAssertEqual(rec.agents.first { $0.name == "on" }?.remoteControl, true)
        XCTAssertEqual(rec.agents.first { $0.name == "off" }?.remoteControl, false)
        XCTAssertNil(rec.agents.first { $0.name == "bot1" }?.remoteControl)
        // On the identity — written only when said.
        let text = try String(contentsOf: URL(fileURLWithPath: WorkspaceStore(store: store).folder("w") + "/workspace.json"), encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "\"remoteControl\"").count - 1, 2, text)
    }

    let loc0 = SpaceLocator(sources: [], origins: [:])

    func intent(_ yaml: String) throws -> SpaceIntent {
        let (doc, lines, parse) = SpaceResolver.parse(yaml, name: "t.space.yaml")
        XCTAssertTrue(parse.isEmpty, parse.map(\.text).joined(separator: "\n"))
        let loc = SpaceLocator(sources: [SpaceSource(path: "/x/t.space.yaml", name: "t.space.yaml", kind: "space", sha256: "")], origins: lines)
        let (p, m) = SpaceValidator.checkMerged(doc ?? .object([]), loc)
        XCTAssertEqual(p.filter(\.isError).map(\.text), [])
        return SpaceIntent.compile(try XCTUnwrap(m), doc ?? .object([]), loc0)
    }

    func testASpaceFilesValueIsAppliedOnThisMacAndCarriedToTheWorker() throws {
        let v31 = "doz: space/3.1\nspace: app\nowner: ada\nbrief: B.md\n"
        let i = try intent(v31 + "agents:\n  a: { prompt: x, remote_control: true }\n  b: { prompt: x, remote_control: false }\n  c: { prompt: x }\n")
        XCTAssertEqual(i.agents.first { $0.name == "a" }?.remoteControl?.value, "on")
        XCTAssertEqual(i.agents.first { $0.name == "b" }?.remoteControl?.value, "off")
        XCTAssertNil(i.agents.first { $0.name == "c" }?.remoteControl)
        XCTAssertFalse(i.notes.contains { $0.contains("Remote Control") && $0.contains("not applied") }, "\(i.notes)")
        let home = NSHomeDirectory()
        let p = SpaceUp.plan(i, facts: SpaceFacts(known: true, home: home, projectsDir: home + "/doz-workspaces", owner: "ada", chatOn: true),
                             specSHA: "x", sources: [])
        let adds = Dictionary(uniqueKeysWithValues: p.steps.filter { $0.kind == "worker-add" }.map { ($0.subject, $0) })
        XCTAssertEqual(adds["agent a"]?.worker?.remoteControl, true)
        XCTAssertEqual(adds["agent b"]?.worker?.remoteControl, false)
        XCTAssertNil(adds["agent c"]?.worker?.remoteControl, "not written: the settings decide")
        XCTAssertTrue(adds["agent a"]?.text.contains("Remote Control on") == true, adds["agent a"]?.text ?? "")
        XCTAssertTrue(adds["agent b"]?.text.contains("Remote Control off") == true, adds["agent b"]?.text ?? "")
        // The plan's sha follows it: a file that turns it off is a different plan.
        let j = try intent(v31 + "agents:\n  a: { prompt: x, remote_control: false }\n  b: { prompt: x, remote_control: false }\n  c: { prompt: x }\n")
        let q = SpaceUp.plan(j, facts: SpaceFacts(known: true, home: home, projectsDir: home + "/doz-workspaces", owner: "ada", chatOn: true),
                             specSHA: "x", sources: [])
        XCTAssertNotEqual(p.sha, q.sha)
    }

    func testASandboxAgentsValueIsNotedNotApplied() throws {
        let v31 = "doz: space/3.1\nspace: app\nowner: ada\nbrief: B.md\n"
        let i = try intent(v31 + "sandboxes:\n  build: { image: claude-code }\nagents:\n  b: { kind: claude-code, where: \"sandbox:build\", remote_control: true }\n")
        XCTAssertTrue(i.notes.contains { $0.contains("Remote Control on") && $0.contains("not applied in this version") }, "\(i.notes)")
    }
}
