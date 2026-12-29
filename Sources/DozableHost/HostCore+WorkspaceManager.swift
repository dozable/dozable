import CryptoKit
import Darwin
import DozableKit
import Foundation

// A workspace's manager, started from its bot (`doz workspace start | stop`). The order of a start: the set-up check
// (nothing written on a refusal) → the bot invited to the main room → the kick-off (the brief as your first message, ONCE:
// `flags.startedAt`) → the bot's token as a bot-held launch secret (fenced, VM) or a 0600 file (unfenced, only when named)
// → the session or sandbox → the record. `docs/engineering/workspaces.md` ("The manager").

/// What one launch of a manager needs, decided by the core (`ManagerLauncher.launch`).
public struct ManagerLaunchOrder: Equatable, Sendable {
    public var workspace: String
    public var bot: String
    public var isolation: ManagerIsolation
    /// The session's (or sandbox's) name.
    public var place: String
    /// Its folder: the workspace's main folder, else `<projects_dir>/<workspace>`.
    public var workdir: String
    public var plan: ManagerLaunch.Plan
    /// START's text.
    public var start: Data
    /// Its session or sandbox exists from an earlier start: opened again (its conversation resumed), never made anew.
    public var restart: Bool
    public var agent: String
    public var account: String?
    public var model: String?
    /// Its network permissions: the workspace's default, else `locked`.
    public var permissions: String
    /// 775: the workspace's sites on top of it (host names).
    public var sites: [String] = []
}

/// What the core knows of a manager's place: there at all, running now, and the bot whose bot-held secret its record
/// carries (it is this workspace's manager's own, not a stranger of the same name).
public struct ManagerPlaceInfo: Equatable, Sendable {
    public var exists: Bool
    public var running: Bool
    public var heldBy: String?
    public init(exists: Bool = false, running: Bool = false, heldBy: String? = nil) { self.exists = exists; self.running = running; self.heldBy = heldBy }
}

/// How a manager is started and stopped — the daemon's (`DaemonManagerLauncher`: `macOpen`/`macReopen`/`macEnd` and the
/// sandbox create/start/run/shutdown paths), or a test's fake.
public protocol ManagerLauncher: Sendable {
    func info(isolation: ManagerIsolation, place: String) async -> ManagerPlaceInfo
    /// Start it; answers what to say.
    func launch(_ o: ManagerLaunchOrder) async throws -> [String]
    /// Stop it (only called while it runs); keeps its record, disk and conversation.
    func stop(isolation: ManagerIsolation, place: String) async throws
    /// 805 (D-F19): open the agent's OWN session on this Mac again — its program has ended — from its record: the same
    /// conversation, its own command and flags (as a kept agent is resumed), never a fresh one. Answers what to say.
    func resume(place: String) async throws -> [String]
}

extension ManagerLauncher {
    public func resume(place: String) async throws -> [String] {
        throw HostError(.notImplemented, "this launcher does not resume a session on this Mac")
    }
}

/// The daemon's launcher: the core's own paths.
final class DaemonManagerLauncher: ManagerLauncher, @unchecked Sendable {
    weak var core: HostCore?
    init(core: HostCore) { self.core = core }
    func info(isolation: ManagerIsolation, place: String) async -> ManagerPlaceInfo {
        await core?.managerPlaceInfo(isolation, place) ?? ManagerPlaceInfo()
    }
    func launch(_ o: ManagerLaunchOrder) async throws -> [String] {
        guard let core else { throw HostError(.unavailable, "the daemon is stopping") }
        return try await core.launchManager(o)
    }
    func stop(isolation: ManagerIsolation, place: String) async throws {
        guard let core else { throw HostError(.unavailable, "the daemon is stopping") }
        try await core.stopManager(isolation, place)
    }
    func resume(place: String) async throws -> [String] {
        guard let core else { throw HostError(.unavailable, "the daemon is stopping") }
        return try await core.resumeAgentSession(place)
    }
}

extension HostCore {
    var managerLauncher: any ManagerLauncher { managerLauncherOverride ?? DaemonManagerLauncher(core: self) }

    // MARK: the record's manager (`--manager` on new and edit)

    /// The manager's entry for `bot` in workspace `w`: the bot exists, is not retired, does not run elsewhere; its
    /// isolation resolved (unfenced only when named).
    func workspaceManagerEntry(bot: String, asked: String?, workspace w: String, at: Date) throws -> WorkspaceAgent {
        if let why = ChatNames.refusal(bot) { throw HostError(.invalid, why) }
        guard let b = try bots.read().bot(bot) else { throw HostError(.notFound, "there is no agent \(bot) you keep (doz agent ls)") }
        if let at = b.retiredAt { throw BotName.retiredRefusal(bot, at) }
        guard b.isolation.default != "elsewhere" else {
            throw HostError(.invalid, "an agent elsewhere runs on its own machine; Dozable never starts it — choose an agent that runs here")
        }
        let iso = try ManagerIsolation.resolve(asked: asked, botDefault: b.isolation.default)
        if iso == .unfenced, let no = unfencedManagerRefusal() { throw no }
        let s = ManagerLaunch.sessionName(workspace: w)
        return WorkspaceAgent(name: bot, role: "manager", place: iso == .vm ? .sandbox(s) : .macSession(s), startedBy: "you", startedAt: at,
                              bot: bot, isolation: iso.rawValue)
    }

    /// Whether a workspace's manager entry runs now.
    func managerRunning(_ a: WorkspaceAgent) async -> Bool {
        guard a.isManager, let place = a.place.sandbox ?? a.place.session else { return false }
        return await managerLauncher.info(isolation: ManagerIsolation(rawValue: a.isolation ?? "fenced") ?? .fenced, place: place).running
    }

    /// bot → the workspace where it runs as a manager now.
    func runningManagers() async -> [String: String] {
        var out: [String: String] = [:]
        for w in workspaces.records() {
            for a in w.agents where a.isManager {
                if let b = a.bot, out[b] == nil, await managerRunning(a) || startingWorkspaces.contains(w.name) { out[b] = w.name }
            }
        }
        return out
    }

    // MARK: the set-up check's input

