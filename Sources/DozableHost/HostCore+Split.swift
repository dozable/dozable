import DozableKit
import Foundation

// 792 — promote and split (the 790 plan, decision 8): structure changes in place, records only. Promote marks the helpers an
// agent directs. Split moves a directing helper and its helpers into a new member workspace of the group — the same
// identities (id, name, token, session, place key), so nothing restarts, no conversation is lost and no room is rebuilt:
// they are invited to the new workspace's room and stay in the old one until you take them out; their workspace grants move
// with them. A split acts only on the plan the person saw (`ifPlan`) and writes its intent first (`<store>/groups/G/
// pending.json`), so a daemon killed in the middle finishes it at its next start, each step done once.

/// What a split would do (pure — `SplitPlanTests`).
public struct SplitPlan: Codable, Equatable, Sendable {
    public var group: String
    public var from: String
    public var newName: String
    public var lead: String
    public var helpers: [String]
    /// Who moves (the lead first), and who stays in `from`.
    public var moves: [String]
    public var stays: [String]
    /// Their grants that move with them (as stored), and the rooms.
    public var grants: [String]
    public var fromRoom: String?
    public var notes: [String]
    public var refusals: [String]
    public var sha: String

    public var lines: [String] {
        var t = ["split \(from) in the group \(group): \(lead) and \(helpers.count) helper\(helpers.count == 1 ? "" : "s") become the workspace \(newName)"]
        t.append("  moves (the same sessions, conversations and tokens — nothing restarts): " + moves.joined(separator: ", "))
        t.append("  stays in \(from): " + (stays.isEmpty ? "nobody" : stays.joined(separator: ", ")))
        t.append("  \(lead) manages \(newName); they are invited to #\(newName) and stay in #\(fromRoom ?? from) until you take them out")
        if !grants.isEmpty { t.append("  grants that move with them: " + grants.joined(separator: "; ")) }
        for n in notes { t.append("  note: " + n) }
        for r in refusals { t.append("  refused: " + r) }
        return t
    }

    public static func plan(group g: GroupRecord, from rec: WorkspaceRecord, lead: String, helpers asked: [String]?, newName: String,
                            taken: Set<String>) -> SplitPlan {
        var refusals: [String] = []
        var notes: [String] = []
        if !g.has(rec.name) { refusals.append("\(rec.name) is not a member of the group \(g.name)") }
        if !WorkspaceName.isValid(newName) { refusals.append("\(newName) is not a workspace name — 1–40 characters of a-z, 0-9 and -") }
        else if taken.contains(newName) { refusals.append("\(newName) is taken (a workspace or a group of that name exists)") }
        let live = rec.agents.filter { $0.endedAt == nil && $0.retiredAt == nil }
        let leadEntry = live.first { $0.name == lead || $0.bot == lead }
        if leadEntry == nil { refusals.append("\(lead) is not an agent of \(rec.name) now") }
        let helpers = asked ?? leadEntry?.directs ?? []
        if helpers.isEmpty { refusals.append("\(lead) directs no helpers: doz helper promote \(rec.name) \(lead) --directs A,B — or name them with --helpers") }
        for h in helpers where !live.contains(where: { $0.name == h }) { refusals.append("\(h) is not an agent of \(rec.name) now") }
        if helpers.contains(lead) { refusals.append("\(lead) leads; it is not one of its own helpers") }
        let moving = [leadEntry?.name ?? lead] + helpers
        if let m = rec.manager, moving.contains(m.name) { notes.append("\(m.name) manages \(rec.name) now: \(rec.name) is left with no manager (it reports to the group manager)") }
        for a in live where moving.contains(a.name) && a.place.sandbox != nil {
            notes.append("\(a.name) runs in a Sandbox: its record moves; its sandbox keeps its fence until its next start")
        }
        let subjects = Set(moving.flatMap { n in [GrantSubject.agent(rec.name, n).stored] + (live.first { $0.name == n }?.bot.map { [GrantSubject.bot($0).stored] } ?? []) })
        let grants = (rec.permissions?.grants ?? []).filter { subjects.contains($0.subject) && $0.scope == GrantScope.workspace(rec.name).stored }
            .map { "\($0.subject) \($0.what)" }
        let stays = live.map(\.name).filter { !moving.contains($0) }
        var p = SplitPlan(group: g.name, from: rec.name, newName: newName, lead: leadEntry?.name ?? lead, helpers: helpers, moves: moving, stays: stays,
                          grants: grants, fromRoom: rec.mainRoom?.chatRoom, notes: notes, refusals: refusals, sha: "")
        p.sha = WorkspaceStore.sha256(Data(p.lines.joined(separator: "\n").utf8))
        return p
    }
}

