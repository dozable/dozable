import DozableKit
import Foundation

// 805 (D-F19) — a seat that names an agent which already IS a session on this Mac binds to that session.
//
// An agent moved in with `doz agent new NAME --from claude:ID` (or bound to a session with `doz agent set NAME --session S`)
// is one conversation, held by Dozable in its own session. A workspace whose manager names that agent used to start a
// SECOND, fresh Claude as the seat `<workspace>` and point the agent's inbox at it, leaving the real one out of the loop.
// Now `workspace start` does what `group start` does for a group manager that is already running (`groupStart`, "Already
// running … bound, nothing started"): the seat's place IS the agent's session — its inbox, room membership, presence and
// the manager role point at it — and nothing new is started. If that session has ended, it is opened again from its
// record (`resumeAgentSession`: the same conversation, its own command and flags, as a kept agent is resumed) — never a
// fresh one, never two holders. Nothing is written into it: no START (like the group path, which sends none); the brief
// reaches it as the run's first message in the room, by its inbox. Stop ends it (its conversation and its keep kept — it
// is not restarted until the next start); delete never forgets it (it is the agent's, not the workspace's).
// docs/engineering/workspaces.md ("A manager that is already a session on this Mac").

extension HostCore {
    /// The session on this Mac that IS agent `bot`, for a seat of workspace `w` — its record's `session`, when this Mac
    /// holds a record of it and it is the agent's own: moved in for it (the session's record names the agent), or a
    /// session no workspace ever held as one of its other agents (an ended worker's included — `worker end` keeps its
    /// record, and its inbox may still name it) and that is no group's own seat. nil: none — the seat gets a
    /// session of its own (`ManagerLaunch.sessionName`). This workspace's own seat name is never "bound" (the usual path).
    func agentOwnSession(_ bot: String, workspace w: String) -> String? {
        guard let b = try? bots.read().bot(bot), !b.retired, b.isolation.default != "elsewhere", let s = b.session,
              let rec = mac.records().sessions[s] else { return nil }
        if s == ManagerLaunch.sessionName(workspace: w) { return nil }
        if rec.agent == bot { return s }
        for r in workspaces.records() {
            let held = r.agents.contains { a in
                a.place.mac == true && a.place.session == s && !(r.name == w && a.isManager && a.bot == bot)
            }
            if held { return nil }
        }
        if groups.records().contains(where: { ManagerLaunch.sessionName(workspace: $0.name) == s }) { return nil }
        return s
    }

    /// The manager entry `a` of workspace `w` sits in its agent's own session (bound by a start), not in a session the
    /// workspace made: its place is not the workspace's seat name and its agent's record names that session.
    nonisolated func isBoundSeat(_ a: WorkspaceAgent, workspace w: String) -> Bool {
        guard a.isManager, a.place.mac == true, let s = a.place.session, s != ManagerLaunch.sessionName(workspace: w),
              let bot = a.bot, let b = bots.readOrEmpty().bot(bot) else { return false }
        return b.session == s
    }

    /// The agent's own session `s`, its program ended, opened again from its record — what the keeper does for a kept loose
    /// agent (`keeperRestartLoose`): its folder checked first, never into a conversation another Claude holds, then
    /// `macReopen` (the same conversation by `--resume`, its own argv — a moved conversation's is kept exactly).
    func resumeAgentSession(_ s: String) async throws -> [String] {
        guard !buildFlavor.isHelper else { throw HostError(.notImplemented, BuildFlavor.helperLeavesOut("sessions on this Mac")) }
        let located = MacDeckhold.locate()
        guard let holder = located.url else {
            throw HostError(.unavailable, "sessions on this Mac need deckhold-mac beside doz — \(located.why ?? "it is not there")")
        }
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        guard let rec = mac.records().sessions[s] else { throw HostError(.notFound, "its session \(s) on this Mac is no longer recorded") }
        if let why = rec.fence?.stoppedForGit { throw HostError(.invalid, "its session \(s) is stopped for a git config change (\(why)) — doz sessions resume @mac \(s) first") }
        if await mac.isRunning(s) { return [] }
        if let why = macRestartRefusal(s, rec, held: nil, fresh: false) { throw HostError(.invalid, why) }
        // Never two holders: its conversation open in another Claude is refused, nothing started.
        if let why = macHeldElsewhere(s, rec, id: rec.claudeSessionID, ownPid: nil) { throw HostError(.conflict, why) }
        let ended: String
        if case .ended(let code) = await mac.state(s) { ended = code.map { "exit \($0)" } ?? "ended" } else { ended = "gone" }
        let r = try await macReopen(s, rec: rec, holder: holder, fresh: false, size: rec.size ?? TermSize(cols: 80, rows: 24),
                                    knownID: nil, ended: ended, request: HostRequest(.sessionRestart, name: MacPlace.name))
        return r.notice.map { [$0] } ?? []
    }

    /// The seat of workspace `n`'s manager `bot` bound to its own session `own` (`agentOwnSession`): running — nothing
    /// started; ended — resumed (`ManagerLauncher.resume`). Then its inbox (only when it names another session) and the
    /// record's place. The kick-off is the caller's. Answers whether it was running, and what to say.
    func bindManagerSeat(_ n: String, bot: String, isolation iso: ManagerIsolation, own: String) async throws -> (wasRunning: Bool, notes: [String]) {
        var notes: [String] = []
        let running = await managerLauncher.info(isolation: iso, place: own).running
        if running {
            notes.append("\(bot) is running already: bound to its session \(own) on this Mac, nothing started")
        } else {
            notes += try await managerLauncher.resume(place: own)
            notes.append("\(bot)'s session \(own) had ended: resumed — the same conversation, its own command and flags")
        }
        do { notes += try await managerInbox(bot, isolation: iso, place: own, workspace: n) } catch { notes.append(HostError.from(error).message) }
        _ = try await workspaceUpdate(n) { r in
            guard let i = r.managerIndex else { return [] }
            r.agents[i].place = .macSession(own)
            r.agents[i].stoppedAt = nil
            return [WorkspaceLogEntry(action: "manager-bound", agent: bot, place: r.agents[i].place.key,
                                      reason: running ? "running, nothing started" : "resumed: the same conversation", isolation: iso.rawValue)]
        }
        note(nil, "workspace \(n): manager \(bot) bound to its own session \(own) (\(running ? "running" : "resumed"))")
        return (running, notes)
    }
}