    /// The set-up check's input for `rec`. The start reads everything, the keychain included. A LOOK (`look`: the plan,
    /// `show`) never reads the keychain (`keychainReadable` nil — a locked one shows only at the start), takes chat from its
    /// setting when no daemon runs (`workspaceLookReadiness`) and nothing starts the daemon. The plan's in-memory record also
    /// gives the brief's size (`brief`), whether its room is made or linked when it is (`roomWillBeMade`) and the folders
    /// made with it (`foldersMadeNow`).
    func workspaceSetupInput(_ rec: WorkspaceRecord, look: Bool = false, brief: Int? = nil, roomWillBeMade: Bool = false,
                             foldersMadeNow: Set<String> = []) async -> WorkspaceSetupCheck.Input {
        let (readiness, assumed) = await workspaceLookReadiness(look: look)
        let chat: WorkspaceSetupCheck.Chat
        var roomExists = false
        switch readiness {
        case .off: chat = .off
        case .notReady(let why): chat = .notReady(why)
        case .ready:
            chat = .ready
            if roomWillBeMade || assumed {
                roomExists = true
            } else if let r = rec.mainRoom?.chatRoom {
                roomExists = (try? workspaceChat?.rooms().contains(r)) == true
            }
        }
        let folders = rec.folders.map { f -> WorkspaceSetupCheck.Folder in
            var d: ObjCBool = false
            return .init(path: f.path, exists: foldersMadeNow.contains(f.path)
                         || (FileManager.default.fileExists(atPath: f.path, isDirectory: &d) && d.boolValue))
        }
        let sessions = mac.records().sessions
        // The adopted agents (the manager has its own checks; a worker is added once the workspace has started).
        let agents = rec.agents.filter { !$0.isManager && !$0.isWorker }.map { a -> WorkspaceSetupCheck.Agent in
            if let s = a.place.sandbox { return .init(name: a.name, place: s, kind: "sandbox", exists: managed[s] != nil) }
            if a.place.mac == true, let s = a.place.session {
                return .init(name: a.name, place: a.place.display, kind: "session", exists: sessions[s] != nil)
            }
            return .init(name: a.name, place: a.place.display, kind: "agent", exists: true)
        }
        var manager: WorkspaceSetupCheck.Manager?
        if let m = rec.manager, let bot = m.bot {
            let iso = ManagerIsolation(rawValue: m.isolation ?? "fenced") ?? .fenced
            // 805 (D-F19): an agent that is already a session of its own here takes its seat in it (never "taken").
            let own = iso != .vm ? agentOwnSession(bot, workspace: rec.name) : nil
            let place = own ?? m.place.sandbox ?? m.place.session ?? ManagerLaunch.sessionName(workspace: rec.name)
            let b = bots.readOrEmpty().bot(bot)
            var check = WorkspaceSetupCheck.Manager(bot: bot, known: b != nil, retired: b?.retired ?? false,
                                                    botIsolation: b?.isolation.default ?? "fenced", keeper: b?.token.keeper ?? "none",
                                                    deliver: b?.deliver ?? "poll", isolation: iso.rawValue, agent: b?.agent ?? "?",
                                                    programOnPath: nil, keychainReadable: look ? nil : false, placeName: place)
            if let b {
                // 749: under the stub agent the program is this doz (never the agent's).
                if iso != .vm, let p = ManagerLaunch.program(agent: b.agent), !buildFlavor.isHelper {
                    check.programOnPath = TestSafety.stubAgent() ? true : await mac.programOnPath(p)
                }
                if !look, let v = services.keychain.read(service: botService(bot), account: Keychain.user).value {
                    check.keychainReadable = BotTokens.fingerprint(v) == b.token.fingerprint
                }
            }
            let info = await managerLauncher.info(isolation: iso, place: place)
            // Ours: its record carries this bot's bot-held secret, or this manager was stopped there (a VM's shutdown revokes
            // its secrets), or an unfenced one's token folder is there.
            let ours = own != nil || info.heldBy == bot || m.stoppedAt != nil || (iso == .unfenced && managerTokenFolderExists(place))
            check.placeTaken = info.exists && !ours
            manager = check
        }
        var input = WorkspaceSetupCheck.Input(workspace: rec.name, briefBytes: brief ?? workspaceBriefText(rec)?.utf8.count ?? 0, chat: chat,
                                              mainRoom: rec.mainRoom?.chatRoom, mainRoomExists: roomExists, folders: folders, agents: agents,
                                              manager: manager)
        input.declaredWorkers = rec.declaredWorkers.count
        return input
    }

    /// The other live workspace `bot` runs in (nil: none): as a running manager, or as a worker not ended.
    func liveWorkspace(of bot: String, except w: String) async -> WorkspaceSetupCheck.Entry? {
        var entries: [WorkspaceSetupCheck.Entry] = []
        for r in workspaces.records() where r.name != w {
            for a in r.agents where a.bot == bot {
                if a.isManager { entries.append(.init(workspace: r.name, bot: a.bot, running: await managerRunning(a))) }
                if a.isLiveWorker { entries.append(.init(workspace: r.name, bot: a.bot, running: true, role: "worker")) }
            }
        }
        return WorkspaceSetupCheck.liveElsewhereEntry(bot: bot, workspace: w, entries: entries, starting: startingWorkspaces)
    }

    /// bot → the workspace where it works now, as a worker not ended.
    func liveWorkers() -> [String: String] {
        var out: [String: String] = [:]
        for w in workspaces.records() { for a in w.agents where a.isLiveWorker { if let b = a.bot, out[b] == nil { out[b] = w.name } } }
        return out
    }

    // MARK: start

    /// The start, then the workers declared at `new` (`startDeclaredWorkers`), then (762, F2) every other agent a stop or a
    /// sleep left down (`wakeStoppedAgents`) — so stop → start is a round trip. One that does not start is a note — the
    /// workspace is started either way, and the next start tries it again.
    func workspaceStart(_ w: WorkspaceRequest) async throws -> WorkspaceStarted {
        var s = try await workspaceStartOnce(w)
        let (started, notes) = await startDeclaredWorkers(s.name)
        let (woke, wakeNotes) = await wakeStoppedAgents(s.name)
        guard !started.isEmpty || !notes.isEmpty || !woke.isEmpty || !wakeNotes.isEmpty else { return s }
        s.workers = started.isEmpty ? nil : started
        s.woke = woke.isEmpty ? nil : woke
        s.notes = (s.notes ?? []) + notes + wakeNotes
        if let rec = try? workspaceRecord(s.name) { s.workspace = await workspaceDetail(rec, withBrief: false) }
        return s
    }

    /// 762 (F2): every agent but the manager (the start brought it back) that a stop or a sleep left down — its `stoppedAt` —
    /// brought back exactly as `doz workspace wake` does (`wakeChange`: a worker in place, its conversation resumed; an
    /// adopted agent's session or sandbox), at most `ui.batch_concurrency` at once, under the workspace's gate. Answers who
    /// came back, and a note for each that did not.
    func wakeStoppedAgents(_ n: String) async -> (woke: [String], notes: [String]) {
        await workspaceGate.lock("workspace:" + n)
        defer { workspaceGate.unlock("workspace:" + n) }
        guard let rec = try? workspaceRecord(n), rec.flags.finishedAt == nil, rec.flags.archivedAt == nil,
              rec.agents.contains(where: { $0.endedAt == nil && !$0.isManager && $0.stoppedAt != nil }) else { return ([], []) }
        let plan = await lifecyclePlan(.wake, rec, WorkspaceLifecycle.Options())
        let changes = lifecycleChanges(rec, plan).compactMap { c -> LifecycleChange? in
            let down = c.agents.filter { !$0.isManager && $0.stoppedAt != nil }
            return down.isEmpty ? nil : LifecycleChange(key: c.key, agents: down)
        }
        guard !changes.isEmpty else { return ([], []) }
        lifecycleWorkspaces.insert(n)
        defer { lifecycleWorkspaces.remove(n) }
        let results = await runLifecycle(n, changes, width: plan.queue.width) { c in await self.wakeChange(rec, c) }
        note(nil, "workspace \(n): start brought back \(results.filter(\.ok).count) of \(results.count) agent\(results.count == 1 ? "" : "s") a stop left down")
        return (results.filter(\.ok).map(\.name),
                results.filter { !$0.ok }.map { "\($0.name) did not start again: \($0.text) — doz workspace wake \(n) tries again" })
    }

