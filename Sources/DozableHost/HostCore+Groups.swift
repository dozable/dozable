import DozableKit
import Foundation

// 792 — workspace groups in the daemon (GroupRecord.swift has the record, the store and the rules; docs/engineering/
// workspaces.md, "Workspace groups"). Looking (`group-ls`, `group-show`) is answered in-process by a read-only core too.
// Every change holds the `groups` gate, checks everything before anything is written, and then makes the group manager's
// SEATS: its membership of each member's main room, invited (and taken out) over the owner's socket as you, like a
// manager's invite. A seat never starts, stops or edits a member; a member is never touched by being added or removed.
// The group room (named after the group) holds the group manager, each member's manager and you.

extension HostCore {
    /// 799: the agent program a session's command runs, in the words a bot's `agent` uses (claude-code, codex, cursor, grok,
    /// antigravity), after an `env NAME=VALUE …` prefix; nil for anything else (a shell, a service).
    nonisolated static func agentProgram(_ argv: [String]) -> String? {
        if MacPlace.isClaude(argv) { return "claude-code" }
        var i = 0
        if let f = argv.first, (f as NSString).lastPathComponent == "env" {
            i = 1
            while i < argv.count, !argv[i].hasPrefix("-"), argv[i].contains("=") { i += 1 }
        }
        guard i < argv.count else { return nil }
        let name = (argv[i] as NSString).lastPathComponent.lowercased()
        for p in ["codex", "cursor", "grok", "antigravity"] where name.hasPrefix(p) { return p }
        return nil
    }

    nonisolated var groups: GroupStore { GroupStore(store: store) }

    func performGroup(_ r: HostRequest) async throws -> JSONValue {
        let q = r.group ?? GroupRequest()
        guard let v = q.version, v >= HostProtocol.groupsVersion else {
            throw HostError(.version, "this request comes from an older doz: update it (nothing was done)")
        }
        switch r.op {
        case .groupList:
            var all: [GroupDetail] = []
            for g in groups.records() { all.append(await groupDetail(g)) }
            return try JSONValue(encoding: GroupListing(groups: all))
        case .groupShow:
            guard let n = q.name else { throw HostError(.usage, "which group? doz group show G") }
            return try JSONValue(encoding: await groupDetail(try groupRecord(n)))
        default:
            break
        }
        guard !readOnly else { throw HostError(.unavailable, "\(r.op.rawValue) needs the daemon") }
        await workspaceGate.lock("groups")
        defer { workspaceGate.unlock("groups") }
        switch r.op {
        case .groupNew: return try JSONValue(encoding: try await groupNew(q))
        case .groupAdd: return try JSONValue(encoding: try await groupAdd(q))
        case .groupRemove: return try JSONValue(encoding: try await groupRemove(q))
        case .groupDelete: return try JSONValue(encoding: try await groupDelete(q))
        case .groupEdit: return try JSONValue(encoding: try await groupEdit(q))
        case .groupStart: return try JSONValue(encoding: try await groupStart(q, who: acting(r)))
        case .groupStop: return try JSONValue(encoding: try await groupStop(q))
        default: throw HostError(.invalid, "not a group operation: \(r.op.rawValue)")
        }
    }

    nonisolated func groupRecord(_ n: String) throws -> GroupRecord {
        guard let g = try groups.read(n) else { throw HostError(.notFound, "\(n) is not a workspace group (doz group ls)") }
        return g
    }

    /// The group's own folder: the record's, else `<projects_dir>/<G>`.
    nonisolated func groupFolder(_ g: GroupRecord) -> String { g.folder ?? Workspace.defaultPath(name: g.name) }

    // MARK: reading