/// The intent written before a split changes anything, and the steps done (each done once).
struct SplitIntent: Codable, Equatable {
    var version = 1
    var plan: SplitPlan
    var at: Date
    var by: String
    var done: [String] = []
}

extension HostCore {
    func performSplit(_ r: HostRequest) async throws -> JSONValue {
        let q = r.group ?? GroupRequest()
        switch r.op {
        case .groupSplitPlan:
            return try JSONValue(encoding: try splitPlan(q))
        case .helperPromote, .helperDemote:
            guard !readOnly else { throw HostError(.unavailable, "\(r.op.rawValue) needs the daemon") }
            return try JSONValue(encoding: try await helperPromote(q, on: r.op == .helperPromote))
        default:
            guard !readOnly else { throw HostError(.unavailable, "group-split needs the daemon") }
            guard let g = q.name, let w = q.workspace, let new = q.newName else { throw HostError(.usage, "doz group split G W --lead NAME [--helpers A,B] --as NEW") }
            // Under the gate a daemon's start replays under, so a split is never run twice at once.
            await workspaceGate.lock("groups")
            defer { workspaceGate.unlock("groups") }
            // This split, already begun (the daemon stopped in the middle) or already finished by a daemon's start: said as
            // such, never refused as if another took the name.
            do {
                if let i = readSplitIntent(g), i.plan.from == w, i.plan.newName == new {
                    var d = try await splitRun(i)
                    d.notes = ["the daemon stopped in the middle of this split; it is finished now"] + (d.notes ?? [])
                    return try JSONValue(encoding: d)
                }
                if groups.log(g).last(where: { $0.action == "split-done" && $0.workspace == w && $0.reason == new }) != nil, workspaces.exists(new) {
                    var d = await groupDetail(try groupRecord(g))
                    d.notes = ["this split was finished by the daemon (it had stopped in the middle): \(new) holds what moved"]
                    return try JSONValue(encoding: d)
                }
            }
            let plan = try splitPlan(q)
            if !plan.refusals.isEmpty { throw HostError(.invalid, "the split is refused:\n" + plan.refusals.map { "  - " + $0 }.joined(separator: "\n")) }
            guard let want = q.ifPlan else { throw HostError(.usage, "a split acts on the plan you saw: --dry-run first, then --if-plan \(plan.sha.prefix(12))") }
            guard plan.sha.hasPrefix(want), want.count >= 12 else {
                throw HostError(.conflict, "the plan changed since you saw it (now \(plan.sha.prefix(12))): nothing was done — look again with --dry-run")
            }
            let intent = SplitIntent(plan: plan, at: Date(), by: acting(r).words)
            try writeSplitIntent(plan.group, intent)
            try? groups.append(plan.group, GroupLogEntry(by: intent.by, action: "split-begun", workspace: plan.from, agent: plan.lead, reason: plan.newName))
            return try JSONValue(encoding: try await splitRun(intent))
        }
    }

    func splitPlan(_ q: GroupRequest) throws -> SplitPlan {
        guard let g = q.name, let w = q.workspace, let lead = q.agent, let new = q.newName else {
            throw HostError(.usage, "doz group split G W --lead NAME [--helpers A,B] --as NEW")
        }
        let rec = try workspaceRecord(w)
        let taken = Set(workspaces.names() + groups.names())
        return SplitPlan.plan(group: try groupRecord(g), from: rec, lead: lead, helpers: q.directs, newName: new, taken: taken)
    }

    nonisolated func splitIntentPath(_ g: String) -> String { groups.folder(g) + "/pending.json" }

    nonisolated func writeSplitIntent(_ g: String, _ i: SplitIntent) throws {
        try MacFenceHostFS.writeAtomically(try HostWire.encoder.encode(i), dir: groups.folder(g), name: "pending.json")
    }

    nonisolated func readSplitIntent(_ g: String) -> SplitIntent? {
        guard let d = try? MacFenceHostFS.readRegular(splitIntentPath(g), maximum: 1 << 20) else { return nil }
        return try? HostWire.decoder.decode(SplitIntent.self, from: d)
    }