    func workspaceStartOnce(_ w: WorkspaceRequest) async throws -> WorkspaceStarted {
        let n = try workspaceName(w)
        // 1. Under the gate: the check (nothing written on a refusal), then the mark.
        await workspaceGate.lock("workspaces")
        var rec: WorkspaceRecord
        do {
            rec = try workspaceRecord(n)
            guard rec.flags.archivedAt == nil, rec.flags.finishedAt == nil else {
                throw HostError(.invalidPhase, "\(n) is \(rec.flags.archivedAt != nil ? "archived" : "finished")")
            }
            guard !startingWorkspaces.contains(n) else { throw HostError(.invalidPhase, "\(n) is starting already") }
            guard !lifecycleWorkspaces.contains(n) else {
                throw HostError(.invalidPhase, "\(n) is busy: it is being put to sleep, woken, finished or archived — start it once that is over")
            }
            let gaps = WorkspaceSetupCheck.gaps(await workspaceSetupInput(rec))
            if !gaps.isEmpty {
                throw HostError(.invalidPhase, "\(n) is not fully set up yet:\n" + gaps.map { "  - " + $0.line }.joined(separator: "\n"))
            }
            // 749: under the stub agent a VM manager is refused before anything is posted or made.
            if let m = rec.manager, let no = stubVMRefusal(m.name, isolation: ManagerIsolation(rawValue: m.isolation ?? "fenced") ?? .fenced) {
                throw no
            }
            if let bot = rec.manager?.bot, let other = await liveWorkspace(of: bot, except: n) {
                throw HostError(.exists, WorkspaceSetupCheck.liveElsewhereRefusal(bot: bot, other))
            }
            // 805 (D-F19): a manager that is already a session of its own on this Mac takes its seat in it — in the mode
            // it runs in. A seat recorded in another mode is refused before anything is posted (so the confirmation of an
            // unfenced manager below is about the session that will hold the seat).
            if let m = rec.manager, let bot = m.bot, (m.isolation ?? "fenced") != "vm", let own = agentOwnSession(bot, workspace: n),
               let srec = mac.records().sessions[own] {
                let runs = srec.fence == nil ? "unfenced" : "fenced"
                if (m.isolation ?? "fenced") != runs {
                    throw HostError(.invalid, "\(bot) is already a session on this Mac (@mac/\(own)) that runs \(runs == "unfenced" ? "with No fence" : "fenced") — "
                                    + "its seat binds to that session, so name it so: doz workspace edit \(n) --manager \(bot) --manager-isolation \(runs)")
                }
            }
            // The dashboard asks for the person's confirmation of an unfenced manager (it acts as them): without it, refused —
            // nothing posted, nothing started. The CLI never asks for it (naming --manager-isolation unfenced is the consent).
            if w.confirmRequired == true, let m = rec.manager, m.actsAsYou, w.unfencedConfirmed != true {
                throw HostError(.invalidPhase, "\(m.name) acts as you — confirm it")
            }
            startingWorkspaces.insert(n)
        } catch {
            workspaceGate.unlock("workspaces")
            throw error
        }
        workspaceGate.unlock("workspaces")
        await workspaceGate.lock("workspace:" + n)
        defer {
            startingWorkspaces.remove(n)
            workspaceGate.unlock("workspace:" + n)
        }
        var notes: [String] = []
        let chat = workspaceChat
        let ready = await chat?.readiness() == .ready
        let room = rec.mainRoom?.chatRoom
        // 2. The bot invited to the main room.
        if let bot = rec.manager?.bot, let room, let chat, ready {
            if try chat.invite(room: room, name: bot) {
                try? workspaces.append(n, WorkspaceLogEntry(action: "bot-invited", agent: bot, room: room))
                logAgentJoined(n, agent: bot, room: room)
            }
        }
        // 3. The first run opens (each room's last seq its start marker, as data); the kick-off — the brief, as you, once —
        // is posted AFTER the manager's session is started (below), so a manager reached by inbox has a session to be
        // handed it (posted before, it was marked failed: no running Claude session). A polling manager collects it with
        // its first receive either way. Order: the run opened → the manager started → the brief.
        var kickedOff = false
        var kickoffDue = false
        if rec.flags.startedAt == nil, w.noRun == true {
            // 765: `up --no-run` — started with no run: nothing posted (the goal is posted when a run opens).
            rec = try await workspaceUpdate(n) { r in r.flags.startedAt = Date(); return [] }
            notes.append("no run is open (--no-run): the brief is not posted — doz workspace run \(n) opens one")
        } else if rec.flags.startedAt == nil {
            _ = try? await openRun(n)
            kickoffDue = true
        }
        /// The kick-off, once: the first run's opening message (771: the brief, then any accepted lesson), and `startedAt`.
        /// A post that fails leaves `startedAt` nil — the next start posts it.
        func kickOff() async throws {
            guard kickoffDue else { return }
            kickoffDue = false
            let text = WorkDescription.openingMessage(brief: workspaceBriefText(rec) ?? "", refs: rec.brief.refs, addenda: rec.addenda, goal: nil)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // 782: no description yet — nothing is posted as you; the manager asks in the room what to work on.
                rec = try await workspaceUpdate(n) { r in r.flags.startedAt = Date(); return [] }
                notes.append("no description yet: nothing was posted — the manager asks in the room what to work on")
            } else if let room, let chat, ready {
                try chat.post(room: room, content: text)
                kickedOff = true
                rec = try await workspaceUpdate(n) { r in
                    r.flags.startedAt = Date()
                    return [WorkspaceLogEntry(action: "kicked-off", room: room, sha256: WorkspaceStore.sha256(Data(text.utf8)), bytes: text.utf8.count)]
                }
            } else {
                rec = try await workspaceUpdate(n) { r in r.flags.startedAt = Date(); return [] }
                notes.append("chat is off: the brief was not posted — you drive")
            }
        }
        // No manager: you drive.
        guard let m = rec.manager, let bot = m.bot else {
            try await kickOff()
            note(nil, "workspace \(n) started (no manager)")
            return WorkspaceStarted(name: n, kickedOff: kickedOff, notes: notes.isEmpty ? nil : notes,
                                    workspace: await startDone(n, rec))
        }
        let iso = ManagerIsolation(rawValue: m.isolation ?? "fenced") ?? .fenced
        // 805 (D-F19): an agent that is already a session of its own on this Mac (moved in with `doz agent new --from`, or
        // bound with `agent set --session`) takes its seat IN that session — bound when it runs, resumed with its own flags
        // when it has ended — never a second, fresh program (as `group start` binds a group manager that runs already).
        if iso != .vm, let own = agentOwnSession(bot, workspace: n) {
            let bound: (wasRunning: Bool, notes: [String])
            do { bound = try await bindManagerSeat(n, bot: bot, isolation: iso, own: own) } catch {
                let e = HostError.from(error)
                throw HostError(e.code, "\(bot) did not take its seat in its session \(own): \(e.message)"
                                + (kickoffDue ? " — nothing was posted; doz workspace start \(n) again" : " — doz workspace start \(n) again"))
            }
            notes += bound.notes
            rec = try workspaceRecord(n)
            // Resumed just now and reached by inbox: the brief once its Claude Code has recorded itself (bounded), as below.
            if kickoffDue, !bound.wasRunning, let b = try? bots.read().bot(bot), b.deliver == "inbox",
               !(iso == .fenced ? await managerHeldSessionRecorded(own) : await managerSessionRecorded(own)) {
                notes.append("\(bot)'s Claude Code had not recorded its session yet — the brief may be marked not delivered to it (it is in the room)")
            }
            do { try await kickOff() } catch {
                throw HostError(HostError.from(error).code, "\(bot) took its seat, but the brief could not be posted: \(HostError.from(error).message) — doz workspace start \(n) again posts it")
            }
            return WorkspaceStarted(name: n, kickedOff: kickedOff, manager: bot, isolation: iso.rawValue, session: own,
                                    alreadyRunning: bound.wasRunning ? true : nil, notes: notes, workspace: await startDone(n, rec))
        }
        // A seat that was bound to the agent's own session, which is no longer there: a session of the workspace's own.
        let place = isBoundSeat(m, workspace: n) && agentOwnSession(bot, workspace: n) == nil && m.place.session.map({ mac.records().sessions[$0] == nil }) == true
            ? ManagerLaunch.sessionName(workspace: n)
            : (m.place.sandbox ?? m.place.session ?? ManagerLaunch.sessionName(workspace: n))
        let info = await managerLauncher.info(isolation: iso, place: place)
        if info.running {
            // Its session runs (a start whose brief could not be posted, tried again): the brief now.
            try await kickOff()
            notes.append("\(bot) is running already")
            return WorkspaceStarted(name: n, kickedOff: kickedOff, manager: bot, isolation: iso.rawValue, session: place, alreadyRunning: true,
                                    notes: notes, workspace: await startDone(n, rec))
        }
        // 4–5. Its token and its session — a Claude Code manager reached by inbox in it first (794).
        let launched: (fingerprint: String, notes: [String])
        do {
            notes += try await managerInbox(bot, isolation: iso, place: place, workspace: n)
            launched = try await workspaceLaunchManager(rec, bot: bot, isolation: iso, place: place, restart: info.exists)
        } catch {
            let e = HostError.from(error)
            throw HostError(e.code, "\(bot) did not start: \(e.message)"
                            + (kickoffDue ? " — nothing was posted; doz workspace start \(n) again"
                                          : " — doz workspace start \(n) again (the brief is not posted twice)"))
        }
        notes += launched.notes
        // 6. The record.
        rec = try await workspaceUpdate(n) { r in
            guard let i = r.managerIndex else { return [] }
            r.agents[i].place = iso == .vm ? .sandbox(place) : .macSession(place)
            r.agents[i].stoppedAt = nil
            return [WorkspaceLogEntry(action: "manager-started", agent: bot, place: r.agents[i].place.key, isolation: iso.rawValue,
                                      fingerprint: launched.fingerprint)]
        }
        note(nil, "workspace \(n): manager \(bot) started (\(iso.rawValue), \(place)), token fp \(launched.fingerprint)")
        // 7. The kick-off. A manager reached by inbox: once its Claude Code has recorded itself (bounded), so the brief is
        // handed to it, not failed.
        if kickoffDue {
            if iso != .vm, let b = try? bots.read().bot(bot), b.deliver == "inbox",
               !(iso == .fenced ? await managerHeldSessionRecorded(place) : await managerSessionRecorded(place)) {
                notes.append("\(bot)'s Claude Code had not recorded its session yet — the brief may be marked not delivered to it (it is in its START)")
            }
            do { try await kickOff() } catch {
                throw HostError(HostError.from(error).code, "\(bot) started, but the brief could not be posted: \(HostError.from(error).message) — doz workspace start \(n) again posts it")
            }
        }
        return WorkspaceStarted(name: n, kickedOff: kickedOff, manager: bot, isolation: iso.rawValue, session: place,
                                notes: notes.isEmpty ? nil : notes, workspace: await startDone(n, rec))
    }

    /// The workspace as it is once a start is over (no longer "starting").
    func startDone(_ n: String, _ rec: WorkspaceRecord) async -> WorkspaceDetail {
        startingWorkspaces.remove(n)
        return await workspaceDetail(rec, withBrief: false)
    }

    /// Change the record under the `workspaces` gate: read it again, apply, write, log.
    func workspaceUpdate(_ n: String, _ change: (inout WorkspaceRecord) throws -> [WorkspaceLogEntry]) async throws -> WorkspaceRecord {
        await workspaceGate.lock("workspaces")
        defer { workspaceGate.unlock("workspaces") }
        var r = try workspaceRecord(n)
        let log = try change(&r)
        try workspaces.write(r)
        for e in log { try? workspaces.append(n, e) }
        spaceFramesPoke(n, log.first?.action ?? "the workspace changed")
        return r
    }

    /// The manager's launch: its token, its START, its session or sandbox. Answers the token's fingerprint.
    func workspaceLaunchManager(_ rec: WorkspaceRecord, bot: String, isolation iso: ManagerIsolation, place: String,
                                restart: Bool, startText: String? = nil) async throws -> (fingerprint: String, notes: [String]) {
        guard let b = try bots.read().bot(bot) else { throw HostError(.notFound, "there is no agent \(bot) you keep (doz agent ls)") }
        let pagePort = ChatSettingsView.read().pagePort
        let workdir = try managerFolder(rec)
        let instructions = bots.readInstructions(bot)
        let start = startText.map { Data($0.utf8) } ?? Data(ManagerKickoff.startText(bot: bot, workspace: rec.name, room: rec.mainRoom?.chatRoom ?? rec.name, isolation: iso,
                                                  skills: b.skills, instructions: instructions,
                                                  brief: WorkDescription.goal(brief: workspaceBriefText(rec) ?? "", addenda: rec.addenda),
                                                  refs: rec.brief.refs, inbox: HeldInbox.willBeReachedByInbox(isolation: iso, agent: b.agent, deliver: b.deliver, stub: TestSafety.stubAgent()),
                                                  skillFiles: AgentSkillFiles.paths(AgentSkillFiles.manager, isolation: iso)).utf8)
        var notes: [String] = []
        let fingerprint: String
        let plan: ManagerLaunch.Plan
        switch iso {
        case .fenced, .vm:
            let startFile = iso == .vm ? "~/" + ManagerLaunch.vmStartFolder + "/start.md"
                : MacFence.sessionFolder(try mac.fencePlaces(), session: place) + "/etc/manager/start.md"
            let secret = try botLaunchSecret(bot, port: pagePort)
            fingerprint = secret.fingerprint
            plan = try ManagerLaunch.plan(isolation: iso, agent: b.agent, model: b.model, bot: bot, startFile: startFile, pagePort: pagePort,
                                          fingerprint: fingerprint, readFiles: AgentSkillFiles.readFiles(AgentSkillFiles.manager, isolation: iso))
        case .unfenced:
            let prepared = try await prepareUnfencedManager(rec.name, bot: b, place: place, start: start)
            fingerprint = prepared.fingerprint
            notes += prepared.notes
            plan = try ManagerLaunch.plan(isolation: iso, agent: b.agent, model: b.model, bot: bot, startFile: prepared.startFile,
                                          pagePort: pagePort, fingerprint: fingerprint, tokenFile: prepared.tokenFile, session: place,
                                          readFiles: AgentSkillFiles.readFiles(AgentSkillFiles.manager, isolation: iso))
        }
        let order = ManagerLaunchOrder(workspace: rec.name, bot: bot, isolation: iso, place: place, workdir: workdir, plan: plan, start: start,
                                       restart: restart, agent: b.agent, account: b.account, model: b.model,
                                       permissions: rec.defaults.network ?? "locked", sites: rec.defaults.sites ?? [])
        do {
            notes += try await managerLauncher.launch(order)
        } catch {
            if iso == .unfenced { removeManagerTokenFolder(place) }
            throw error
        }
        return (fingerprint, notes)
    }

    /// The manager's folder: the workspace's main one, else `<projects_dir>/<workspace>` (made 0700).
    func managerFolder(_ rec: WorkspaceRecord) throws -> String {
        if let f = rec.mainFolder?.path { return f }
        let p = Workspace.defaultPath(name: rec.name)
        TestSafety.checkMadeFolder(p)
        do { try MacFenceHostFS.ensureDirectory(p, mode: 0o700) } catch {
            throw HostError(.failed, "cannot make \(DisplayPath.tilde(p)) for the manager: \(error)")
        }
        return WorkspaceStore.resolved(p)
    }

    /// The bot's token as a BOT-HELD launch secret to `host.dozable.internal:<port>`: its value read now (and only while it
    /// is the token recorded) to check it is there; the record carries no item and no value. The reach check holds (the
    /// port is the one the manager is given); there is no source file to check.
    func botLaunchSecret(_ bot: String, port: Int, variable: String = ManagerLaunch.tokenVariable,
                         fileVariable: String = ManagerLaunch.tokenFileVariable) throws -> LaunchSecret {
        guard let b = try bots.read().bot(bot), b.holdsToken else { throw HostError(.invalid, "\(bot)'s token is not held by Dozable — doz agent token \(bot) --new") }
        guard let v = services.keychain.read(service: botService(bot), account: Keychain.user).value,
              BotTokens.fingerprint(v) == b.token.fingerprint else {
            throw HostError(.unavailable, "\(bot)'s token cannot be read from the login keychain — unlock it, or doz agent token \(bot) --new")
        }
        let (host, p) = try LaunchSecrets.destination("\(HostRoute.hostName):\(port)", variable: variable)
        return LaunchSecret(variable: variable, fileVariable: fileVariable, host: host, port: p,
                            fingerprint: CredentialFingerprint.of(v), keychainService: nil, bot: bot)
    }

    // MARK: stop

    /// `doz workspace manager stop W` (`workspace-stop` with `managerOnly`): the manager alone, its conversation kept.
    func workspaceStop(_ w: WorkspaceRequest) async throws -> WorkspaceStopped {
        let n = try workspaceName(w)
        await workspaceGate.lock("workspace:" + n)
        defer { workspaceGate.unlock("workspace:" + n) }
        var rec = try workspaceRecord(n)
        guard let m = rec.manager, let bot = m.bot else {
            return WorkspaceStopped(name: n, stopped: false, notes: ["\(n) has no manager: nothing to stop"],
                                    workspace: await workspaceDetail(rec, withBrief: false))
        }
        let iso = ManagerIsolation(rawValue: m.isolation ?? "fenced") ?? .fenced
        let place = m.place.sandbox ?? m.place.session ?? ManagerLaunch.sessionName(workspace: n)
        guard await managerLauncher.info(isolation: iso, place: place).running else {
            return WorkspaceStopped(name: n, stopped: false, manager: bot, notes: ["\(bot) is not running: nothing to stop"],
                                    workspace: await workspaceDetail(rec, withBrief: false))
        }
        try await managerLauncher.stop(isolation: iso, place: place)
        if iso == .unfenced { removeManagerTokenFolder(place) }
        rec = try await workspaceUpdate(n) { r in
            guard let i = r.managerIndex else { return [] }
            r.agents[i].stoppedAt = Date()
            return [WorkspaceLogEntry(action: "manager-stopped", agent: bot, place: r.agents[i].place.key, isolation: iso.rawValue)]
        }
        note(nil, "workspace \(n): manager \(bot) stopped (its conversation kept)")
        // 805: a seat bound to the agent's own session ends that session, as `group stop` does — its conversation kept; a
        // keep the agent had stays (it is not restarted until the next start: your stop is never a death).
        let bound = isBoundSeat(m, workspace: n)
        return WorkspaceStopped(name: n, stopped: true, manager: bot,
                                notes: [bound
                                    ? "\(bot) stopped — its own session \(place) on this Mac ended, its conversation kept; if it was kept running it stays kept, and is not restarted until doz workspace start \(n) resumes it (the brief is not posted again)"
                                    : "\(bot) stopped; its conversation is kept — doz workspace start \(n) wakes it (the brief is not posted again)"],
                                workspace: await workspaceDetail(rec, withBrief: false))
    }

    // MARK: the daemon's launcher

    func managerPlaceInfo(_ iso: ManagerIsolation, _ place: String) async -> ManagerPlaceInfo {
        switch iso {
        case .vm:
            guard let m = managed[place] else { return ManagerPlaceInfo() }
            let phase = await effectivePhase(m)
            return ManagerPlaceInfo(exists: true, running: phase == .running || phase == .booting, heldBy: m.config.secrets?.first { $0.bot != nil }?.bot)
        case .fenced, .unfenced:
            guard !buildFlavor.isHelper, let rec = mac.records().sessions[place] else { return ManagerPlaceInfo() }
            return ManagerPlaceInfo(exists: true, running: await mac.isRunning(place), heldBy: rec.fence?.secrets?.first { $0.bot != nil }?.bot)
        }
    }

    func launchManager(_ o: ManagerLaunchOrder) async throws -> [String] {
        switch o.isolation {
        case .fenced, .unfenced: return try await launchManagerOnMac(o)
        case .vm: return try await launchManagerInVM(o)
        }
    }

    /// Fenced (`macOpen` with the bot-held secret and START under its etc/) or unfenced (`macOpen` with the token file's
    /// variable); a start after a stop re-opens the same session, resuming its conversation (`macReopen`).
    func launchManagerOnMac(_ o: ManagerLaunchOrder) async throws -> [String] {
        guard !buildFlavor.isHelper else { throw HostError(.notImplemented, BuildFlavor.helperLeavesOut("sessions on this Mac")) }
        let fenced = o.isolation == .fenced
        let secrets = o.plan.secret.map { [$0] }
        if o.restart, let rec = mac.records().sessions[o.place] {
            let located = MacDeckhold.locate()
            guard let holder = located.url else {
                throw HostError(.unavailable, "sessions on this Mac need deckhold-mac beside doz — \(located.why ?? "it is not there")")
            }
            guard (rec.fence != nil) == fenced else {
                throw HostError(.invalid, "the session \(o.place) on this Mac is \(fenced ? "unfenced" : "fenced") — doz sessions end @mac \(o.place) twice, then start again")
            }
            await sessionGate.lock(MacPlace.name)
            defer { sessionGate.unlock(MacPlace.name) }
            let held = await macLearnClaudeID(o.place)
            let how = try await mac.end(o.place)
            if how == .stuck { throw HostError(.failed, "session \(o.place) on this Mac did not end, even after SIGKILL") }
            var now = mac.records().sessions[o.place] ?? rec
            // An unfenced Claude Code is named after its session (an inbox finds it by that name) — also one opened unnamed.
            if !fenced { now.argv = AgentLaunch.namedArgv(now.argv, session: o.place) }
            let r = try await macReopen(o.place, rec: now, holder: holder, fresh: false,
                                        size: .unattached, knownID: held, ended: how.rawValue,
                                        request: HostRequest(.sessionRestart, name: MacPlace.name), extra: agentMacReopenEnvironment(o.plan.environment),
                                        botSecrets: secrets, managerStart: fenced ? o.start : nil)
            return r.notice.map { [$0] } ?? []
        }
        // 749: the stub agent in its place under DOZ_TEST_STUB_AGENT (guarded runs only).
        let program = agentMacProgram(argv: o.plan.argv, environment: o.plan.environment, account: o.account, workspace: o.workspace, name: o.bot, task: nil)
        return try await launchAgentOnMac(AgentMacLaunch(place: o.place, argv: program.argv, workdir: o.workdir, environment: program.environment,
                                                         fenced: fenced, permissions: o.permissions, sites: o.sites, hostPorts: o.plan.hostPorts + workspaceServicePorts(o.workspace),
                                                         account: program.account, secrets: secrets, start: fenced ? o.start : nil,
                                                         startFolder: "manager", bridgesOff: false))
    }

    /// In a micro VM: the sandbox made the first time (`create` with the choices `doz create S --agent A --approvals skip
    /// --permissions P --host-port PORT --folder MAIN [--account] [--model]` sends), the bot-held secret in its record, started,
    /// START copied by one exec, then the session `manager`. A start after a stop starts the same sandbox (its disk kept)
    /// and continues the conversation.
    func launchManagerInVM(_ o: ManagerLaunchOrder) async throws -> [String] {
        if let no = stubVMRefusal(o.bot, isolation: .vm) { throw no }
        guard let secret = o.plan.secret else { throw HostError(.invalid, "a manager in a Sandbox needs its token's launch secret") }
        let env = ProcessInfo.processInfo.environment
        let seamArgv = TestSafety.guarded(env) ? env["DOZ_TEST_MANAGER_ARGV"].flatMap { s in
            (try? JSONDecoder().decode([String].self, from: Data(s.utf8))) } : nil
        return try await launchAgentInVM(AgentVMLaunch(
            sandbox: o.place, session: ManagerLaunch.vmSession, create: true, workdir: o.workdir, permissions: o.permissions, sites: o.sites, account: o.account,
            model: o.model, agent: o.agent, hostPorts: o.plan.hostPorts, secret: secret, start: o.start, startDir: ManagerLaunch.vmStartFolder,
            argv: seamArgv ?? (o.restart ? ManagerLaunch.vmResumeArgv(agent: o.agent) : nil) ?? o.plan.argv, environment: o.plan.environment,
            seamImage: TestSafety.guarded(env) ? env["DOZ_TEST_MANAGER_IMAGE"] : nil, cpus: nil, memoryMiB: nil, bridgesOff: false, alias: nil))
    }

    func stopManager(_ iso: ManagerIsolation, _ place: String) async throws {
        switch iso {
        case .fenced, .unfenced:
            var r = HostRequest(.sessionEnd, name: MacPlace.name)
            r.session = place
            _ = try await macEnd(r)
        case .vm:
            let a = await handle(HostRequest(.shutdown, name: place))
            if let e = a.error { throw HostError(e.code, e.message) }
        }
    }
}