    /// The group as `group show` says it: its manager (position and role apart), each member and who watches it, its room,
    /// services and schedules.
    func groupDetail(_ g: GroupRecord) async -> GroupDetail {
        var manager: GroupManagerRow?
        if let m = g.manager {
            let trusted = botIsTrusted(m.bot)
            var role = trusted ? "superadmin (trusted)" : "no superadmin"
            if m.actsAsYou { role += " — its role is recorded and shown, never enforced: it runs as you" }
            var running: Bool?
            var state = "not started"
            if let s = m.session, let rec = mac.records().sessions[s] {
                let up = await mac.isRunning(s)
                running = up
                if let k = rec.keep, k.stoppedAt != nil || k.waiting != nil { state = "needs you" }
                else { state = up ? "running" : "stopped" }
            } else if m.session != nil { running = false; state = "stopped" }
            manager = GroupManagerRow(name: m.bot, isolation: m.isolation, isolationWords: GroupManager.isolationWords(m.isolation),
                                      actsAsYou: m.actsAsYou, trusted: trusted, roleWords: role, session: m.session, running: running, state: state,
                                      agent: bots.readOrEmpty().bot(m.bot)?.agent)
        }
        var rows: [GroupMemberRow] = []
        for member in g.members {
            let w = member.workspace
            let rec = try? workspaces.read(w)
            let own = rec?.manager.map { $0.bot ?? $0.name }
            let seat = g.seats.first { $0.workspace == w }
            let live = rec?.agents.filter { $0.endedAt == nil } ?? []
            var running = 0
            var problems: [String] = []
            for a in live {
                // Counted from what runs now (a session's holder, a sandbox's phase), never from the record alone: after a
                // reboot a worker that was not kept is gone, and is counted as not running.
                if !readOnly, a.stoppedAt == nil, a.pendingAt == nil, a.place.elsewhere == nil {
                    if await workspacePlaceRunning(a.place) { running += 1 }
                } else if readOnly, a.stoppedAt == nil, a.pendingAt == nil, let sess = a.place.session, a.place.mac == true,
                          mac.records().sessions[sess] != nil, await mac.isRunning(sess) { running += 1 }
                if let s = a.place.session, let k = mac.records().sessions[s]?.keep {
                    if k.stoppedAt != nil { problems.append("\(a.name) stopped restarting" + (k.stoppedWhy.map { ": \($0)" } ?? "")) }
                    else if let why = k.waiting { problems.append("\(a.name) is waiting for \(why)") }
                }
            }
            if rec == nil { problems.append("\(w) is gone (deleted or renamed): doz group remove \(g.name) \(w)") }
            let seatWords: String
            if g.manager == nil { seatWords = "no seat (the group has no manager)" }
            else if seat?.inRoom == true { seatWords = "\(g.manager!.bot)'s seat in #\(seat?.room ?? "?")" }
            else { seatWords = "\(g.manager!.bot) has no seat yet" + (seat?.note.map { " (\($0))" } ?? "") }
            rows.append(GroupMemberRow(workspace: w, manager: own, watcher: GroupPolicy.watcher(memberManager: own, groupManager: g.manager?.bot),
                                       watcherWords: GroupPolicy.watcherWords(w, memberManager: own, groupManager: g.manager?.bot),
                                       seat: seat?.inRoom == true, seatWords: seatWords, room: rec?.mainRoom?.chatRoom,
                                       agents: live.count, running: running, openRun: rec?.runs.last(where: \.isOpen)?.id, problems: problems))
            // The manager's program: its bot's, else (799: an external manager — `external: { bot: lia }`, no kind) what its
            // live session on this Mac runs, so the group's drawing gives it its program's body rather than "unknown".
            rows[rows.count - 1].managerAgent = own.flatMap { b in
                bots.readOrEmpty().bot(b)?.agent ?? rec?.agents.lazy
                    .filter { ($0.participant ?? $0.bot ?? $0.name) == b && $0.endedAt == nil }
                    .compactMap { $0.place.session.flatMap { self.mac.records().sessions[$0]?.argv } }
                    .compactMap(Self.agentProgram).first
            }
        }
        var roomMembers: [String]?
        if !readOnly, let room = g.room, let chat = workspaceChat, await chat.readiness() == .ready { roomMembers = try? chat.members(room: room) }
        let owner = "group:" + g.name
        var services: [ServiceRow] = []
        for s in ServiceStore.read(store).services.values.filter({ $0.owner == owner }).sorted(by: { $0.name < $1.name }) { services.append(await serviceRow(s)) }
        let schedules = ScheduleStore.read(store).schedules.values.filter { $0.owner == owner }.sorted { $0.name < $1.name }.map { SchedulePolicy.row($0) }
        return GroupDetail(name: g.name, createdAt: g.createdAt, manager: manager, members: rows, room: g.room, roomMembers: roomMembers,
                           folder: groupFolder(g), defaults: g.defaults, services: services, schedules: schedules, notes: nil)
    }

