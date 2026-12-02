import DozableChat
import Foundation
import XCTest
@testable import DozableHost

/// A workspace's No-fence Claude Code workers bypassing their permissions (`WorkspaceDefaults.workerBypass`, off by
/// default) — the pure rules: who it applies to, the argv of a new worker and of a restart, who may turn it on (rule 2),
/// what an edit needs as an agent's request, the record, the space file's key.
final class WorkerBypassTests: XCTestCase {
    let start = "/tmp/tok/start.md"

    func plan(_ iso: ManagerIsolation, agent: String = "claude-code", asked: String? = nil, workspaceBypass: Bool) throws -> [String] {
        let mode = WorkerBypass.launchMode(asked: asked, workspaceBypass: workspaceBypass, isolation: iso, agent: agent)
        return try WorkerLaunch.plan(isolation: iso, agent: agent, model: nil, bot: nil, startFile: start, pagePort: 7700,
                                     fingerprint: "000000000000", tokenFile: iso == .unfenced ? "/tmp/tok/token" : nil, name: "w1",
                                     shared: false, permissionMode: mode, session: "demo-w1").argv
    }

    func testOffByDefaultAndAnOldRecordReadsOff() throws {
        XCTAssertNil(WorkspaceDefaults().workerBypass)
        let old = Data(#"{"isolation":"fenced","network":"locked"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(WorkspaceDefaults.self, from: old).workerBypass, "a record written before it: off")
        let on = try JSONDecoder().decode(WorkspaceDefaults.self, from: try JSONEncoder().encode(WorkspaceDefaults(workerBypass: true)))
        XCTAssertEqual(on.workerBypass, true)
        // The worker's own ask is on its identity, and survives the identity/session split.
        var a = WorkspaceAgent(name: "w1", place: .macSession("demo-w1"), startedAt: Date(timeIntervalSince1970: 1_700_000_000), isolation: "unfenced")
        a.task = "t"
        a.permissionMode = "standard"
        let rec = WorkspaceRecord(name: "demo", createdAt: Date(timeIntervalSince1970: 1_700_000_000), brief: WorkspaceBrief(sha256: "", bytes: 0, updatedAt: Date(timeIntervalSince1970: 0)),
                                  folders: [], agents: [a])
        let back = try HostWire.decoder.decode(WorkspaceRecord.self, from: try HostWire.encoder.encode(rec))
        XCTAssertEqual(back.agents.first?.permissionMode, "standard")
        XCTAssertNil(back.defaults.workerBypass)
    }

    func testOnlyANoFenceClaudeCodeWorkersArgvChanges() throws {
        let bypass = WorkerBypass.flag
        func has(_ argv: [String]) -> Bool { MacPlace.bypassesPermissions(argv) }
        // Off: none bypasses (as before).
        XCTAssertFalse(has(try plan(.unfenced, workspaceBypass: false)))
        // On: the No-fence Claude Code worker's own argv carries Claude Code's flag, before its allow-list.
        let on = try plan(.unfenced, workspaceBypass: true)
        XCTAssertTrue(has(on), "\(on)")
        let i = try XCTUnwrap(on.firstIndex(of: bypass[0]))
        XCTAssertEqual(Array(on[i...(i + 1)]), bypass)
        XCTAssertLessThan(i, try XCTUnwrap(on.firstIndex(of: "--allowedTools")))
        XCTAssertEqual(on.filter { $0 == "--permission-mode" }.count, 1)
        // A Fenced worker is unchanged (it may use every tool already, under dontAsk); a Sandbox one too; Codex too.
        XCTAssertEqual(try plan(.fenced, workspaceBypass: true), try plan(.fenced, workspaceBypass: false))
        XCTAssertTrue(try plan(.fenced, workspaceBypass: true).contains("dontAsk"))
        XCTAssertEqual(try plan(.vm, workspaceBypass: true), try plan(.vm, workspaceBypass: false))
        XCTAssertEqual(try plan(.unfenced, agent: "codex", workspaceBypass: true), try plan(.unfenced, agent: "codex", workspaceBypass: false))
        XCTAssertFalse(WorkerBypass.applies(isolation: .unfenced, agent: "codex"))
        XCTAssertTrue(WorkerBypass.applies(isolation: .unfenced, agent: "anthropic/claude-code@2"))
        // Its own `--permissions bypass` is as before, whatever the workspace says.
        XCTAssertEqual(try plan(.unfenced, asked: "bypass", workspaceBypass: false), on)
        // The manager never: its plan takes no workspace setting at all.
        let manager = try ManagerLaunch.plan(isolation: .unfenced, agent: "claude-code", model: nil, bot: "gm", startFile: start, pagePort: 7700,
                                             fingerprint: "000000000000", tokenFile: "/tmp/tok/token", session: "demo-gm").argv
        XCTAssertFalse(has(manager))
    }

    func testARestartFollowsTheRecord() throws {
        let plain = try plan(.unfenced, workspaceBypass: false)
        let bypassed = try plan(.unfenced, workspaceBypass: true)
        // Following the workspace (`standard`): added when on, removed when off.
        XCTAssertEqual(WorkerBypass.relaunchArgv(plain, asked: "standard", workspaceBypass: true), bypassed)
        XCTAssertEqual(WorkerBypass.relaunchArgv(bypassed, asked: "standard", workspaceBypass: false), plain)
        XCTAssertEqual(WorkerBypass.relaunchArgv(bypassed, asked: "standard", workspaceBypass: true), bypassed, "on stays on")
        XCTAssertEqual(WorkerBypass.relaunchArgv(plain, asked: "standard", workspaceBypass: false), plain, "off stays off")
        // Its own bypass is kept, off or on.
        XCTAssertEqual(WorkerBypass.relaunchArgv(bypassed, asked: "bypass", workspaceBypass: false), bypassed)
        // A worker added before the setting: added when on, never removed (its own older ask is not told apart).
        XCTAssertEqual(WorkerBypass.relaunchArgv(plain, asked: nil, workspaceBypass: true), bypassed)
        XCTAssertEqual(WorkerBypass.relaunchArgv(bypassed, asked: nil, workspaceBypass: false), bypassed)
        // Not Claude Code, or not one Dozable made (no allow-list): unchanged.
        let codex = try plan(.unfenced, agent: "codex", workspaceBypass: false)
        XCTAssertEqual(WorkerBypass.relaunchArgv(codex, asked: "standard", workspaceBypass: true), codex)
        let person = ["claude", "--name", "x"]
        XCTAssertEqual(WorkerBypass.relaunchArgv(person, asked: "standard", workspaceBypass: true), person)
        // After the allow-list is planned again (the restart's order), the result is the same.
        let replanned = AgentLaunch.replannedArgv(plain, fenced: false, startFile: start, readFiles: [])
        XCTAssertTrue(MacPlace.bypassesPermissions(WorkerBypass.relaunchArgv(replanned, asked: "standard", workspaceBypass: true)))
    }

    func testWhoMayTurnItOn() {
        XCTAssertNil(ActingFor.workerBypassRefusal(.you, workspace: "demo", agentsActAsYou: true))
        XCTAssertNil(ActingFor.workerBypassRefusal(.you, workspace: "demo", agentsActAsYou: false), "the owner is never refused")
        XCTAssertNil(ActingFor.workerBypassRefusal(.agent(workspace: "demo", name: "diag", trusted: true), workspace: "demo", agentsActAsYou: false))
        XCTAssertNil(ActingFor.workerBypassRefusal(.runsAsYou("gm"), workspace: "demo", agentsActAsYou: true))
        XCTAssertEqual(ActingFor.workerBypassRefusal(.agent(workspace: "demo", name: "mira", trusted: false), workspace: "demo", agentsActAsYou: true),
                       "mira may not make demo's No-fence workers bypass their permissions: they act as you — only you, an agent that runs as you, or a trusted agent (superadmin) may")
        XCTAssertTrue(ActingFor.workerBypassRefusal(.claudeCode(nil), workspace: "demo", agentsActAsYou: false)?
            .hasPrefix("an agent acting as you (trust.agents_act_as_you is off) may not") == true)
        // The same ceiling as keeping a No-fence, bypassed agent.
        for who in [Acting.you, .runsAsYou("gm"), .claudeCode(nil), .agent(workspace: "d", name: "x", trusted: false), .agent(workspace: "d", name: "x", trusted: true)] {
            for on in [true, false] {
                XCTAssertEqual(ActingFor.workerBypassRefusal(who, workspace: "d", agentsActAsYou: on) == nil,
                               ActingFor.keepRefusal(who, agent: "a", fenced: false, bypass: true, agentsActAsYou: on) == nil, "\(who) \(on)")
            }
        }
    }

    func testAnAgentsEditNeedsWhatStartingAnAgentAsYouNeeds() {
        var e = HostRequest(.workspaceEdit)
        e.workspaceRequest = WorkspaceRequest(name: "demo")
        e.workspaceRequest?.workerBypass = true
        XCTAssertEqual(ActionClasses.classify(e), .needs(["isolation.unfenced"], .workspace("demo")))
        e.workspaceRequest?.workerBypass = false
        XCTAssertEqual(ActionClasses.classify(e), .needs(["worker.stop"], .workspace("demo")), "off narrows: a worker change")
        e.workspaceRequest?.workerBypass = nil
        XCTAssertEqual(ActionClasses.classify(e), .dozableOwn)
    }

    func testTheSpaceFilesKey() {
        let doc: JValue = .object([JMember(SpaceDozable.key, .object([JMember("workers", .object([JMember("bypass", .bool(true))]))]))])
        XCTAssertEqual(SpaceDozable.workerBypass(doc), true)
        XCTAssertNil(SpaceDozable.workerBypass(.object([])))
        XCTAssertTrue(SpaceDozable.Place.top.dozableKeys.contains("workers"))
        XCTAssertTrue(SpacePicture.unreadTopKeys.contains("workers"), "the picture's renderer does not read it")
        var rec = WorkspaceRecord(name: "s", createdAt: Date(), brief: WorkspaceBrief(sha256: "", bytes: 0, updatedAt: Date()), folders: [])
        var i = SpaceIntent(space: "s", title: "s", owner: "you", brief: "", archive: .init("on", "the default"))
        XCTAssertNil(SpaceUp.workerBypassChange(rec, i))
        i.workerBypass = .init("on", "space.yaml:4")
        XCTAssertEqual(SpaceUp.workerBypassChange(rec, i), "No-fence workers' bypassed permissions off → on (space.yaml:4)")
        rec.defaults.workerBypass = true
        XCTAssertNil(SpaceUp.workerBypassChange(rec, i))
        i.workerBypass = nil
        XCTAssertEqual(SpaceUp.workerBypassChange(rec, i), "No-fence workers' bypassed permissions on → off")
    }
}