// MARK: the role-aware launch paths (a manager's and a worker's)

/// One open of an agent's session on this Mac (fenced or unfenced) for a workspace: its argv and environment (never a
/// token), its folder, its network permissions and the chat server's page port (fenced), the bot-held or daemon-made
/// secrets, START under its `etc/<startFolder>/` (fenced), and — a worker's narrowest defaults — no URL opening and no
/// clipboard (`bridgesOff`).
struct AgentMacLaunch {
    var place: String
    var argv: [String]
    var workdir: String
    var environment: [String: String]
    var fenced: Bool
    var permissions: String
    /// 775: the workspace's sites on top of `permissions` (a place's own network replaces both).
    var sites: [String] = []
    var hostPorts: [UInt16]
    var account: String?
    var secrets: [LaunchSecret]?
    var start: Data?
    var startFolder: String
    var bridgesOff: Bool
    /// 774: its place's enforcement: more folders, its network, its named credentials (nil: the defaults).
    var placeFence: PlaceFence? = nil
    /// 821: Chrome may run in its fence (a worker's `--chrome`); 822: any local port (`--any-local-port`).
    var chrome = false
    var anyLocalPort = false
}

/// One launch of an agent in a sandbox: made the first time (`create`), its secret joined to the sandbox's record, started,
/// START copied by one exec under `~/<startDir>/start.md`, then its session. `create` false: a sandbox that must exist
/// already (a worker joining another agent's). `alias`: that session's own token variable (a shared sandbox).
struct AgentVMLaunch {
    var sandbox: String
    var session: String
    var create: Bool
    var workdir: String
    var permissions: String
    /// 775: the workspace's sites on top of `permissions` (a place's own network replaces both).
    var sites: [String] = []
    var account: String?
    var model: String?
    var agent: String
    var hostPorts: [UInt16]
    var secret: LaunchSecret
    var start: Data
    var startDir: String
    var argv: [String]
    var environment: [String: String]
    var seamImage: String?
    var cpus: Int?
    var memoryMiB: UInt64?
    var bridgesOff: Bool
    var alias: String?
    /// 774: its vm place's network and credentials, applied when the sandbox is made (nil: the defaults).
    var placeFence: PlaceFence? = nil
}

