import DozableChat
import Foundation
import XCTest
@testable import DozableHost
@testable import DozableCLI

/// 791e: lasting folders, upped from a space/3.2 file in an in-process daemon core (the lifecycle's fakes; a scratch store
/// and projects folder): `home: true` makes the agent's own folder once (0700, under the workspace's folder, recorded as
/// made) and puts it read-write in its fence; its own `folders:` and a `worktrees: allow` repo's worktree folder go there
/// too; a second up keeps the same folder; Dozable never runs git in any of them (no program is started to make them).
extension WorkspaceLifecycleHostTests {
    func testHomeAndAnAgentsOwnFoldersAreInItsFence() async throws {
        try await withBriefHome {
            let c = await lcore()
            let dir = root.appendingPathComponent("spaces-lf")
            let repo = root.appendingPathComponent("work-lf/app").resolvingSymlinksInPath()
            let clone = root.appendingPathComponent("work-lf/ana-clone").resolvingSymlinksInPath()
            for d in [dir, repo, clone] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
            try "Make the thing.\n".write(to: dir.appendingPathComponent("BRIEF.md"), atomically: true, encoding: .utf8)
            let file = dir.appendingPathComponent("lf.workspace.yaml")
            try """
            doz: space/3.2
            space: lf
            brief: BRIEF.md
            owner: ada
            chat:
              rooms:
                lf: { main: true, members: [owner] }
            folders:
              app: { external: \(repo.path), main: true, worktrees: allow }
              mine: { external: \(clone.path) }
            agents:
              ana: { kind: claude-code, isolation: fenced, prompt: work, home: true, folders: [mine] }
            """.write(to: file, atomically: true, encoding: .utf8)
            let r = SpaceResolver().resolve(file.path)
            let (problems, model) = r.check()
            XCTAssertFalse(problems.contains(where: \.isError), problems.map(\.text).joined(separator: "\n"))
            let q = r.request(profiles: [], brief: spaceBriefLook(try XCTUnwrap(model).brief, file: r.file))
            let plan = try await spacePlanned(c, q)
            let step = try XCTUnwrap(plan.steps.first { $0.subject == "agent ana" })
            XCTAssertTrue(step.text.contains("/lf/agents/ana (kept)") && step.text.contains("its own folders mine"), step.text)
            let done = try acted(try await spaceUpAct(c, q))
            XCTAssertTrue(done.ok, done.results.map { "\($0.status) \($0.text)" }.joined(separator: " | "))
            let home = HostCore.realFolderPath(Workspace.defaultPath(name: "lf")) + "/agents/ana"
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: home, isDirectory: &isDir) && isDir.boolValue, home)
            let mode = (try FileManager.default.attributesOfItem(atPath: home)[.posixPermissions] as? NSNumber)?.intValue ?? 0
            XCTAssertEqual(mode & 0o777, 0o700)
            XCTAssertTrue(try XCTUnwrap(record("lf")).madeFolders.contains(home), "recorded as made: binned only by binDecision")
            let o = try XCTUnwrap(workers.orders.last { $0.name == "ana" })
            let write = o.placeFence?.write ?? []
            XCTAssertTrue(write.contains(home), "\(write)")
            XCTAssertTrue(write.contains(WorkspaceStore.resolved(clone.path)), "its own folder: \(write)")
            XCTAssertTrue(write.contains(WorkspaceStore.resolved(repo.path) + "-worktrees"), "the repo's worktrees beside it: \(write)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: repo.path + "-worktrees"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: repo.path + "/.git"), "nothing ran git: no repository was made")
            // A file in its home outlives the next up.
            try "kept\n".write(toFile: home + "/note.txt", atomically: true, encoding: .utf8)
            _ = try acted(try await spaceUpAct(c, try { let r = SpaceResolver().resolve(file.path); return r.request(profiles: [], brief: spaceBriefLook(r.check().model?.brief ?? "", file: r.file)) }()))
            XCTAssertEqual(try String(contentsOfFile: home + "/note.txt", encoding: .utf8), "kept\n")
        }
    }

    /// 791e: a space file's owned service is planned (no longer refused): a `service` step, Fenced, its folder and port.
    func testAnOwnedServiceIsPlanned() async throws {
        try await withBriefHome {
            let c = await lcore()
            let s = try spaceFiles("svp", agents: "  w1: { kind: claude-code, prompt: x }", extra: """
            folders:
              site: {}
            services:
              docs: { command: python3 -m http.server 4100, folder: site, ports: [4100], health: { http: "http://127.0.0.1:4100/" } }
            """)
            let plan = try await spacePlanned(c, try spaceRequest(s))
            XCTAssertTrue(plan.refusals.isEmpty, "\(plan.refusals)")
            let step = try XCTUnwrap(plan.steps.first { $0.kind == "service" })
            XCTAssertEqual(step.subject, "service docs")
            XCTAssertEqual(step.text, "start the service docs, Fenced, kept running, from the folder site, on port 4100 (health http:/)")
            XCTAssertEqual(step.service?.command, ["/bin/sh", "-c", "python3 -m http.server 4100"])
            XCTAssertEqual(step.op, HostOp.serviceAdd.rawValue)
            XCTAssertEqual(step.lifetime, "run", "a runs space's service lives with the run")
        }
    }
}
