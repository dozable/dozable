import DozableChat
import Foundation
import XCTest
@testable import DozableKit
@testable import DozableHost
@testable import DozableCLI

/// Workspace groups, one level on one Mac, in an in-process daemon core (scratch store, memory keychain, a fake chat server —
/// nothing started, no VM). The peer's rows: G1 (a Fenced group manager, no superadmin, said in words), G2 (one group at a
/// time, naming the first), G3/G5 (the seats in each main room, the group room, who watches each member), G4 (the seat's
/// reads pass the gate, a write outside it is refused), G6 (a member with no manager: its "manager" notices reach the group
/// manager), G7 (a group grant, a workspace grant overriding it), G8 (superadmin: never an agent's token; a No-fence agent's
/// recorded as such), G9 (a member's own life untouched), G18 (an agent made from a conversation as the manager, its
/// session kept); and the store's rules (an unknown field kept, a member renamed or deleted followed).
final class WorkspaceGroupTests: BotTestCase {
    /// 799: an external manager's program, from what its live session runs (the group's drawing gives it that body).
    func testAnAgentsProgramFromItsCommand() {
        XCTAssertEqual(HostCore.agentProgram(["/opt/homebrew/bin/claude", "--name", "lia"]), "claude-code")
        XCTAssertEqual(HostCore.agentProgram(["/usr/bin/env", "A=1", "codex", "--yolo"]), "codex")
        XCTAssertEqual(HostCore.agentProgram(["cursor-agent"]), "cursor")
        XCTAssertEqual(HostCore.agentProgram(["grok"]), "grok")
        XCTAssertNil(HostCore.agentProgram(["/bin/zsh", "-l"]))
        XCTAssertNil(HostCore.agentProgram([]))
    }

    final class Chat: WorkspaceChat, @unchecked Sendable {
        let lock = NSLock()
        var roomSet: Set<String> = ["general"]
        var roomMembers: [String: Set<String>] = [:]
        var log: [String] = []
        func readiness() async -> WorkspaceChatReadiness { .ready }
        func rooms() throws -> Set<String> { lock.withLock { roomSet } }
        func makeRoom(_ name: String) throws { lock.withLock { _ = roomSet.insert(name); log.append("room \(name)") } }
        func post(room: String, content: String) throws { lock.withLock { log.append("post \(room)") } }
        func posts(_ room: String) -> Int { lock.withLock { log.filter { $0 == "post \(room)" }.count } }
        func invite(room: String, name: String) throws -> Bool {
            lock.withLock {
                let new = roomMembers[room, default: []].insert(name).inserted
                if new { log.append("invite \(name) \(room)") }
                return new
            }
        }
        func removeFromRoom(room: String, name: String) throws -> Bool {
            lock.withLock {
                let had = roomMembers[room]?.remove(name) != nil
                if had { log.append("remove \(name) \(room)") }
                return had
            }
        }
        func members(room: String) throws -> [String]? { lock.withLock { roomMembers[room].map { $0.sorted() } } }
        func has(_ room: String, _ name: String) -> Bool { lock.withLock { roomMembers[room]?.contains(name) == true } }
        var controls: [(String, JValue)] = []
        func control(_ field: String, _ body: JValue) async throws -> JValue { lock.withLock { controls.append((field, body)) }; return .null }
    }

    var wchat: Chat!

    override func setUpWithError() throws {
        try super.setUpWithError()
        wchat = Chat()
    }

    func gcore() async -> HostCore {
        let c = await core()
        await c.setWorkspaceChat(wchat)
        return c
    }

    func group(_ c: HostCore, _ op: HostOp, _ name: String?, _ edit: (inout GroupRequest) -> Void = { _ in }) async -> HostMessage {
        var q = GroupRequest(name: name)
        edit(&q)
        var r = HostRequest(op)
        r.group = q
        return await c.handle(r)
    }

    func detail(_ m: HostMessage, file: StaticString = #filePath, line: UInt = #line) throws -> GroupDetail {
        XCTAssertNil(m.error, m.error?.message ?? "", file: file, line: line)
        return try XCTUnwrap(m.result, file: file, line: line).decode(GroupDetail.self)
    }

    func newBot(_ c: HostCore, _ name: String, isolation: String = "fenced") async throws {
        _ = try change(await ask(c, .botNew, name) { $0.agent = "claude-code"; $0.isolation = isolation; $0.deliver = "poll" })
    }