extension HostCore {
    func launchAgentOnMac(_ l: AgentMacLaunch) async throws -> [String] {
        var r = HostRequest(.openSession, name: MacPlace.name)
        r.session = l.place
        r.argv = l.argv
        r.folder = l.workdir
        r.environment = l.environment
        r.cols = 120
        r.rows = 40
        if l.fenced {
            var req = MacFenceRequest(permissions: [l.permissions] + l.sites.map { "site:" + $0 })
            req.hostPorts = l.hostPorts.map { HostPort(port: $0) }
            req.account = l.account
            // 774: built from its place (option C) — each session its own fence, from the one policy.
            if let p = l.placeFence { p.apply(to: &req) }
            if l.chrome { req.chrome = true }
            if l.anyLocalPort { req.anyLocalPort = true }
            if l.bridgesOff {
                req.openURL = false
                req.clipboard = false
            }
            r.macFence = req
        }
        // 928: always a workspace's agent (its Remote Control: `agent.workspace_remote_control`, its space file's own).
        let opened = try await macOpen(r, botSecrets: l.secrets, managerStart: l.start, startFolder: l.startFolder, workspaceAgent: true)
        return (opened.fenceNotes ?? []) + (opened.notice.map { [$0] } ?? [])
    }

    /// 778: a workspace's network level (`locked`, `standard`, `open` — the permission presets a fence takes) as a VM's
    /// network name: a VM's presets are `agent` (an agent image's usual hosts), `locked` and `open`, so `standard` is
    /// `agent`. Any other value (a VM network named directly: `bake`, `nat`, `none`, …) is left as given.
    static func vmNetwork(permissions: String) -> String {
        permissions == "standard" ? "agent" : permissions
    }