    /// The split's steps from its intent, each done once (a replay skips what is done): the workspace made, the agents moved
    /// (added to the new one first, then taken out of the old), their grants, the group's member and seats, their invites,
    /// the posts in both rooms; then the intent removed. Called under the `groups` gate.
    func splitRun(_ i0: SplitIntent) async throws -> GroupDetail {
        var i = i0
        let p = i.plan
        var notes: [String] = []
        if !i.done.contains("made") { stepMade: do {
            guard !workspaces.exists(p.newName) else { break stepMade }
            let from = try workspaceRecord(p.from)
            let text = Data("Split from \(p.from): \(p.lead) and its helpers (\(p.helpers.joined(separator: ", "))).\n".utf8)
            var rec = WorkspaceRecord(name: p.newName, createdAt: Date(), brief: WorkspaceBrief(sha256: WorkspaceStore.sha256(text), bytes: text.count, updatedAt: Date()),
                                      folders: from.folders)
            rec.origin = WorkspaceOrigin(kind: "split")
            rec.unknown.extra["origin.splitFrom"] = .string(p.from)
            await workspaceGate.lock("workspaces")
            defer { workspaceGate.unlock("workspaces") }
            try workspaces.create(rec, brief: text, log: [WorkspaceLogEntry(action: "created", reason: "split from \(p.from)")])
        }; try splitDone(&i, "made") }
        if !i.done.contains("room") { stepRoom: do {
            guard let chat = workspaceChat, await chat.readiness() == .ready else { notes.append("chat is not ready: \(p.newName) has no room yet"); break stepRoom }
            if !(try chat.rooms().contains(p.newName)) { try chat.makeRoom(p.newName) }
            _ = try await workspaceUpdate(p.newName) { r in
                if !r.rooms.contains(where: { $0.chatRoom == p.newName }) { r.rooms.append(WorkspaceRoom(label: p.newName, chatRoom: p.newName, main: true, owned: true)) }
                return []
            }
        }; try splitDone(&i, "room") }
        if !i.done.contains("moved") { stepMoved: do {
            let from = try workspaceRecord(p.from)
            let moving = from.agents.filter { p.moves.contains($0.name) && $0.endedAt == nil }
            _ = try await workspaceUpdate(p.newName) { r in
                for var a in moving where !r.agents.contains(where: { $0.name == a.name && $0.endedAt == nil }) {
                    if a.name == p.lead { a.role = "manager" } else if a.role == "manager" { a.role = "worker" }
                    r.agents.append(a)
                }
                return moving.map { WorkspaceLogEntry(action: "agent-moved-in", agent: $0.name, place: $0.place.key, from: p.from) }
            }
            _ = try await workspaceUpdate(p.from) { r in
                r.agents.removeAll { p.moves.contains($0.name) && $0.endedAt == nil }
                return p.moves.map { WorkspaceLogEntry(action: "agent-moved-out", agent: $0, to: p.newName) }
            }
        }; try splitDone(&i, "moved") }
        if !i.done.contains("grants") { stepGrants: do {
            let from = try workspaceRecord(p.from)
            let to = try workspaceRecord(p.newName)
            let movedBots = Set(to.agents.filter { p.moves.contains($0.name) }.compactMap(\.bot))
            func moves(_ g: Grant) -> Bool {
                guard g.scope == GrantScope.workspace(p.from).stored, let s = g.subjectValue else { return false }
                switch s {
                case .agent(let w, let n): return w == p.from && p.moves.contains(n)
                case .bot(let b): return movedBots.contains(b)
                case .role: return false
                }
            }
            let moving = (from.permissions?.grants ?? []).filter(moves)
            guard !moving.isEmpty else { break stepGrants }
            _ = try await workspaceUpdate(p.newName) { r in
                var perms = r.permissions ?? WorkspaceGrants()
                for var g in moving {
                    g.scope = GrantScope.workspace(p.newName).stored
                    if case .agent(_, let n)? = g.subjectValue { g.subject = GrantSubject.agent(p.newName, n).stored }
                    perms.grants.append(g)
                }
                r.permissions = perms
                return []
            }
            _ = try await workspaceUpdate(p.from) { r in
                r.permissions?.grants.removeAll(where: moves)
                return []
            }
        }; try splitDone(&i, "grants") }
        if !i.done.contains("member") { stepMember: do {
            guard var g = try groups.read(p.group) else { break stepMember }
            if !g.has(p.newName) { g.members.append(GroupMember(workspace: p.newName)); try groups.write(g) }
            try? workspaces.append(p.newName, WorkspaceLogEntry(by: "doz", action: "group-joined", reason: p.group))
        }; try splitDone(&i, "member") }
        if !i.done.contains("invited") { stepInvited: do {
            guard let chat = workspaceChat, await chat.readiness() == .ready, let room = try workspaceRecord(p.newName).mainRoom?.chatRoom else { break stepInvited }
            for a in try workspaceRecord(p.newName).agents where p.moves.contains(a.name) {
                let who = a.participant ?? a.bot ?? a.name
                do { try chat.invite(room: room, name: who) } catch { notes.append("\(who) was not invited to #\(room): \(HostError.from(error).message)") }
            }
        }; try splitDone(&i, "invited") }
        if !i.done.contains("posted") { stepPosted: do {
            guard let chat = workspaceChat, await chat.readiness() == .ready else { break stepPosted }
            let text = "\(p.lead) and \(p.helpers.joined(separator: ", ")) moved from \(p.from) to \(p.newName) (a split in the group \(p.group)); nothing restarted."
            if let r = p.fromRoom { try? chat.post(room: r, content: text) }
            if let r = try workspaceRecord(p.newName).mainRoom?.chatRoom { try? chat.post(room: r, content: text) }
        }; try splitDone(&i, "posted") }
        notes += await groupReconcile(p.group)
        try? MacFenceHostFS.remove(splitIntentPath(p.group))
        try? groups.append(p.group, GroupLogEntry(by: i.by, action: "split-done", workspace: p.from, agent: p.lead, reason: p.newName))
        note(nil, "group \(p.group): \(p.from) split — \(p.moves.joined(separator: ", ")) now in \(p.newName)")
        var d = await groupDetail(try groupRecord(p.group))
        d.notes = ["\(p.lead) and \(plural(p.helpers.count, "helper")) now in \(p.newName): the same sessions, nothing restarted"] + notes
        return d
    }