    func newWorkspace(_ c: HostCore, _ name: String, manager: String? = nil) async throws {
        let folder = root.appendingPathComponent("work-" + name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var w = WorkspaceRequest(name: name)
        w.brief = "Work on \(name).\n"
        w.folders = [WorkspaceFolder(path: WorkspaceStore.resolved(folder.path))]
        w.manager = manager
        var r = HostRequest(.workspaceNew)
        r.workspaceRequest = w
        let m = await c.handle(r)
        XCTAssertNil(m.error, m.error?.message ?? "")
    }

    /// The studio: engine (managed by isodiag), town and switch (no manager), gm the group manager.
    func studio(_ c: HostCore, gmIsolation: String = "fenced", before: (() -> Void)? = nil) async throws -> GroupDetail {
        try await newBot(c, "gm", isolation: gmIsolation)
        try await newBot(c, "isodiag")
        try await newWorkspace(c, "engine", manager: "isodiag")
        try await newWorkspace(c, "town")
        try await newWorkspace(c, "switch")
        before?()
        return try detail(await group(c, .groupNew, "studio") { $0.manager = "gm"; $0.members = ["engine", "town", "switch"]; $0.confirmed = gmIsolation == "unfenced" ? true : nil })
    }

    func recordBytes(_ n: String) -> Data? { try? Data(contentsOf: URL(fileURLWithPath: WorkspaceStore(store: store).folder(n) + "/workspace.json")) }

    // MARK: G1, G2

    func testG1_AFencedGroupManagerWithNoSuperadminSaidInWords() async throws {
        let c = await gcore()
        let d = try await studio(c)
        let m = try XCTUnwrap(d.manager)
        XCTAssertEqual(m.name, "gm")
        XCTAssertEqual(m.isolation, "fenced")
        XCTAssertEqual(m.isolationWords, "Fenced")
        XCTAssertFalse(m.trusted)
        XCTAssertEqual(m.roleWords, "no superadmin")
        XCTAssertTrue(d.text.contains("gm · Fenced · no superadmin"), d.text)
        for word in ["unfenced", "bot", "Unfenced", "Bot"] { XCTAssertFalse(d.text.contains(word), "\(word) on screen:\n\(d.text)") }
        XCTAssertEqual(d.members.map(\.workspace), ["engine", "town", "switch"])
        let rec = try XCTUnwrap(try GroupStore(store: store).read("studio"))
        XCTAssertEqual(rec.owner, "you")
        XCTAssertEqual(rec.manager?.bot, "gm")
    }

    func testG2_OneGroupAtATimeNamingTheFirst() async throws {
        let c = await gcore()
        _ = try await studio(c)
        _ = try detail(await group(c, .groupNew, "other"))
        let m = await group(c, .groupAdd, "other") { $0.members = ["engine"] }
        XCTAssertEqual(m.error?.code, .exists)
        XCTAssertTrue(m.error?.message.contains("in the group studio already") == true, m.error?.message ?? "")
        XCTAssertEqual(try GroupStore(store: store).read("other")?.members, [], "nothing written")
        // One namespace: a group never takes a workspace's name, nor a workspace a group's.
        let clash = await group(c, .groupNew, "engine")
        XCTAssertTrue(clash.error?.message.contains("is a workspace's name") == true, clash.error?.message ?? "")
        var w = WorkspaceRequest(name: "studio")
        w.brief = "x\n"
        var r = HostRequest(.workspaceNew)
        r.workspaceRequest = w
        let wm = await c.handle(r)
        XCTAssertTrue(wm.error?.message.contains("workspace group's name") == true, wm.error?.message ?? "")
        // An unknown manager, and a member that is no workspace.
        let g3 = await group(c, .groupNew, "g3") { $0.manager = "nobody" }
        XCTAssertEqual(g3.error?.code, .notFound)
        let g4 = await group(c, .groupNew, "g4") { $0.members = ["nowhere"] }
        XCTAssertEqual(g4.error?.code, .exists)
        XCTAssertFalse(GroupStore(store: store).exists("g4"))
    }

    // MARK: G3, G5, G9

    func testG3G5_SeatsInEachMainRoomTheGroupRoomAndWhoWatches() async throws {
        let c = await gcore()
        var before: [Data?] = []
        let d = try await studio(c) { before = ["engine", "town", "switch"].map { self.recordBytes($0) } }
        for w in ["engine", "town", "switch"] { XCTAssertTrue(wchat.has(w, "gm"), "gm's seat in #\(w)") }
        XCTAssertTrue(d.members.allSatisfy(\.seat), "\(d.members.map(\.seatWords))")
        XCTAssertEqual(d.room, "studio")
        XCTAssertEqual(Set(try XCTUnwrap(wchat.members(room: "studio"))), ["gm", "isodiag"], "the group manager and engine's manager (and you)")
        XCTAssertEqual(d.members.map(\.watcher), ["isodiag", "gm", "gm"])
        XCTAssertEqual(d.members[0].watcherWords, "isodiag (its manager)")
        XCTAssertEqual(d.members[1].watcherWords, "gm (the group manager — town has no manager)")
        // References, not ownership: no member's record changed.
        XCTAssertEqual(["engine", "town", "switch"].map { recordBytes($0) }, before)
        XCTAssertEqual(try WorkspaceStore(store: store).log("town").last?.action, "bot-invited")
    }

    func testG9_RemovingAMemberTakesOnlyTheSeatAndDeletingTheGroupLeavesMembers() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let town = recordBytes("town")
        let d = try detail(await group(c, .groupRemove, "studio") { $0.members = ["town"] })
        XCTAssertEqual(d.members.map(\.workspace), ["engine", "switch"])
        XCTAssertFalse(wchat.has("town", "gm"), "the seat is gone")
        XCTAssertTrue(wchat.has("engine", "gm"))
        XCTAssertEqual(recordBytes("town"), town, "town untouched")
        // With members, rm needs --release-members; then the members stay as they are.
        let busy = await group(c, .groupDelete, "studio")
        XCTAssertEqual(busy.error?.code, .invalidPhase)
        _ = try detail(await group(c, .groupDelete, "studio") { $0.releaseMembers = true })
        XCTAssertFalse(GroupStore(store: store).exists("studio"))
        XCTAssertNotNil(try WorkspaceStore(store: store).read("engine"))
        XCTAssertFalse(wchat.has("engine", "gm"))
    }