    func launchAgentInVM(_ l: AgentVMLaunch) async throws -> [String] {
        if l.create, managed[l.sandbox] == nil {
            var c = CreateOptions(image: l.seamImage ?? (ManagerLaunch.program(agent: l.agent) == "codex" ? "codex" : "claude-code"))
            c.folder = l.workdir
            c.network = Self.vmNetwork(permissions: l.permissions)
            if !l.sites.isEmpty { c.allow = l.sites.map { "site:" + $0 } }
            c.account = l.account
            c.hostPorts = l.hostPorts.map { HostPort(port: $0) }
            c.cpus = l.cpus
            c.memoryMiB = l.memoryMiB
            // 774: its vm place's network (a preset and its sites) and credentials (GitHub as you, key accounts).
            if let p = l.placeFence { p.apply(to: &c) }
            if l.seamImage == nil {
                c.settings = ["approvals": .string("skip")]
                c.model = l.model
            }
            if l.bridgesOff {
                c.settings = (c.settings ?? [:]).merging([SettingKey.clipboard: .string("off"), SettingKey.browserBridge: .string("off")]) { a, _ in a }
            }
            var r = HostRequest(.create, name: l.sandbox)
            r.create = c
            let a = await handle(r)
            if let e = a.error { throw HostError(e.code, e.message) }
        }
        guard let m = managed[l.sandbox] else { throw HostError(.notFound, "no sandbox \(l.sandbox)") }
        m.config.secrets = (m.config.secrets ?? []).filter { $0.variable != l.secret.variable } + [l.secret]
        try m.config.write(store.configFile(m.name))
        if await effectivePhase(m) != .running {
            let a = await handle(HostRequest(.start, name: l.sandbox))
            if let e = a.error { throw HostError(e.code, e.message) }
        }
        applyLaunchSecrets(m)
        // START, as the image's user, in one exec.
        let image = m.config.spec.imageSpec
        let home = image?.home ?? "/root", user = image?.user ?? "root"
        let dir = home + "/" + l.startDir
        let base = home + "/" + ManagerLaunch.vmStartFolder
        let owned = dir == base ? "'\(dir)'" : "'\(base)' '\(dir)'"
        // The chat skills START names (`AgentSkillFiles`): copied beside it under ~/.doz-workspace/skills/NAME/SKILL.md.
        let skills = AgentSkillFiles.vmCopies(AgentSkillFiles.chatSkills).sorted { $0.key < $1.key }.map { name, data in
            "mkdir -p '\(home)/\(AgentSkillFiles.vmFolder)/\(name)'; printf %s '\(data.base64EncodedString())' | base64 -d > '\(home)/\(AgentSkillFiles.vmFolder)/\(name)/SKILL.md'; "
        }.joined()
        let script = "set -e; umask 077; mkdir -p '\(dir)'; printf %s '\(l.start.base64EncodedString())' | base64 -d > '\(dir)/start.md'; " + skills
            + (dir == base ? "chown -R '\(user)' '\(dir)'; " : "chown '\(user)' \(owned); chown -R '\(user)' '\(dir)'; ")
            + (skills.isEmpty ? "" : "chown -R '\(user)' '\(home)/\(AgentSkillFiles.vmFolder)'; ")
            + "chmod 0700 \(owned); chmod 0600 '\(dir)/start.md'"
        let x = try await m.sandbox.exec(["sh", "-c", script], timeoutSeconds: 30)
        if x.exitCode != 0 { throw HostError(.failed, "could not put START in \(l.sandbox) (exit \(x.exitCode))") }
        var r = HostRequest(.openSession, name: l.sandbox)
        r.session = l.session
        r.argv = l.argv
        r.environment = l.environment
        r.start = true
        if let v = l.alias { sessionSecretAliases[l.sandbox + "/" + l.session] = v }
        let a = await handle(r)
        sessionSecretAliases[l.sandbox + "/" + l.session] = nil
        if let e = a.error { throw HostError(e.code, e.message) }
        return []
    }
}

