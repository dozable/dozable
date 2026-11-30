import Foundation
import XCTest
import DozableKit
@testable import DozableHost

/// 791m: an agent's health in one row (`doz worker status`, `worker ls --health`, `sessions status`): its state, kept,
/// restarts and last exit, last line, what was lost, its conversation and display name, what it waits for, and the fix
/// with the exact command — the manager's or the owner's to act on; problems first.
final class AgentStatusTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func row(_ s: String, ended: Bool = false, gone: Bool? = nil) -> SessionRow {
        var r = SessionRow(SessionInfo(name: s, pid: ended ? nil : 812, command: "claude"))
        r.ended = ended
        r.exitCode = ended ? 137 : nil
        r.gone = gone
        return r
    }

    func record(_ argv: [String] = ["claude", "--name", "Ed"], keep: MacKeep? = nil) -> MacSessionRecord {
        var r = MacSessionRecord(argv: argv, workdir: "/Users/ada/work", openedAt: t0)
        r.claudeSessionID = "f6c9a1d2-0000-4000-8000-000000000001"
        r.keep = keep
        return r
    }

    func testARunningAgentIsNoProblem() {
        let s = AgentStatusRules.status(name: "ed", workspace: "team", role: "worker", session: "team-ed", row: row("team-ed"), record: record(), command: "doz")
        XCTAssertEqual(s.state, "running")
        XCTAssertFalse(s.problem)
        XCTAssertEqual(s.conversation, "f6c9a1d2-0000-4000-8000-000000000001")
        XCTAssertEqual(s.displayName, "Ed", "its display name is the --name in its command")
        XCTAssertNil(s.fix)
        XCTAssertEqual(s.pid, 812)
    }

    func testStoppedRestartingIsTheManagersWithTheCommand() {
        var k = MacKeep(since: t0)
        k.stoppedAt = t0; k.stoppedWhy = "stopped restarting after 5 restarts in 4 min"; k.total = 5; k.lastExit = 1
        k.lastLine = "Error: unknown option --resum"; k.lost = "lost: the turn in progress"
        let s = AgentStatusRules.status(name: "ed", workspace: "team", role: "worker", session: "team-ed", row: row("team-ed", ended: true), record: record(keep: k), command: "doz-dev")
        XCTAssertEqual(s.state, "stopped-restarting")
        XCTAssertTrue(s.problem)
        XCTAssertEqual(s.who, "manager")
        XCTAssertTrue(s.fix?.contains("doz-dev sessions restart @mac team-ed") == true, s.fix ?? "")
        XCTAssertEqual(s.restarts, 5)
        XCTAssertEqual(s.lastExit, 1)
        XCTAssertEqual(s.lastLine, "Error: unknown option --resum")
        let d = AgentStatusRules.detail(s)
        for want in ["ed of team — stopped-restarting", "last line: Error: unknown option --resum", "lost: lost: the turn in progress",
                     "conversation: f6c9a1d2", "fix (manager): "] { XCTAssertTrue(d.contains(want), "\(want) — \(d)") }
    }

    func testWaitingForConsentIsTheOwners() {
        var k = MacKeep(since: t0)
        k.waiting = "consent"; k.waitingWhy = "stopped: restarting it needs your consent (doz sessions consent @mac team-ed --start-at-login)"
        let s = AgentStatusRules.status(name: "ed", workspace: "team", role: "worker", session: "team-ed", row: row("team-ed", ended: true), record: record(keep: k), command: "doz")
        XCTAssertEqual(s.state, "waiting")
        XCTAssertEqual(s.waiting, "consent")
        XCTAssertEqual(s.who, "owner", "consent stays the owner's: the manager escalates with the exact command")
        XCTAssertTrue(s.fix?.contains("doz sessions consent @mac team-ed --start-at-login") == true)
    }

    func testAnAgentLeftInAnOldLoginAndOneThatIsGone() {
        var old = row("team-ed")
        old.oldLogin = true
        XCTAssertEqual(AgentStatusRules.status(name: "ed", workspace: "team", role: nil, session: "team-ed", row: old, record: record(), command: "doz").state, "old-login")
        let gone = AgentStatusRules.status(name: "ed", workspace: "team", role: nil, session: "team-ed", row: nil, record: record(), command: "doz")
        XCTAssertEqual(gone.state, "gone")
        XCTAssertTrue(gone.fix?.hasPrefix("restart it (its conversation is resumed)") == true)
        XCTAssertFalse(gone.kept)
    }

    func testProblemsFirst() {
        let ok = AgentStatus(name: "a", workspace: "w", role: nil, place: "mac:w-a", state: "running", problem: false, kept: true)
        let bad = AgentStatus(name: "z", workspace: "w", role: nil, place: "mac:w-z", state: "ended", problem: true, kept: true)
        XCTAssertEqual(AgentStatusRules.ordered([ok, bad]).map(\.name), ["z", "a"])
        XCTAssertNil(AgentStatusRules.displayName(["claude"]))
        XCTAssertEqual(AgentStatusRules.displayName(["claude", "--name=Town"]), "Town")
    }
}