    func testANoFenceManagerIsConfirmedAndSaidEveryTime() async throws {
        let c = await gcore()
        try await newBot(c, "gm", isolation: "unfenced")
        let refused = await group(c, .groupNew, "studio") { $0.manager = "gm" }
        XCTAssertEqual(refused.error?.code, .usage)
        XCTAssertTrue(refused.error?.message.contains("acts as you") == true, refused.error?.message ?? "")
        XCTAssertFalse(GroupStore(store: store).exists("studio"))
        let d = try detail(await group(c, .groupNew, "studio") { $0.manager = "gm"; $0.confirmed = true })
        XCTAssertEqual(d.manager?.isolationWords, "No fence (acts as you)")
        XCTAssertTrue(d.manager?.roleWords.contains("recorded and shown, never enforced") == true)
        XCTAssertFalse(d.text.contains("unfenced"), d.text)
    }

    /// G18: an agent made from a conversation you already run (its record names its session) is accepted as the manager;
    /// naming it starts, stops and changes nothing of it.
    func testG18_AnAgentMadeFromAConversationIsAcceptedAsItRuns() async throws {
        let c = await gcore()
        try await newBot(c, "gm", isolation: "unfenced")
        var f = BotStore(store: store).readOrEmpty()
        let i = try XCTUnwrap(f.bots.firstIndex { $0.name == "gm" })
        f.bots[i].origin = "continued"
        f.bots[i].session = "gm"
        try BotStore(store: store).write(f)
        let bots = try Data(contentsOf: URL(fileURLWithPath: BotStore(store: store).file))
        let d = try detail(await group(c, .groupNew, "studio") { $0.manager = "gm"; $0.confirmed = true })
        XCTAssertEqual(d.manager?.session, "gm")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: BotStore(store: store).file)), bots, "the agent's record is untouched")
        XCTAssertTrue(d.text.contains("runs in its own session on this Mac: gm"), d.text)
    }

    // MARK: G4, G7 — the gate

    func asGM(_ op: HostOp, _ w: String, as who: String = "studio/gm") -> HostRequest {
        var r = HostRequest(op)
        r.workspaceRequest = WorkspaceRequest(name: w)
        var wr = WorkerRequest()
        wr.workspace = w
        wr.name = "helper"
        wr.task = "x"
        r.workerRequest = wr
        r.actAs = who
        return r
    }

    func testG4_TheSeatReadsAndPostsAndAWriteOutsideItIsRefused() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await newWorkspace(c, "elsewhere")
        // It reads each member and its journal.
        for w in ["engine", "town", "switch"] {
            XCTAssertNil(PermissionGate.refusal(asGM(.workspaceShow, w), store: store), w)
            XCTAssertNil(PermissionGate.refusal(asGM(.workspaceJournal, w), store: store), w)
        }
        let reader = GrantFactsReader(store: store)
        let gm = try XCTUnwrap(reader.groupManager("gm", of: "studio"))
        XCTAssertEqual(reader.decide(gm, perm: "chat.post", workspace: "town").answer, .allow)
        // Starting a worker where the member has its own manager asks (refused for now), and never outside the group.
        let e = try XCTUnwrap(PermissionGate.refusal(asGM(.workerAdd, "engine"), store: store))
        XCTAssertEqual(e.code, .notPermitted)
        XCTAssertTrue(e.message.contains("worker.start"), e.message)
        XCTAssertTrue(e.message.contains("Who may: you, a superadmin (a trusted agent), or an agent granted it — doz permissions grant gm worker.start=allow --in engine"), e.message)
        XCTAssertNotNil(PermissionGate.refusal(asGM(.workspaceShow, "elsewhere"), store: store))
        // A member with no manager reports to the group manager: it holds the manager role there.
        XCTAssertEqual(reader.decide(gm, perm: "worker.start", workspace: "town").answer, .allow)
        XCTAssertEqual(reader.decide(gm, perm: "isolation.unfenced", workspace: "town").answer, .never)
        XCTAssertEqual(reader.decide(gm, perm: "workspace.delete", workspace: "town").answer, .never)
        // Not the manager of that group: no seat.
        XCTAssertNotNil(PermissionGate.refusal(asGM(.workspaceShow, "town", as: "studio/isodiag"), store: store))
        // A lifecycle change's plan: refused, saying who may and the grant.
        var lp = HostRequest(.workspaceLifecyclePlan)
        var lw = WorkspaceRequest(name: "switch")
        lw.verb = "stop"
        lp.workspaceRequest = lw
        lp.actAs = "studio/gm"
        let le = try XCTUnwrap(PermissionGate.refusal(lp, store: store))
        XCTAssertEqual(le.message, "gm may not stop switch: a workspace's lifecycle is changed by you, a superadmin (a trusted agent), or an agent holding switch's lifecycle grant — doz permissions grant gm agent.stop=allow --in switch")
        // Group operations are never an agent's.
        var g = HostRequest(.groupAdd)
        g.group = GroupRequest(name: "studio")
        g.actAs = "studio/gm"
        XCTAssertTrue(PermissionGate.refusal(g, store: store)?.message.contains("Dozable's own") == true)
    }

    func testG7_AGroupGrantAppliesInEveryMemberAndAWorkspaceGrantOverridesIt() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await newBot(c, "ana")
        var p = PermissionsRequest(agent: "ana")
        p.group = "studio"
        p.words = ["manager"]
        var r = HostRequest(.permissionsGrant)
        r.permissionsRequest = p
        let m = await c.handle(r)
        XCTAssertNil(m.error, m.error?.message ?? "")
        var p2 = PermissionsRequest(workspace: "engine", agent: "ana")
        p2.words = ["worker"]
        r.permissionsRequest = p2
        let m2 = await c.handle(r)
        XCTAssertNil(m2.error, m2.error?.message ?? "")
        let reader = GrantFactsReader(store: store)
        let ana = GrantWho(name: "ana", home: nil, bot: "ana")
        for w in ["town", "switch"] {
            let d = reader.decide(ana, perm: "worker.start", workspace: w)
            XCTAssertEqual(d.answer, .allow, d.text)
            XCTAssertTrue(d.winner.contains("manager"), d.winner)
        }
        let e = reader.decide(ana, perm: "worker.start", workspace: "engine")
        XCTAssertEqual(e.answer, .ask, e.text)
        XCTAssertTrue(e.winner.contains("worker"), e.winner)
        XCTAssertEqual(GrantFactsReader(store: store).decide(ana, perm: "worker.start", workspace: nil).answer, .ask, "outside the group it says nothing")
        // Stored beside the everywhere grants, as group:studio.
        XCTAssertTrue(GrantStore(store: store).readOrEmpty().grants.contains { $0.scope == "group:studio" && $0.role == "manager" })
    }

    // MARK: G8

    func testG8_SuperadminIsNeverAnAgentTokensAndANoFenceAgentsIsRecordedAsSuch() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await newBot(c, "ed")
        var p = PermissionsRequest(agent: "ed")
        p.everywhere = true
        p.words = ["superadmin"]
        // Fenced gm, by its token: refused, naming who may.
        var r = HostRequest(.permissionsGrant)
        r.permissionsRequest = p
        r.actAs = "studio/gm"
        let e = try XCTUnwrap(PermissionGate.refusal(r, store: store))
        XCTAssertTrue(e.message.contains("only you"), e.message)
        // A No-fence agent on your socket (Claude Code's marker): allowed, recorded under it — never plainly "you".
        r.actAs = nil
        r.actor = RequestActor(claudeCode: true, claudeSession: "1a2b3c4d-0000-0000-0000-000000000000")
        let m = await c.handle(r)
        XCTAssertNil(m.error, m.error?.message ?? "")
        let g = try XCTUnwrap(GrantStore(store: store).readOrEmpty().grants.first { $0.role == "superadmin" })
        XCTAssertEqual(g.by, "a Claude Code agent (session 1a2b3c4d) for you")
        XCTAssertNotEqual(g.by, "you")
        // With the switch off, it is refused.
        XCTAssertNotNil(ActingFor.trustedRoleRefusal(.claudeCode(nil), agentsActAsYou: false))
        XCTAssertNil(ActingFor.trustedRoleRefusal(.you, agentsActAsYou: false))
        XCTAssertNotNil(ActingFor.trustedRoleRefusal(.agent(workspace: "studio", name: "gm", trusted: true), agentsActAsYou: true))
    }

    // MARK: G6

    func testG6_AMemberWithNoManagerReportsToTheGroupManager() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let town = try XCTUnwrap(try WorkspaceStore(store: store).read("town"))
        let engine = try XCTUnwrap(try WorkspaceStore(store: store).read("engine"))
        XCTAssertEqual(c.feedManagers(town), ["gm"])
        XCTAssertEqual(c.feedManagers(engine), ["isodiag"], "a member's own manager comes first")
        // A notice for "manager" in town goes to gm, in town's main room — which it is in.
        let plan = FeedRoutes().plan(workspace: "town", feed: "health", kind: "health.stopped-restarting", severity: "warning",
                                     managers: c.feedManagers(town), owner: "ada", room: "town")
        XCTAssertTrue(wchat.has("town", "gm"))
        XCTAssertNotNil(plan)
    }

    // MARK: the store

    func testTheRecordKeepsAnUnknownFieldAndFollowsARenameAndADelete() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let url = URL(fileURLWithPath: GroupStore(store: store).folder("studio") + "/group.json")
        var obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        obj["fromANewerDoz"] = ["x": 1]
        try JSONSerialization.data(withJSONObject: obj).write(to: url)
        var w = WorkspaceRequest(name: "switch")
        w.newName = "switchboard"
        var r = HostRequest(.workspaceRename)
        r.workspaceRequest = w
        let renamed = await c.handle(r)
        XCTAssertNil(renamed.error, renamed.error?.message ?? "")
        let g = try XCTUnwrap(try GroupStore(store: store).read("studio"))
        XCTAssertEqual(g.memberNames, ["engine", "town", "switchboard"])
        XCTAssertNotNil(g.unknown.extra["fromANewerDoz"], "kept")
        XCTAssertEqual(GroupStore(store: store).groupOf("switchboard"), "studio")
        XCTAssertNil(GroupStore(store: store).groupOf("switch"))
        XCTAssertEqual(GroupPolicy.addRefusal("x", group: "a", exists: true, index: ["x": "b"]),
                       "x is in the group b already: a workspace is in one group at a time (doz group remove b x first)")
    }

    func testGroupScopeRanksBetweenEverywhereAndAWorkspace() {
        XCTAssertEqual(GrantScope(stored: "group:studio"), .group("studio"))
        XCTAssertNil(GrantScope(stored: "group:Not Valid"))
        XCTAssertLessThan(GrantScope.everywhere.rank, GrantScope.group("g").rank)
        XCTAssertLessThan(GrantScope.group("g").rank, GrantScope.workspace("w").rank)
        XCTAssertTrue(GrantScope.group("g").applies(workspace: "w", room: nil, groups: ["g"]))
        XCTAssertFalse(GrantScope.group("g").applies(workspace: "w", room: nil, groups: []))
        XCTAssertFalse(GrantScope.group("g").applies(workspace: nil, room: nil, groups: ["g"]))
        XCTAssertNil(GrantScope.group("g").workspace, "a group's grants live in the everywhere file")
        XCTAssertNotNil(RoleTable.grantRefusal("group-manager", scope: .group("g"), subject: .bot("x")))
        XCTAssertEqual(RoleTable.answer("group-manager", "workspace.read"), .allow)
        XCTAssertEqual(RoleTable.answer("group-manager", "worker.start"), .ask)
        XCTAssertEqual(RoleTable.answer("group-manager", "isolation.unfenced"), .never)
    }

    // MARK: G11 — the group's own services and schedules

    func testG11_AGroupServiceRunsFromTheGroupsOrAMembersFolderAndAScheduleGoesToTheGroupManager() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        func svc(_ folder: URL) async -> HostMessage {
            var q = ServiceSpec(name: "web")
            q.group = "studio"
            q.folder = WorkspaceStore.resolved(folder.path)
            q.command = ["/bin/sh", "-c", "sleep 60"]
            q.start = false
            var r = HostRequest(.serviceAdd)
            r.service = q
            r.v = HostProtocol.keepVersion
            return await c.handle(r)
        }
        let refused = await svc(outside)
        XCTAssertEqual(refused.error?.code, .invalid)
        XCTAssertTrue(refused.error?.message.contains("neither the group studio's own folder") == true, refused.error?.message ?? "")
        XCTAssertTrue(refused.error?.message.contains("engine, town, switch") == true, refused.error?.message ?? "")
        let ok = await svc(root.appendingPathComponent("work-town"))
        XCTAssertNil(ok.error, ok.error?.message ?? "")
        let rec = try XCTUnwrap(ServiceStore.read(store).services["web"])
        XCTAssertEqual(rec.owner, "group:studio")
        XCTAssertEqual(rec.isolation, "fenced", "Fenced by default")
        var l = HostRequest(.serviceList)
        var ls = ServiceSpec(name: "")
        ls.group = "studio"
        l.service = ls
        let listed = await c.handle(l)
        let rows = try XCTUnwrap(listed.result).decode(DozableHost.ServiceList.self)
        XCTAssertEqual(rows.services.map(\.name), ["web"])
        XCTAssertEqual(ServicePolicy.line(rows.services[0]).contains("owner the group studio"), true)
        // A member coming and going never touches it.
        _ = try detail(await group(c, .groupRemove, "studio") { $0.members = ["town"] })
        XCTAssertNotNil(ServiceStore.read(store).services["web"])
        // The group's schedule: to its group manager only.
        func sch(_ to: String) async -> HostMessage {
            var q = ScheduleSpec(name: "tick")
            q.group = "studio"
            q.to = to
            q.every = 180
            q.prompt = "status?"
            var r = HostRequest(.scheduleAdd)
            r.schedule = q
            r.v = HostProtocol.keepVersion
            return await c.handle(r)
        }
        let wrong = await sch("isodiag")
        XCTAssertTrue(wrong.error?.message.contains("prompts its group manager, gm") == true, wrong.error?.message ?? "")
        let added = await sch("gm")
        XCTAssertNil(added.error, added.error?.message ?? "")
        let s = try XCTUnwrap(ScheduleStore.read(store).schedules["tick"])
        XCTAssertEqual(s.owner, "group:studio")
        let (place, why) = await c.scheduleTarget(s)
        XCTAssertNil(place)
        XCTAssertEqual(why, "gm has no session on this Mac to type into", "a Fenced gm made here has none until it runs in one")
        // The group lists them, and is not deleted while it owns them.
        let d = try detail(await group(c, .groupShow, "studio"))
        XCTAssertEqual(d.services.map(\.name), ["web"])
        XCTAssertEqual(d.schedules.map(\.name), ["tick"])
        let busy = await group(c, .groupDelete, "studio") { $0.releaseMembers = true }
        XCTAssertTrue(busy.error?.message.contains("still owns the service web, the schedule tick") == true, busy.error?.message ?? "")
    }

    // MARK: scoped admin, and a group service started in a subfolder

    func testAdminGivenOnAGroupActsInEveryMemberAndNowhereElse() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await newWorkspace(c, "elsewhere")
        try await newBot(c, "ana")
        var p = PermissionsRequest(agent: "ana")
        p.group = "studio"
        p.words = ["admin"]
        var r = HostRequest(.permissionsGrant)
        r.permissionsRequest = p
        let m = await c.handle(r)
        XCTAssertNil(m.error, m.error?.message ?? "")
        let reader = GrantFactsReader(store: store)
        let ana = GrantWho(name: "ana", home: nil, bot: "ana")
        for w in ["engine", "town", "switch"] { XCTAssertEqual(reader.decide(ana, perm: "agent.start", workspace: w).answer, .allow, w) }
        XCTAssertNotEqual(reader.decide(ana, perm: "agent.start", workspace: "elsewhere").answer, .allow)
        XCTAssertEqual(reader.decide(ana, perm: "isolation.unfenced", workspace: "town").answer, .never)
        XCTAssertFalse(c.botIsTrusted("ana"), "a scoped admin is not the trusted role")
        var e = PermissionsRequest(agent: "ana")
        e.everywhere = true
        e.words = ["admin"]
        r.permissionsRequest = e
        let everywhere = await c.handle(r)
        XCTAssertTrue(everywhere.error?.message.contains("--group G") == true, everywhere.error?.message ?? "")
    }

    func testAGroupServiceStartsInASubfolderOfAMembersFolder() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let sub = root.appendingPathComponent("work-town/web")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        var q = ServiceSpec(name: "web")
        q.group = "studio"
        q.folder = WorkspaceStore.resolved(root.appendingPathComponent("work-town").path)
        q.cwd = "web"
        q.command = ["/bin/sleep", "60"]
        q.start = false
        var r = HostRequest(.serviceAdd)
        r.service = q
        r.v = HostProtocol.keepVersion
        let m = await c.handle(r)
        XCTAssertNil(m.error, m.error?.message ?? "")
        let s = try XCTUnwrap(ServiceStore.read(store).services["web"])
        XCTAssertEqual(s.owner, "group:studio")
        XCTAssertEqual(s.cwd.map(WorkspaceStore.resolved), WorkspaceStore.resolved(sub.path))
    }

    // MARK: start and stop (the refusals; the run itself is make test-cli-group GR12)

    func testStartRefusesWhatItCannotRunAndNewStartsNothing() async throws {
        let c = await gcore()
        let d = try await studio(c)
        XCTAssertTrue(d.notes?.contains("nothing was started — to run gm: doz group start studio") == true, "\(d.notes ?? [])")
        XCTAssertEqual(d.manager?.state, "not started")
        XCTAssertTrue(d.text.contains("to run it: doz group start studio"), d.text)
        _ = try detail(await group(c, .groupNew, "bare"))
        let none = await group(c, .groupStart, "bare")
        XCTAssertEqual(none.error?.code, .invalidPhase)
        try await newBot(c, "far", isolation: "elsewhere")
        _ = try detail(await group(c, .groupNew, "remote") { $0.manager = "far" })
        let far = await group(c, .groupStart, "remote")
        XCTAssertTrue(far.error?.message.contains("runs elsewhere") == true, far.error?.message ?? "")
        let stop = try detail(await group(c, .groupStop, "studio"))
        XCTAssertEqual(stop.notes, ["gm has no session on this Mac: nothing to stop"])
        XCTAssertEqual(c.groupManagerSession(try XCTUnwrap(try GroupStore(store: store).read("studio")), nil), "studio")
    }

    /// 797 (D-F12): the group manager's START keeps the command rule and says to answer only what is its own.
    func testTheGroupManagersStartAnswersOnlyWhatIsItsOwn() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let g = try XCTUnwrap(try GroupStore(store: store).read("studio"))
        for inbox in [false, true] {
            let t = c.groupStartText(g, bot: "gm", inbox: inbox)
            XCTAssertTrue(t.contains(ManagerKickoff.commandRule), t)
            XCTAssertTrue(t.contains(ManagerKickoff.roomManners), t)
        }
    }

    func testTheGroupDefaultsAreKeptBesideTheGroupAsBytes() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let d = try detail(await group(c, .groupEdit, "studio") { $0.defaultsText = "doz: space-defaults/3.2\ndefaults:\n  model: haiku\n" })
        XCTAssertEqual(d.defaults?.bytes, 49)
        let path = GroupStore(store: store).folder("studio") + "/defaults.yaml"
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "doz: space-defaults/3.2\ndefaults:\n  model: haiku\n")
        let cleared = try detail(await group(c, .groupEdit, "studio") { $0.clearDefaults = true })
        XCTAssertNil(cleared.defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAGroupSchedulesSkippedSendIsPostedInTheGroupRoom() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let now = Date()
        var rec = ScheduleRecord(name: "tick", owner: "group:studio", to: "gm", createdAt: now)
        rec.lastAt = now
        rec.lastOutcome = "agent-down"
        rec.lastNote = "gm has no session on this Mac to type into"
        rec.history = [ScheduleEvent(at: now, due: now, outcome: "agent-down", note: rec.lastNote)]
        var f = ScheduleStore.read(store)
        f.schedules["tick"] = rec
        try ScheduleStore.write(store, f)
        await c.scheduleOutcomeSaid(rec)
        let posted = wchat.lock.withLock { wchat.controls }
        XCTAssertEqual(posted.count, 1)
        XCTAssertEqual(posted.first?.0, "systemNotice")
        XCTAssertEqual(posted.first?.1.field("room")?.stringValue, "studio")
        XCTAssertTrue(GroupStore(store: store).log("studio").contains { $0.action == "schedule-agent-down" })
    }

    // MARK: G14–G16 — promote and split

    /// engine gets two helpers on this Mac (records only: their sessions are never started here) and a grant for one.
    func helpers(_ c: HostCore) async throws {
        var rec = try XCTUnwrap(try WorkspaceStore(store: store).read("engine"))
        let t = Date(timeIntervalSince1970: 1_900_000_000)
        rec.agents.append(WorkspaceAgent(name: "isoeditor", role: "worker", place: .macSession("isoeditor"), startedAt: t))
        rec.agents.append(WorkspaceAgent(name: "isomotion", role: "worker", place: .macSession("isomotion"), startedAt: t))
        rec.agents.append(WorkspaceAgent(name: "helper3", role: "worker", place: .macSession("helper3"), startedAt: t))
        rec.permissions = WorkspaceGrants(grants: [Grant(subject: .agent("engine", "isoeditor"), perm: "folder.read", answer: .allow, scope: .workspace("engine"))])
        try WorkspaceStore(store: store).write(rec)
    }

    func testG14_PromoteRecordsWhoItDirectsAndNothingElse() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await helpers(c)
        var q = GroupRequest()
        q.workspace = "engine"; q.agent = "isodiag"; q.directs = ["isoeditor", "isomotion"]
        var r = HostRequest(.helperPromote)
        r.group = q
        let m = await c.handle(r)
        XCTAssertNil(m.error, m.error?.message ?? "")
        let d = try XCTUnwrap(m.result).decode(WorkspaceDetail.self)
        XCTAssertTrue(d.notes?.contains("isodiag directs 2 helpers (isoeditor, isomotion); nothing restarted") == true, "\(d.notes ?? [])")
        let rec = try XCTUnwrap(try WorkspaceStore(store: store).read("engine"))
        XCTAssertEqual(rec.manager?.directs, ["isoeditor", "isomotion"])
        XCTAssertEqual(rec.agents.first { $0.name == "isoeditor" }?.place, .macSession("isoeditor"), "nothing of a helper changed")
        q.directs = ["nobody"]
        r.group = q
        let bad = await c.handle(r)
        XCTAssertEqual(bad.error?.code, .invalid)
    }

    func split(_ c: HostCore, ifPlan: String?) async -> HostMessage {
        var q = GroupRequest(name: "studio")
        q.workspace = "engine"; q.agent = "isodiag"; q.directs = ["isoeditor", "isomotion"]; q.newName = "engine2"; q.ifPlan = ifPlan
        var r = HostRequest(ifPlan == nil ? .groupSplitPlan : .groupSplit)
        r.group = q
        return await c.handle(r)
    }

    func testG15_TheSplitShowsItsPlanThenMovesRecordsOnly() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await helpers(c)
        let before = try XCTUnwrap(try WorkspaceStore(store: store).read("engine")).agents
        let planned = await split(c, ifPlan: nil)
        let plan = try XCTUnwrap(planned.result).decode(SplitPlan.self)
        XCTAssertEqual(plan.moves, ["isodiag", "isoeditor", "isomotion"])
        XCTAssertEqual(plan.stays, ["helper3"])
        XCTAssertEqual(plan.refusals, [])
        XCTAssertTrue(plan.notes.contains { $0.contains("isodiag manages engine now") })
        XCTAssertEqual(plan.grants, ["agent:engine/isoeditor folder.read=allow"])
        XCTAssertFalse(WorkspaceStore(store: store).exists("engine2"), "a plan changes nothing")
        // Another plan's sha: refused, nothing done.
        let stale = await split(c, ifPlan: String(repeating: "0", count: 12))
        XCTAssertEqual(stale.error?.code, .conflict)
        XCTAssertFalse(WorkspaceStore(store: store).exists("engine2"))
        let m = await split(c, ifPlan: String(plan.sha.prefix(12)))
        XCTAssertNil(m.error, m.error?.message ?? "")
        let e2 = try XCTUnwrap(try WorkspaceStore(store: store).read("engine2"))
        let engine = try XCTUnwrap(try WorkspaceStore(store: store).read("engine"))
        for n in plan.moves {
            let was = try XCTUnwrap(before.first { $0.name == n })
            let now = try XCTUnwrap(e2.agents.first { $0.name == n })
            XCTAssertEqual(now.id, was.id, "\(n): the same identity")
            XCTAssertEqual(now.place, was.place, "\(n): the same session")
            XCTAssertEqual(now.startedAt, was.startedAt, "\(n): not restarted")
            XCTAssertFalse(engine.agents.contains { $0.name == n })
        }
        XCTAssertEqual(e2.manager?.name, "isodiag")
        XCTAssertEqual(engine.agents.map(\.name), ["helper3"], "engine keeps the others, unchanged")
        XCTAssertEqual(e2.permissions?.grants.map(\.subject), ["agent:engine2/isoeditor"])
        XCTAssertEqual(engine.permissions?.grants ?? [], [])
        XCTAssertTrue(wchat.has("engine2", "isodiag") && wchat.has("engine2", "isoeditor") && wchat.has("engine2", "gm"), "invited, and gm's seat")
        XCTAssertEqual(wchat.posts("engine"), 1)
        XCTAssertEqual(wchat.posts("engine2"), 1)
        XCTAssertEqual(GroupStore(store: store).groupOf("engine2"), "studio")
        XCTAssertNil(c.readSplitIntent("studio"), "the intent is gone")
    }

    func testG16_AHalfDoneSplitIsFinishedAtTheNextStartEachStepOnce() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await helpers(c)
        let planned = await split(c, ifPlan: nil)
        let plan = try XCTUnwrap(planned.result).decode(SplitPlan.self)
        // As a daemon killed after the agents moved would leave it: done made, room, moved.
        var intent = SplitIntent(plan: plan, at: Date(), by: "you")
        try c.writeSplitIntent("studio", intent)
        _ = try await c.splitRun(SplitIntent(plan: plan, at: Date(), by: "you", done: []))   // a full run
        let full = try XCTUnwrap(try WorkspaceStore(store: store).read("engine2"))
        // Replay an intent whose every step is marked done but the last two: nothing is done twice.
        intent.done = ["made", "room", "moved", "grants", "member"]
        try c.writeSplitIntent("studio", intent)
        await c.splitsReplay()
        let again = try XCTUnwrap(try WorkspaceStore(store: store).read("engine2"))
        XCTAssertEqual(again.agents.map(\.name), full.agents.map(\.name), "no agent added twice")
        XCTAssertEqual(again.permissions?.grants.count, 1, "no grant moved twice")
        XCTAssertEqual(wchat.posts("engine2"), 2, "only the steps not marked done ran again (the post)")
        XCTAssertNil(c.readSplitIntent("studio"))
        XCTAssertEqual(try GroupStore(store: store).read("studio")?.members.filter { $0.workspace == "engine2" }.count, 1)
    }

    func testSplitRefusals() async throws {
        let c = await gcore()
        _ = try await studio(c)
        let g = try XCTUnwrap(try GroupStore(store: store).read("studio"))
        let rec = try XCTUnwrap(try WorkspaceStore(store: store).read("town"))
        let p = SplitPlan.plan(group: g, from: rec, lead: "nobody", helpers: nil, newName: "engine", taken: ["engine"])
        XCTAssertTrue(p.refusals.contains("engine is taken (a workspace or a group of that name exists)"))
        XCTAssertTrue(p.refusals.contains("nobody is not an agent of town now"))
    }

    // MARK: the peer's findings

    /// G17-F1: the counts come from what runs now — a worker whose session is gone (after a reboot, not kept) is not running.
    func testG17F1_RunningIsWhatRunsNotWhatTheRecordSays() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await helpers(c)            // three helpers recorded on this Mac, none running
        let d = try detail(await group(c, .groupShow, "studio"))
        let engine = try XCTUnwrap(d.members.first { $0.workspace == "engine" })
        XCTAssertEqual(engine.agents, 4)
        XCTAssertEqual(engine.running, 0, "no session of theirs runs")
    }

    /// G6 (decision): in a member with no manager, what needs a person is addressed to the group manager that watches it.
    func testG6_AQuestionInAMemberWithNoManagerGoesToTheGroupManager() async throws {
        let c = await gcore()
        _ = try await studio(c)
        XCTAssertEqual(c.groupWatcher("town"), "gm")
        XCTAssertNil(c.groupWatcher("engine"), "a member with its own manager is unchanged")
        XCTAssertNil(c.groupWatcher("nowhere"))
    }

    /// G10-F1: the plan names the group's layer per key, and says when a key is not applied in this version.
    func testG10F1_ThePlanNamesTheGroupsLayerPerKey() {
        var r = SpaceResolver.Resolved()
        r.sources = [SpaceSource(path: "/s/groups/studio/defaults.yaml", name: "the group studio's defaults", kind: "defaults", sha256: "x"),
                     SpaceSource(path: "/w/engine.workspace.yaml", name: "engine.workspace.yaml", kind: "space", sha256: "y")]
        r.origins = ["/agents": SpaceOrigin(s: 1, l: 3, k: 1), "/agents/ed": SpaceOrigin(s: 1, l: 4, k: 1),
                     "/agents/ed/model": SpaceOrigin(s: 0, l: 2, k: 3), "/agents/ed/name": SpaceOrigin(s: 1, l: 5, k: 3)]
        let notes = groupDefaultsNotes(r, daemonNotes: ["agent ed: model haiku not applied in this version"])
        XCTAssertEqual(notes, ["from the group studio's defaults: agents/ed/model — not applied in this version"])
        XCTAssertTrue(groupDefaultsNotes(SpaceResolver.Resolved(), daemonNotes: []).isEmpty)
    }

    /// G16-F1: the split asked again after a stop in the middle is finished (or said to be finished), never refused as taken.
    func testG16F1_AnInterruptedSplitAskedAgainIsFinishedNotRefused() async throws {
        let c = await gcore()
        _ = try await studio(c)
        try await helpers(c)
        let planned = await split(c, ifPlan: nil)
        let plan = try XCTUnwrap(planned.result).decode(SplitPlan.self)
        try c.writeSplitIntent("studio", SplitIntent(plan: plan, at: Date(), by: "you", done: []))
        let first = await split(c, ifPlan: String(plan.sha.prefix(12)))
        XCTAssertNil(first.error, first.error?.message ?? "")
        XCTAssertTrue(try XCTUnwrap(first.result).decode(GroupDetail.self).notes?.first?.contains("it is finished now") == true)
        let again = await split(c, ifPlan: String(plan.sha.prefix(12)))
        XCTAssertNil(again.error, again.error?.message ?? "")
        XCTAssertTrue(try XCTUnwrap(again.result).decode(GroupDetail.self).notes?.first?.contains("finished by the daemon") == true)
    }
}