    /// The Agent holds `superadmin`, everywhere and current.
    nonisolated func botIsTrusted(_ bot: String) -> Bool {
        let now = Date()
        return ((try? grantStore.read().grants) ?? []).contains {
            $0.subject == GrantSubject.bot(bot).stored && $0.role == "superadmin" && $0.scope == GrantScope.everywhere.stored && $0.isActive(now)
        }
    }

    // MARK: changing

    func groupNew(_ q: GroupRequest) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "the group's name? doz group new G --manager AGENT") }
        if let why = GroupPolicy.nameRefusal(n, workspaces: Set(workspaces.names()), groups: Set(groups.names())) {
            throw HostError(groups.exists(n) ? .exists : .invalid, why)
        }
        var g = GroupRecord(name: n)
        if let f = q.folder {
            var isDir: ObjCBool = false
            guard f.hasPrefix("/"), FileManager.default.fileExists(atPath: f, isDirectory: &isDir), isDir.boolValue else {
                throw HostError(.invalid, "--folder \(f): not a folder on this Mac (an absolute path to an existing folder)")
            }
            let real = WorkspaceStore.resolved(f), st = WorkspaceStore.resolved(store.root.path)
            if real == st || real.hasPrefix(st + "/") { throw HostError(.invalid, "--folder \(DisplayPath.tilde(f)): never the store") }
            g.folder = real
        }
        if let m = q.manager {
            guard let b = bots.readOrEmpty().bot(m), !b.retired else { throw HostError(.notFound, "there is no agent \(m) (doz agent ls) — make it first: doz agent new \(m)") }
            if let other = groups.managedBy(m).first {
                throw HostError(.exists, "\(m) is the group \(other.name)'s manager already: an agent manages one group")
            }
            // How it runs, as its record says — an agent made from a conversation you already ran keeps its session and its
            // Remote Control: naming it starts, stops and changes nothing of it.
            let iso = b.isolation.default
            if iso == "unfenced" && q.confirmed != true {
                throw HostError(.usage, "\(m) runs with No fence: as the group manager it acts as you, with your files and your logins — confirm it at a terminal, or --yes")
            }
            var gm = GroupManager(bot: m, isolation: iso, session: b.session)
            if iso == "unfenced" { gm.confirmedActsAsYou = true }
            g.manager = gm
        }
        let index = groups.index()
        for w in q.members ?? [] {
            if let why = GroupPolicy.addRefusal(w, group: n, exists: workspaces.exists(w), index: index) { throw HostError(.exists, why) }
            if !g.has(w) { g.members.append(GroupMember(workspace: w)) }
        }
        try groups.write(g)
        try? groups.append(n, GroupLogEntry(action: "created", agent: g.manager?.bot))
        for w in g.memberNames {
            try? groups.append(n, GroupLogEntry(action: "member-added", workspace: w))
            try? workspaces.append(w, WorkspaceLogEntry(by: "you", action: "group-joined", reason: n))
        }
        var notes: [String] = []
        // The group room: the group manager, each member's manager and you.
        if let chat = workspaceChat, await chat.readiness() == .ready {
            do {
                if try chat.rooms().contains(n) { notes.append("there is a room #\(n) already: it is the group room") }
                else { try chat.makeRoom(n) }
                g.room = n
                try groups.write(g)
            } catch { notes.append("the group room #\(n) was not made: \(HostError.from(error).message)") }
        } else {
            notes.append("chat is not ready: the group has no room yet (doz group add \(n) makes it once chat runs)")
        }
        notes += await groupReconcile(n)
        var d = await groupDetail(try groupRecord(n))
        if let m = d.manager, m.state != "running" { notes.append("nothing was started — to run \(m.name): doz group start \(n)") }
        d.notes = notes.isEmpty ? nil : notes
        TimelineSignal.poke(store.root.path, .workspace)
        return d
    }

    func groupAdd(_ q: GroupRequest) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "which group? doz group add G W…") }
        var g = try groupRecord(n)
        let adding = q.members ?? []
        guard !adding.isEmpty else { throw HostError(.usage, "which workspaces? doz group add \(n) W…") }
        let index = groups.index()
        for w in adding {
            if let why = GroupPolicy.addRefusal(w, group: n, exists: workspaces.exists(w), index: index) { throw HostError(.exists, why) }
        }
        var added: [String] = []
        for w in adding where !g.has(w) { g.members.append(GroupMember(workspace: w)); added.append(w) }
        try groups.write(g)
        for w in added {
            try? groups.append(n, GroupLogEntry(action: "member-added", workspace: w))
            try? workspaces.append(w, WorkspaceLogEntry(by: "you", action: "group-joined", reason: n))
        }
        var notes = await groupReconcile(n)
        if let m = g.manager, !(await mac.isRunning(groupManagerSession(g, try? bots.read().bot(m.bot)))) {
            notes.append("nothing was started — to run \(m.bot): doz group start \(n)")
        }
        if added.isEmpty { notes.insert("nothing to add: \(adding.joined(separator: ", ")) \(adding.count == 1 ? "is" : "are") in \(n) already", at: 0) }
        var d = await groupDetail(try groupRecord(n))
        d.notes = notes.isEmpty ? nil : notes
        return d
    }

    func groupRemove(_ q: GroupRequest) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "which group? doz group remove G W") }
        var g = try groupRecord(n)
        let removing = q.members ?? []
        for w in removing where !g.has(w) { throw HostError(.notFound, "\(w) is not a member of \(n) (doz group show \(n))") }
        var notes: [String] = []
        for w in removing {
            notes += await groupSeatTakeAway(g, w)
            g.members.removeAll { $0.workspace == w }
            g.seats.removeAll { $0.workspace == w }
        }
        try groups.write(g)
        for w in removing {
            try? groups.append(n, GroupLogEntry(action: "member-removed", workspace: w))
            try? workspaces.append(w, WorkspaceLogEntry(by: "you", action: "group-left", reason: n))
        }
        notes += await groupReconcile(n)
        var d = await groupDetail(try groupRecord(n))
        d.notes = notes.isEmpty ? nil : notes
        return d
    }

    func groupDelete(_ q: GroupRequest) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "which group? doz group rm G") }
        let g = try groupRecord(n)
        if !g.members.isEmpty && q.releaseMembers != true {
            throw HostError(.invalidPhase, "\(n) has members (\(g.memberNames.joined(separator: ", "))): --release-members takes the references away (the workspaces are untouched)")
        }
        let owner = "group:" + n
        let svc = ServiceStore.read(store).services.values.filter { $0.owner == owner }.map(\.name)
        let sch = ScheduleStore.read(store).schedules.values.filter { $0.owner == owner }.map(\.name)
        if !svc.isEmpty || !sch.isEmpty {
            throw HostError(.invalidPhase, "\(n) still owns " + (svc.map { "the service \($0)" } + sch.map { "the schedule \($0)" }).joined(separator: ", ")
                            + ": remove them first (doz service rm, doz schedule rm)")
        }
        let d = await groupDetail(g)
        var notes: [String] = []
        for w in g.memberNames {
            notes += await groupSeatTakeAway(g, w)
            try? workspaces.append(w, WorkspaceLogEntry(by: "you", action: "group-left", reason: n))
        }
        try groups.remove(n)
        if let r = g.room { notes.append("the group room #\(r) stays, with its history (doz chat room archive \(r) to put it away)") }
        var out = d
        out.notes = ["the group \(n) is gone; its members are untouched"] + notes
        TimelineSignal.poke(store.root.path, .workspace)
        return out
    }

    /// The group's shared defaults: kept beside it as the bytes the CLI sent (checked there), 0600, written atomically;
    /// nothing of a member changes now — each takes them at its next up.
    func groupEdit(_ q: GroupRequest) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "which group? doz group edit G --defaults FILE") }
        var g = try groupRecord(n)
        var notes: [String] = []
        if q.clearDefaults == true {
            try? MacFenceHostFS.remove(groups.folder(n) + "/" + GroupStore.defaultsFile)
            g.defaults = nil
            try groups.write(g)
            try? groups.append(n, GroupLogEntry(action: "defaults-cleared"))
            notes.append("its members take no shared defaults from their next up")
        } else if let t = q.defaultsText {
            let d = Data(t.utf8)
            guard d.count <= GroupStore.maximumDefaultsBytes else { throw HostError(.invalid, "the defaults file is over 256 KiB") }
            try MacFenceHostFS.writeAtomically(d, dir: groups.folder(n), name: GroupStore.defaultsFile)
            g.defaults = WorkspaceBrief(refs: [], sha256: WorkspaceStore.sha256(d), bytes: d.count, updatedAt: Date())
            try groups.write(g)
            try? groups.append(n, GroupLogEntry(action: "defaults-set", reason: String(WorkspaceStore.sha256(d).prefix(12))))
            notes.append("the lowest layer of each member's plan from its next up — a member's own value wins; nothing restarts now")
        } else {
            throw HostError(.usage, "what? --defaults FILE or --clear-defaults")
        }
        var out = await groupDetail(try groupRecord(n))
        out.notes = notes
        return out
    }

    // MARK: the group manager running

    /// The group manager's session on this Mac: its agent's bound session (one made from a conversation you ran), else the
    /// group's recorded one, else the group's name (one namespace with the workspaces, so it never is a manager's).
    nonisolated func groupManagerSession(_ g: GroupRecord, _ b: BotRecord?) -> String {
        b?.session ?? g.manager?.session ?? ManagerLaunch.sessionName(workspace: g.name)
    }

    /// What the group manager is told at its start: the group, its members and its seats.
    nonisolated func groupStartText(_ g: GroupRecord, bot: String, inbox: Bool = false) -> String {
        var s = "You are \(bot), the group manager of the workspace group \(g.name).\n"
        s += "Your group room in chat: \(g.room ?? "none yet")\n\n"
        s += "A workspace group is several workspaces run side by side. You belong to none of them: you hold a seat in each — you are in its main room and read it (Dozable posts its agents' health there), you may read the workspace and its run journal and post in its room, and you ask before you start or end anything there. A member with no manager of its own reports to you.\n\n"
        s += "## Its members\n\n"
        for w in g.memberNames {
            let rec = try? workspaces.read(w)
            s += "- \(w): room #\(rec?.mainRoom?.chatRoom ?? w)" + (rec?.manager.map { ", its manager \($0.bot ?? $0.name)" } ?? ", no manager: it reports to you") + "\n"
        }
        s += inbox
            ? "\nWhat is said to you in these rooms arrives in this session by itself, as a note from the chat server with the room, the sender and how to answer (dozchat send ROOM --re MSG_ID). Read a member's run journal with dozchat journal --in W. Say in the group room what needs the owner.\n"
            : "\nRead your rooms with dozchat, and say in the group room what needs the owner.\n"
        s += ManagerKickoff.commandRule + "\n"
        s += ManagerKickoff.roomManners + "\n"
        return s
    }

    func groupStart(_ q: GroupRequest, who: Acting) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "which group? doz group start G") }
        var g = try groupRecord(n)
        guard let m = g.manager else { throw HostError(.invalidPhase, "\(n) has no group manager — doz group new \(n) --manager AGENT") }
        guard let b = try bots.read().bot(m.bot), !b.retired else { throw HostError(.notFound, "there is no agent \(m.bot) you keep (doz agent ls)") }
        let place = groupManagerSession(g, b)
        var notes: [String] = []
        // Already running (an agent made from a conversation you already run, or started before): bound, nothing started.
        if mac.records().sessions[place] != nil, await mac.isRunning(place) {
            if g.manager?.session != place { g.manager?.session = place; try groups.write(g) }
            try? groups.append(n, GroupLogEntry(by: who.words, action: "manager-bound", agent: m.bot, reason: place))
            notes.append("\(m.bot) is running already: bound to its session \(place) on this Mac, nothing started")
            // 794 (B1): reached by inbox in that session, like one Dozable starts.
            do {
                notes += try await managerInbox(m.bot, isolation: mac.records().sessions[place]?.fence != nil ? .fenced : .unfenced, place: place, group: n)
            } catch { notes.append(HostError.from(error).message) }
            notes += await groupReconcile(n)
            var d = await groupDetail(try groupRecord(n))
            d.notes = notes
            return d
        }
        let iso: ManagerIsolation
        switch b.isolation.default {
        case "fenced": iso = .fenced
        case "unfenced":
            guard m.confirmedActsAsYou == true || q.confirmed == true else {
                throw HostError(.usage, "\(m.bot) runs with No fence: it acts as you — confirm it at a terminal, or --yes")
            }
            iso = .unfenced
        case "elsewhere": throw HostError(.invalid, "\(m.bot) runs elsewhere: Dozable does not start it (it holds its own token)")
        default: throw HostError(.notImplemented, "a group manager in a Sandbox is not started by Dozable yet: make it Fenced or No fence (doz agent set \(m.bot) --isolation fenced)")
        }
        if iso == .unfenced, let why = ActingFor.keepRefusal(who, agent: m.bot, fenced: false, bypass: false, agentsActAsYou: agentsActAsYou) {
            throw HostError(.notPermitted, why)
        }
        if let no = stubVMRefusal(m.bot, isolation: iso) { throw no }
        // A record of that name that is not this manager's (another mode, or one gone or ended for good) never blocks the
        // start: replaced, and said.
        var restart = false
        if let rec = mac.records().sessions[place] {
            let mode = (rec.fence != nil) == (iso == .fenced)
            let ours = rec.fence?.secrets?.contains { $0.bot == m.bot } ?? (iso == .unfenced)
            if mode && ours { restart = true } else {
                await mac.forget(place)
                try? groups.append(n, GroupLogEntry(by: "doz", action: "session-replaced", agent: m.bot, reason: place))
                notes.append("an earlier session record named \(place) (not \(m.bot)'s as it runs now) was replaced")
            }
        }
        // 794 (B1): a Claude Code group manager reads its rooms by inbox, in the session it is started in.
        notes += try await managerInbox(m.bot, isolation: iso, place: place, group: n)
        let inbox = (try? bots.read().bot(m.bot))?.deliver == "inbox"
        // Its folder: the group's own; its room: the group room.
        let folder = groupFolder(g)
        var rec = WorkspaceRecord(name: n, createdAt: g.createdAt, brief: WorkspaceBrief(sha256: "", bytes: 0, updatedAt: g.createdAt),
                                  folders: g.folder.map { [WorkspaceFolder(path: $0, main: true)] } ?? [])
        if let r = g.room { rec.rooms = [WorkspaceRoom(label: r, chatRoom: r, main: true)] }
        _ = folder
        let launched: (fingerprint: String, notes: [String])
        do {
            launched = try await workspaceLaunchManager(rec, bot: m.bot, isolation: iso, place: place, restart: restart,
                                                        startText: groupStartText(g, bot: m.bot, inbox: inbox))
        } catch where restart {
            // The old record could not be reopened: replaced, then started fresh.
            await mac.forget(place)
            try? groups.append(n, GroupLogEntry(by: "doz", action: "session-replaced", agent: m.bot, reason: place))
            notes.append("the earlier session \(place) could not be resumed (\(HostError.from(error).message)): started fresh")
            launched = try await workspaceLaunchManager(rec, bot: m.bot, isolation: iso, place: place, restart: false,
                                                        startText: groupStartText(g, bot: m.bot, inbox: inbox))
        }
        notes += launched.notes
        // Kept: restarted on death and at login like any kept agent (keeping is consenting — by whoever started it).
        let running = await mac.isRunning(place)
        await mac.updateRecord(place) { r in
            var k = r.keep ?? MacKeep(since: Date())
            k.stoppedAt = nil; k.stoppedWhy = nil; k.restarts = []; k.askID = nil; k.askRoom = nil
            k.upSince = running ? (r.openedAt ?? Date()) : nil
            r.keep = k
        }
        await recordKeep(place, by: who)
        syncLoginItemForKeepers()
        g = try groupRecord(n)
        g.manager?.session = place
        try groups.write(g)
        try? groups.append(n, GroupLogEntry(by: who.words, action: "manager-started", agent: m.bot, reason: "\(iso.rawValue) \(place) fp \(launched.fingerprint)"))
        note(nil, "group \(n): manager \(m.bot) started (\(iso.rawValue), \(place)), kept")
        notes += await groupReconcile(n)
        var d = await groupDetail(try groupRecord(n))
        d.notes = notes.isEmpty ? nil : notes
        return d
    }

    func groupStop(_ q: GroupRequest) async throws -> GroupDetail {
        guard let n = q.name else { throw HostError(.usage, "which group? doz group stop G") }
        let g = try groupRecord(n)
        guard let m = g.manager else { throw HostError(.invalidPhase, "\(n) has no group manager") }
        let place = groupManagerSession(g, try? bots.read().bot(m.bot))
        var notes: [String] = []
        if mac.records().sessions[place] != nil {
            // Unkept first (a person's stop is never a crash), then ended — its conversation kept for the next start.
            await mac.updateRecord(place) { $0.keep = nil }
            keeperPending.remove(place)
            syncLoginItemForKeepers()
            if await mac.isRunning(place) {
                try await stopManager(.fenced, place)
                notes.append("\(m.bot) stopped (not kept until doz group start \(n))")
            } else {
                notes.append("\(m.bot) was not running (no longer kept)")
            }
        } else {
            notes.append("\(m.bot) has no session on this Mac: nothing to stop")
        }
        try? groups.append(n, GroupLogEntry(action: "manager-stopped", agent: m.bot, reason: place))
        var d = await groupDetail(try groupRecord(n))
        d.notes = notes
        return d
    }

    // MARK: seats

    /// Make the group manager's seat in every member (its main room) and the group room's members (the group manager and
    /// each member's manager): invited as you; what could not be done is recorded on the seat and said. Idempotent — a
    /// daemon's start, a member's new room or a chat restart reconcile again. Called under the `groups` gate.
    @discardableResult
    func groupReconcile(_ n: String) async -> [String] {
        guard var g = try? groups.read(n) else { return [] }
        var notes: [String] = []
        let chat = workspaceChat
        let ready = await chat?.readiness() == .ready
        var seats: [GroupSeat] = []
        for w in g.memberNames {
            guard let m = g.manager else { continue }
            let room = (try? workspaces.read(w))?.mainRoom?.chatRoom
            let had = g.seats.first { $0.workspace == w }
            guard let room else {
                seats.append(GroupSeat(workspace: w, room: nil, inRoom: false, note: "\(w) has no main room"))
                continue
            }
            guard ready, let chat else {
                seats.append(GroupSeat(workspace: w, room: room, inRoom: had?.inRoom == true && had?.room == room, note: "chat is not ready"))
                continue
            }
            do {
                if try chat.invite(room: room, name: m.bot) {
                    try? groups.append(n, GroupLogEntry(action: "seat", workspace: w, agent: m.bot, room: room))
                    try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "bot-invited", agent: m.bot, room: room))
                }
                seats.append(GroupSeat(workspace: w, room: room, inRoom: true))
            } catch {
                let why = HostError.from(error).message
                seats.append(GroupSeat(workspace: w, room: room, inRoom: false, note: why))
                notes.append("\(m.bot) has no seat in \(w) yet: \(why)")
            }
        }
        g.seats = seats
        // The group room.
        if ready, let chat {
            if g.room == nil, (try? chat.rooms().contains(n)) == false {
                if (try? chat.makeRoom(n)) != nil { g.room = n }
            }
            if let room = g.room {
                var want: [String] = g.manager.map { [$0.bot] } ?? []
                for w in g.memberNames {
                    if let rec = try? workspaces.read(w), let mm = rec.manager, mm.endedAt == nil { want.append(mm.participant ?? mm.bot ?? mm.name) }
                }
                for p in want {
                    do { try chat.invite(room: room, name: p) } catch {
                        notes.append("\(p) was not invited to the group room #\(room): \(HostError.from(error).message)")
                    }
                }
            }
        }
        try? groups.write(g)
        return notes
    }

    /// Take the group manager's seat out of member `w`: out of its main room — unless it is an agent of that workspace in
    /// its own right. The member is otherwise untouched.
    func groupSeatTakeAway(_ g: GroupRecord, _ w: String) async -> [String] {
        guard let m = g.manager, let seat = g.seats.first(where: { $0.workspace == w }), seat.inRoom, let room = seat.room else { return [] }
        if let rec = try? workspaces.read(w), rec.agents.contains(where: { ($0.bot == m.bot || $0.name == m.bot) && $0.endedAt == nil }) {
            return ["\(m.bot) stays in #\(room): it is an agent of \(w) in its own right"]
        }
        guard let chat = workspaceChat, await chat.readiness() == .ready else {
            return ["chat is not ready: take \(m.bot) out of #\(room) yourself once it runs (/remove @\(m.bot) in that room)"]
        }
        do {
            if try chat.removeFromRoom(room: room, name: m.bot) {
                try? groups.append(g.name, GroupLogEntry(action: "seat-removed", workspace: w, agent: m.bot, room: room))
            }
            return []
        } catch {
            return ["\(m.bot) is still in #\(room): \(HostError.from(error).message)"]
        }
    }

    /// A member renamed (`to`) or deleted (nil): its group's reference follows — the one writer of membership is the group.
    func groupMemberFollows(_ old: String, to new: String?) async {
        guard !readOnly, let n = groups.groupOf(old) else { return }
        await workspaceGate.lock("groups")
        defer { workspaceGate.unlock("groups") }
        guard var g = try? groups.read(n), let i = g.members.firstIndex(where: { $0.workspace == old }) else { return }
        if let new {
            g.members[i].workspace = new
            if let j = g.seats.firstIndex(where: { $0.workspace == old }) { g.seats[j].workspace = new }
            try? groups.write(g)
            try? groups.append(n, GroupLogEntry(by: "doz", action: "member-renamed", workspace: new, reason: "was \(old)"))
        } else {
            g.members.remove(at: i)
            g.seats.removeAll { $0.workspace == old }
            try? groups.write(g)
            try? groups.append(n, GroupLogEntry(by: "doz", action: "member-removed", workspace: old, reason: "the workspace was deleted"))
        }
    }

    /// At a daemon's start and when chat comes up: every group's seats again (best effort, under the `groups` gate).
    func groupsReconcileAll() async {
        guard !readOnly else { return }
        await workspaceGate.lock("groups")
        defer { workspaceGate.unlock("groups") }
        for n in groups.names() { _ = await groupReconcile(n) }
    }
}

