import Foundation
import XCTest
@testable import DozableHost

/// A workspace's No-fence workers' bypass end to end in the in-process core (`WorkspaceWorkerTests`' fakes: nothing opened):
/// off by default; `workspace-edit --worker-bypass on` then a No-fence Claude Code worker's launch argv bypasses, a Fenced
/// one's and Codex's do not; the restart's argv follows the record; an untrusted agent is refused turning it on and may turn
/// it off; a kept worker it raises is no longer kept; a trusted agent's change is in Done for you.
extension WorkspaceWorkerTests {
    func bypassEdit(_ c: HostCore, _ on: Bool, by who: Acting = .you) async throws -> WorkspaceDetail {
        var w = WorkspaceRequest(name: "demo")
        w.workerBypass = on
        return try await c.workspaceEdit(w, by: who)
    }

    func lastOrder(_ name: String) throws -> WorkerLaunchOrder {
        try XCTUnwrap(workers.orders.last { $0.name == name })
    }

    func testWorkerBypassIsOffByDefaultAndOnlyForNoFenceClaudeCodeWorkers() async throws {
        let c = await wcore()
        try await started(c)
        _ = try added(await wk(c, .workerAdd, "demo", "u0") { $0.isolation = "unfenced" })
        XCTAssertFalse(MacPlace.bypassesPermissions(try lastOrder("u0").plan.argv), "off by default")
        XCTAssertEqual(try record("demo")?.agents.first { $0.name == "u0" }?.permissionMode, "standard")

        let d = try await bypassEdit(c, true)
        XCTAssertEqual(d.defaults.workerBypass, true)
        XCTAssertTrue(d.notes?.contains { $0.hasPrefix("from its next start, each No-fence Claude Code worker of demo runs with its permissions bypassed") } == true, "\(d.notes ?? [])")
        XCTAssertTrue(d.notes?.contains("unchanged until their next start: u0") == true, "\(d.notes ?? [])")
        XCTAssertTrue(d.notes?.contains { $0.contains("worker answer demo NAME bypass") } == true)
        XCTAssertEqual(try record("demo")?.defaults.workerBypass, true)
        XCTAssertEqual(try WorkspaceStore(store: store).log("demo").last?.action, "worker-bypass-on")

        let a = try added(await wk(c, .workerAdd, "demo", "u1") { $0.isolation = "unfenced" })
        let argv = try lastOrder("u1").plan.argv
        XCTAssertTrue(MacPlace.bypassesPermissions(argv), "\(argv)")
        XCTAssertTrue(argv.contains("bypassPermissions"))
        XCTAssertTrue(a.notes?.contains { $0.hasPrefix("u1 starts with its permissions bypassed") } == true, "\(a.notes ?? [])")
        _ = try added(await wk(c, .workerAdd, "demo", "f1"))
        XCTAssertFalse(MacPlace.bypassesPermissions(try lastOrder("f1").plan.argv), "a Fenced worker is unchanged")
        XCTAssertTrue(try lastOrder("f1").plan.argv.contains("dontAsk"))
        _ = try added(await wk(c, .workerAdd, "demo", "x1") { $0.isolation = "unfenced"; $0.agent = "codex" })
        XCTAssertFalse(MacPlace.bypassesPermissions(try lastOrder("x1").plan.argv), "Codex is unchanged")

        // A restart follows the record: u0 (added while off) now bypasses; turned off, u1 asks again.
        let s0 = MacSessionRecord(argv: try lastOrder("u0").plan.argv, workdir: work.path, openedAt: Date())
        let r0 = await c.dozableAgentRelaunch("demo-u0", rec: s0)
        XCTAssertTrue(MacPlace.bypassesPermissions(try XCTUnwrap(r0).argv))
        _ = try await bypassEdit(c, false)
        let s1 = MacSessionRecord(argv: argv, workdir: work.path, openedAt: Date())
        let r1 = await c.dozableAgentRelaunch("demo-u1", rec: s1)
        XCTAssertFalse(MacPlace.bypassesPermissions(try XCTUnwrap(r1).argv))
        // A worker's own --permissions bypass is kept at its restart, off or on.
        _ = try added(await wk(c, .workerAdd, "demo", "u2") { $0.isolation = "unfenced"; $0.permissionMode = "bypass" })
        let s2 = MacSessionRecord(argv: try lastOrder("u2").plan.argv, workdir: work.path, openedAt: Date())
        let r2 = await c.dozableAgentRelaunch("demo-u2", rec: s2)
        XCTAssertTrue(MacPlace.bypassesPermissions(try XCTUnwrap(r2).argv))
    }

    func testWhoMayTurnTheWorkersBypassOnAndKeptWorkersAreLetGo() async throws {
        let c = await wcore()
        try await started(c)
        _ = try added(await wk(c, .workerAdd, "demo", "k1") { $0.isolation = "unfenced"; $0.keep = true })
        XCTAssertNotNil(try record("demo")?.agents.first { $0.name == "k1" }?.keep)
        // An agent that is not trusted: refused with rule 2's words, nothing written.
        do {
            _ = try await bypassEdit(c, true, by: .agent(workspace: "demo", name: "mira", trusted: false))
            XCTFail("an untrusted agent turned it on")
        } catch {
            let e = HostError.from(error)
            XCTAssertEqual(e.code, .notPermitted)
            XCTAssertEqual(e.message, "mira may not make demo's No-fence workers bypass their permissions: they act as you — only you, an agent that runs as you, or a trusted agent (superadmin) may")
        }
        XCTAssertNil(try record("demo")?.defaults.workerBypass)
        XCTAssertNotNil(try record("demo")?.agents.first { $0.name == "k1" }?.keep, "nothing changed")

        // A trusted agent may: its change is in Done for you, and the kept worker it raises is no longer kept.
        let d = try await bypassEdit(c, true, by: .agent(workspace: "demo", name: "diag", trusted: true))
        XCTAssertEqual(d.defaults.workerBypass, true)
        XCTAssertNil(try record("demo")?.agents.first { $0.name == "k1" }?.keep)
        XCTAssertTrue(d.notes?.contains { $0.hasPrefix("k1 is no longer kept: from its next start it bypasses its permissions") } == true, "\(d.notes ?? [])")
        let done = DoneForYou.read(store)
        XCTAssertEqual(done.first?.by, "diag (trusted) for you")
        XCTAssertEqual(done.first?.act, "made demo's No-fence Claude Code workers start with their permissions bypassed")
        XCTAssertEqual(done.first?.highImpact, true)

        // Off narrows: anyone allowed to edit may, nothing asked; nothing is unkept.
        _ = try await c.workspaceEdit({ var w = WorkspaceRequest(name: "demo"); w.keepAgents = ["k1"]; return w }())
        let off = try await bypassEdit(c, false, by: .agent(workspace: "demo", name: "mira", trusted: false))
        XCTAssertNil(off.defaults.workerBypass)
        XCTAssertNotNil(try record("demo")?.agents.first { $0.name == "k1" }?.keep, "turning it off clears no keep")
        // The owner, through the daemon's one entry (never gated).
        let m = await ws(c, .workspaceEdit, "demo") { $0.workerBypass = true }
        XCTAssertNil(m.error, m.error?.message ?? "")
        XCTAssertEqual(try record("demo")?.defaults.workerBypass, true)
    }
}