    /// One step done: recorded in the intent (so a replay skips it); a guarded run's seam dies right after it.
    func splitDone(_ i: inout SplitIntent, _ s: String) throws {
        i.done.append(s)
        try writeSplitIntent(i.plan.group, i)
        let env = mac.hostEnvironment
        if TestSafety.guarded(env), env["DOZ_TEST_SPLIT_DIE_AFTER"] == s { HostLog.line("test: dying after split step \(s)"); exit(70) }
    }

    nonisolated func plural(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }

    /// At a daemon's start: a split left half done is finished (each step once).
    func splitsReplay() async {
        guard !readOnly else { return }
        await workspaceGate.lock("groups")
        defer { workspaceGate.unlock("groups") }
        for g in groups.names() {
            guard let i = readSplitIntent(g) else { continue }
            HostLog.line("groups: \(g): finishing the split of \(i.plan.from) into \(i.plan.newName) (done: \(i.done.joined(separator: ", ")))")
            do { _ = try await splitRun(i) } catch { note(nil, "group \(g): the split of \(i.plan.from) could not be finished: \(HostError.from(error).message)") }
        }
    }

    /// `doz helper promote W NAME --directs A,B` (record only: nothing restarts) / `demote`.
    func helperPromote(_ q: GroupRequest, on: Bool) async throws -> WorkspaceDetail {
        guard let w = q.workspace, let n = q.agent else { throw HostError(.usage, "doz helper promote W NAME --directs A,B") }
        let directs = on ? (q.directs ?? []) : []
        if on && directs.isEmpty { throw HostError(.usage, "which helpers does \(n) direct? --directs A,B") }
        let rec = try await workspaceUpdate(w) { r in
            guard let i = r.agents.lastIndex(where: { ($0.name == n || $0.bot == n) && $0.endedAt == nil }) else {
                throw HostError(.notFound, "\(w) has no agent \(n) now (doz workspace show \(w))")
            }
            for d in directs {
                guard r.agents.contains(where: { $0.name == d && $0.endedAt == nil }), d != r.agents[i].name else {
                    throw HostError(.invalid, "\(d) is not another agent of \(w) now")
                }
            }
            r.agents[i].directs = on ? directs : nil
            return [WorkspaceLogEntry(action: on ? "promoted" : "demoted", agent: r.agents[i].name, reason: on ? directs.joined(separator: ",") : nil)]
        }
        let name = rec.agents.last { $0.name == n || $0.bot == n }?.name ?? n
        var d = await workspaceDetail(rec, withBrief: false)
        d.notes = (d.notes ?? []) + [on ? "\(name) directs \(plural(directs.count, "helper")) (\(directs.joined(separator: ", "))); nothing restarted"
                                        : "\(name) directs no helpers now"]
        return d
    }
}