// MARK: an UNFENCED manager's (or worker's) token file — SEPARABLE (open with the owner)
//
// An unfenced session has no proxy, so its token cannot be a placeholder: it is the REAL token, in a 0600 file in a 0700
// folder under the per-user temp folder (`<temp>/doz-<store's 8 hex>/manager-<session>/chat-token`), named by
// CHAT_TOKEN_FILE, written just before the open (deleted when it fails), deleted at stop (a worker's at `doz worker end`),
// swept at a daemon's start. An unfenced worker's file is at the same path for its own session (`workerTokenFolder`).
// To turn unfenced managers AND workers off, make `unfencedManagerRefusal` return its error: `--manager-isolation unfenced`
// and `doz worker add --isolation unfenced` are then refused, and nothing below runs. `WorkspaceManagerTests.testUnfenced…`,
// `WorkspaceWorkerTests`, `make test-cli-workspace` rows 19 and 27.
extension HostCore {
    /// nil: an unfenced manager or worker may be named. Return a `HostError` here to refuse every one.
    func unfencedManagerRefusal() -> HostError? { nil }

    /// `<temp>/doz-<8 hex of the store's path>` — this store's, resolved.
    nonisolated var managerTokenRoot: String {
        let digest = SHA256.hash(data: Data(store.root.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return WorkspaceStore.resolved(NSTemporaryDirectory()) + "/doz-" + digest.prefix(8)
    }

    nonisolated func managerTokenFolder(_ session: String) -> String { managerTokenRoot + "/manager-" + session }

    /// An unfenced WORKER's token folder: the manager's path for its session (OPEN WITH THE OWNER — this one line is the change).
    nonisolated func workerTokenFolder(_ session: String) -> String { managerTokenFolder(session) }

    nonisolated func managerTokenFolderExists(_ session: String) -> Bool { MacFenceHostFS.kind(managerTokenFolder(session)) != nil }

    /// The token file and START for an unfenced manager; an inbox bot whose inbox names another session is pointed at
    /// this one (said).
    func prepareUnfencedManager(_ w: String, bot b: BotRecord, place: String,
                                start: Data) async throws -> (tokenFile: String, startFile: String, fingerprint: String, notes: [String]) {
        if let no = unfencedManagerRefusal() { throw no }
        TestSafety.enforce(TestSafety.managerTokenViolation(store: store.root))
        guard let v = services.keychain.read(service: botService(b.name), account: Keychain.user).value,
              BotTokens.fingerprint(v) == b.token.fingerprint else {
            throw HostError(.unavailable, "\(b.name)'s token cannot be read from the login keychain — unlock it, or doz agent token \(b.name) --new")
        }
        let files = try writeAgentTokenFolder(managerTokenFolder(place), token: v, start: start, who: b.name)
        var notes = ["unfenced: \(b.name) acts as you; its token is in a 0600 file named by $\(ManagerLaunch.tokenFileVariable), deleted at stop"]
        notes += await pointBotInbox(w, bot: b, place: place)
        return (files.tokenFile, files.startFile, BotTokens.fingerprint(v), notes)
    }

    /// The 0700 folder `dir` with the token (`chat-token`) and START (`start.md`), both 0600; removed whole when a write fails.
    func writeAgentTokenFolder(_ dir: String, token v: String, start: Data, who: String) throws -> (tokenFile: String, startFile: String) {
        do {
            try MacFenceHostFS.ensureDirectory(managerTokenRoot, mode: 0o700)
            try MacFenceHostFS.ensureDirectory(dir, mode: 0o700)
            try MacFenceHostFS.writeAtomically(Data(v.utf8), dir: dir, name: "chat-token", mode: 0o600)
            try MacFenceHostFS.writeAtomically(start, dir: dir, name: "start.md", mode: 0o600)
        } catch {
            try? FileManager.default.removeItem(atPath: dir)
            throw HostError(.failed, "cannot write \(who)'s token file: \(error)")
        }
        return (dir + "/chat-token", dir + "/start.md")
    }

    /// An inbox bot started unfenced in session `place`: its inbox pointed at that session when it names another (said).
    func pointBotInbox(_ w: String, bot b: BotRecord, place: String) async -> [String] {
        guard b.deliver == "inbox", b.session != place, let chat = botChat else { return [] }
        await botGate.lock("bots")
        defer { botGate.unlock("bots") }
        do {
            try await chat.set(b.name, deliver: "inbox", entry: nil, session: place)
            var file = try bots.read()
            if let i = file.index(b.name) { file.bots[i].session = place; try bots.write(file) }
            try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "bot-invited", agent: b.name, place: "mac:" + place,
                                                        reason: "its inbox now names this session"))
            await bindInboxes(session: place)
            return ["\(b.name)'s inbox now names the session \(place)"]
        } catch {
            return ["\(b.name)'s inbox still names \(b.session ?? "another session"): \(HostError.from(error).message)"]
        }
    }

    // MARK: 794 (B1) — a Claude Code manager reads its room by inbox

    /// A Claude Code manager Dozable starts on this Mac — a workspace's or a group's, fenced or not — is reached by INBOX,
    /// bound to the session it starts. Why: a Claude Code session never polls by itself (it acts on what it is handed; a
    /// "collect with dozchat receive" in its START is read once), so one left on `poll` never reads its room. One on `poll`
    /// is moved to `inbox` naming `place` (its token, rooms and history kept; said, and logged in the workspace's or the
    /// group's log); one on `inbox` naming another session is pointed at `place`. Left alone: a webhook bot (the set-up check
    /// says it), another program (no inbox there), a manager in a Sandbox (Claude Code's records are inside the VM — it
    /// stays on `poll`). Refused: a fenced session whose runtime folder is too deep for Claude Code's socket path
    /// (`MacFence.claudeSocketFits`; this Mac's temporary folder is short, so only in theory) — it would never be reached.
    func managerInbox(_ bot: String, isolation iso: ManagerIsolation, place: String, workspace w: String? = nil, group g: String? = nil) async throws -> [String] {
        // The test's stub agent stands in for the program and polls (`dozchat listen`): never moved under it.
        guard iso != .vm, !TestSafety.stubAgent(), let b = try bots.read().bot(bot), b.kind == "claude-session", let chat = botChat,
              b.deliver == "poll" || (b.deliver == "inbox" && b.session != place) else { return [] }
        if iso == .fenced, !buildFlavor.isHelper, let places = try? mac.fencePlaces(),
           !MacFence.claudeSocketFits(runtime: MacFence.runtimeFolder(userTemp: places.userTemp, sessionFolder: MacFence.sessionFolder(places, session: place))) {
            throw HostError(.invalid, "\(bot) is a Claude Code session: it reads its room only by inbox, and fenced its messaging socket's path "
                            + "would be longer than Claude Code allows (103 bytes) under this Mac's temporary folder — run it with No fence")
        }
        let was = b.deliver
        await botGate.lock("bots")
        defer { botGate.unlock("bots") }
        do {
            try await chat.set(b.name, deliver: "inbox", entry: nil, session: place)
            var file = try bots.read()
            if let i = file.index(b.name) { file.bots[i].deliver = "inbox"; file.bots[i].session = place; try bots.write(file) }
        } catch {
            throw HostError(HostError.from(error).code, "\(bot) reads its room only by inbox, and its delivery could not be set: \(HostError.from(error).message)")
        }
        let why = was == "poll" ? "a Claude Code session never polls: it is now reached by inbox in its session \(place)"
                                : "its inbox now names the session \(place)"
        if let w { try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "manager-inbox", agent: bot, place: "mac:" + place, reason: why)) }
        if let g { try? groups.append(g, GroupLogEntry(by: "doz", action: "manager-inbox", agent: bot, reason: why)) }
        note(nil, "agent \(bot): \(why)")
        await bindInboxes(session: place)
        return ["\(bot): \(why) (doz agent set \(bot) --deliver poll undoes it until the next start)"]
    }

    // MARK: 795 (D-F7) — every Claude Code agent Dozable holds a session for reads its rooms by inbox

    /// Session `s` on this Mac has just been (re)opened by this daemon — a worker's or a manager's start, `sessions restart`,
    /// a kept session's restart by the keeper or at a login, a workspace's or a group's start: every chat participant whose
    /// token is delivered into it (`HeldInbox.participants`) and that is a Claude Code session on `poll`, or on inbox naming
    /// another session, is moved to inbox naming `s` — its token, rooms and history kept; said, logged in each workspace's
    /// and group's log it is an agent of, and in the daemon's log. Nothing when the session does not run Claude Code (another
    /// program, a service), under the tests' stub agent (it polls), or in the read-only core; a Sandbox never comes here.
    /// A fenced session whose runtime folder is too deep for Claude Code's socket (`MacFence.claudeSocketFits`) is left on
    /// poll, said. The ONE place every (re)open goes through: `macOpen` (both modes) and `macReopen`.
    @discardableResult
    func holdClaudeInboxes(session s: String) async -> [String] {
        guard !readOnly, !TestSafety.stubAgent(), let rec = mac.records().sessions[s], MacPlace.isClaude(rec.argv),
              let chat = botChat, let d = try? chat.directory() else { return [] }
        let names = HeldInbox.participants(session: s, agent: rec.agent, secrets: rec.fence?.secrets ?? [],
                                           workspaces: workspaces.records(), groups: groups.records())
        let moves = HeldInbox.moves(session: s, candidates: names, directory: d)
        guard !moves.isEmpty else { return [] }
        if let f = rec.fence, !buildFlavor.isHelper, let places = try? mac.fencePlaces(),
           !MacFence.claudeSocketFits(runtime: MacFence.runtimeFolder(userTemp: places.userTemp, sessionFolder: f.sessionFolder)) {
            let who = moves.map(\.name).joined(separator: ", ")
            note(nil, "\(who) in session \(s): left on poll — its messaging socket's path would be longer than Claude Code allows")
            return ["\(who) cannot be reached by inbox in the fenced session \(s) (its socket's path would be too long) — run it with No fence"]
        }
        var notes: [String] = []
        let key = AgentPlace.macSession(s).key
        await botGate.lock("bots")
        for m in moves {
            do {
                try await chat.set(m.name, deliver: "inbox", entry: nil, session: s)
                // An anonymous worker is a participant with no agent record: only chat's.
                if var file = try? bots.read(), let i = file.index(m.name) {
                    file.bots[i].deliver = "inbox"; file.bots[i].session = s; try bots.write(file)
                }
            } catch {
                note(nil, "agent \(m.name): its delivery could not be moved to inbox in session \(s): \(HostError.from(error).message)")
                notes.append("\(m.name) could not be moved to inbox in \(s): \(HostError.from(error).message)")
                continue
            }
            let why = HeldInbox.why(m, session: s)
            for w in workspaces.records() where w.agents.contains(where: { $0.place.key == key && ($0.participant ?? $0.bot ?? $0.name) == m.name }) {
                try? workspaces.append(w.name, WorkspaceLogEntry(by: "doz", action: "agent-inbox", agent: m.name, place: "mac:" + s, reason: why))
            }
            for g in groups.records() where g.manager?.bot == m.name && g.manager?.session == s {
                try? groups.append(g.name, GroupLogEntry(by: "doz", action: "agent-inbox", agent: m.name, reason: why))
            }
            note(nil, "agent \(m.name): \(why)")
            notes.append("\(m.name): \(why)")
        }
        botGate.unlock("bots")
        await bindInboxes(session: s)
        return notes
    }

    /// 794: a FENCED manager's Claude Code has recorded itself in its own folder with a messaging socket (bounded) — the
    /// chat server then hands it the brief. The record by the pid this daemon holds, never by a name.
    func managerHeldSessionRecorded(_ place: String, timeout: Duration? = nil) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + (timeout ?? managerRecordWait)
        while true {
            // No fenced Claude Code session of that name on this Mac (a launcher that is not this daemon's, the test's stub
            // agent): nothing to wait for.
            guard let rec = mac.records().sessions[place], rec.fence != nil, MacPlace.isClaude(rec.argv) else { return true }
            await writeHeldInboxes()
            if let f = mac.records().sessions[place]?.fence, case .info(let line) = await mac.state(place),
               let pid = SessionInfo.parseList(line).first?.pid,
               let d = try? MacFenceHostFS.readRegular(f.sessionFolder + "/agent/sessions/\(pid).json", maximum: 64 << 10),
               let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let sock = o["messagingSocketPath"] as? String, !sock.isEmpty {
                return true
            }
            if clock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The token file's folder, gone (at stop, or when the open failed).
    nonisolated func removeManagerTokenFolder(_ session: String) {
        try? FileManager.default.removeItem(atPath: managerTokenFolder(session))
    }

    /// At a daemon's start: every manager token folder of this store whose session does not run is deleted (a daemon that
    /// died before a stop). Never in the read-only core.
    public func sweepManagerTokenFiles() async {
        guard !readOnly else { return }
        let root = managerTokenRoot
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return }
        var removed = 0
        for d in names where d.hasPrefix("manager-") {
            let s = String(d.dropFirst("manager-".count))
            if await mac.isRunning(s) { continue }
            try? FileManager.default.removeItem(atPath: root + "/" + d)
            removed += 1
        }
        if removed > 0 { HostLog.line("workspaces: \(removed) manager token folder\(removed == 1 ? "" : "s") of no running session deleted") }
    }
}

extension HostCore {
    /// How long a start waits for a manager's Claude Code to record itself: 20 s (a test may set a shorter one).
    var managerRecordWait: Duration { managerRecordWaitOverride ?? .seconds(20) }

    /// Whether a Claude Code session named `name` has recorded itself in the sessions folder the chat server reads (a
    /// `<pid>.json` of a running pid with that name and a socket) — waiting up to `timeout` for it. Read only.
    /// 838: as the fenced path (`managerHeldSessionRecorded`), only when that session on this Mac runs Claude Code: a session
    /// this daemon holds no record of (a launcher that is not this daemon's) or another program (the stub agent, another
    /// vendor's) never records itself there, so there is nothing to wait for — it used to wait the whole 20 s.
    func managerSessionRecorded(_ name: String, timeout: Duration? = nil) async -> Bool {
        let folder = ChatClaudeSessions.folder()
        let clock = ContinuousClock()
        let deadline = clock.now + (timeout ?? managerRecordWait)
        while true {
            if ClaudeSessionRecords.running(named: name, in: folder) { return true }
            guard let rec = mac.records().sessions[name], MacPlace.isClaude(rec.argv) else { return true }
            if clock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

/// Claude Code's session records on this Mac, as the chat server reads them (`ChatInbox`): `<pid>.json` with `name`,
/// `messagingSocketPath`, a pid that runs. Read only — nothing there is written.
public enum ClaudeSessionRecords {
    public static func running(named name: String, in folder: String) -> Bool {
        let folder = MacFencePaths.resolve(folder) ?? folder
        guard !name.isEmpty, let files = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return false }
        for f in files where f.hasSuffix(".json") {
            guard let pid = Int32(f.dropLast(5)), pid > 0,
                  let d = try? MacFenceHostFS.readRegular(folder + "/" + f, maximum: 64 << 10),
                  let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  o["name"] as? String == name, let sock = o["messagingSocketPath"] as? String, !sock.isEmpty else { continue }
            if kill(pid, 0) == 0 { return true }
        }
        return false
    }
}
