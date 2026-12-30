import DozableKit
import Foundation

/// 942 — `sessions-restart-outdated` (`doz sessions restart @mac --outdated`): every session on this Mac whose holder is
/// older than the running doz, restarted onto it — each judged idle twice, about a second apart, right before its own
/// restart (`OutdatedRestart.judge`), one at a time, through `macRestart` exactly as `doz sessions restart @mac S` (never
/// fresh, never another conversation, folder or size): a kept one stays kept, a fenced one fenced. The dry run is the same
/// selection and one look each, with nothing changed (in-process too, no daemon started). The act is a task the core
/// owns: the caller's disconnect does not stop it, and a second run while one is under way is refused (`conflict`).
extension HostCore {
    func sessionsRestartOutdated(_ r: HostRequest) async throws -> SessionsRestartedOutdated {
        let req = r.outdatedRestart ?? OutdatedRestartRequest()
        for s in req.sessions ?? [] { try MacPlace.validateSessionName(s) }
        if req.dryRun == true { return await outdatedPass(r, names: req.sessions, act: false) }
        guard !readOnly else { throw HostError(.unavailable, "restarting sessions needs the daemon") }
        if let at = outdatedRunStartedAt {
            throw HostError(.conflict, "a restart of outdated sessions is under way (started \(Self.hhmm(at))) — wait for it, or doz sessions @mac to see where it is")
        }
        outdatedRunStartedAt = Date()
        let task = Task { () -> SessionsRestartedOutdated in
            let out = await self.outdatedPass(r, names: req.sessions, act: true)
            self.outdatedRunEnded()
            return out
        }
        outdatedRunTask = task
        return await task.value
    }

    func outdatedRunEnded() {
        outdatedRunStartedAt = nil
        outdatedRunTask = nil
    }

    /// The session that asked (its Claude Code conversation is a session's here) — never restarted under it.
    nonisolated func outdatedCaller(_ r: HostRequest) -> String? {
        guard let id = r.actor?.claudeSession else { return nil }
        return mac.records().sessions.first { $0.value.claudeSessionID == id || ($0.value.claudeSessionIDs ?? []).contains(id) }?.key
    }

    /// The sessions on this Mac running an older doz now (the ping's `outdatedMacSessions`) — from `listing` (the ping's own
    /// one listing of the socket folder) and the records: no socket dialled again.
    func outdatedMacSessions(_ listing: DeckholdSocket.Listing? = nil) async -> [String] {
        guard let build = mac.holderBuild?() else { return [] }
        let l: DeckholdSocket.Listing
        if let listing { l = listing } else { l = await mac.listing() }
        let recs = mac.records().sessions
        return l.sessions.filter { !$0.isEnded }.map(\.name).filter { s in
            recs[s].flatMap { MacHolderAge.judge(recordVersion: $0.holderVersion, recordSHA: $0.holderSHA256, build: build) }?.behind == true
        }.sorted()
    }

    /// One pass: each candidate (every behind session, or the ones named) judged, and with `act` restarted when it may be.
    func outdatedPass(_ r: HostRequest, names: [String]?, act: Bool) async -> SessionsRestartedOutdated {
        var out = SessionsRestartedOutdated(dryRun: !act, current: version)
        let rows = await mac.rows(detail: false)
        let byName = Dictionary(rows.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let caller = outdatedCaller(r)
        let who = acting(r)
        var seen = Set<String>()
        let wanted = names.map { $0.filter { seen.insert($0).inserted } }
        for n in wanted ?? [] where byName[n] == nil {
            out.skipped.append(.init(session: n, from: nil, reason: "not-found", why: "no session \(n) on this Mac"))
        }
        let candidates = (wanted?.compactMap { byName[$0] } ?? rows.filter { !$0.ended && $0.holder?.behind == true })
            .sorted { $0.name < $1.name }
        for row in candidates {
            let s = row.name
            let from = row.holder?.version
            if act { await Task.yield() }
            let verdict = await outdatedVerdict(s, caller: caller, looks: act ? 2 : 1)
            guard case .restart = verdict else {
                if case .skip(let reason, let why) = verdict { out.skipped.append(.init(session: s, from: from, reason: reason, why: why)) }
                continue
            }
            out.restart.append(s)
            guard act else { continue }
            var rr = HostRequest(.sessionRestart, name: MacPlace.name)
            rr.session = s
            rr.actor = r.actor
            rr.actAs = r.actAs
            do {
                let done = try await macRestart(rr)
                out.restarted.append(.init(session: s, from: from, resumed: done.resumed, notice: done.notice))
                await outdatedRestarted(s, from: from, who: who, resumed: done.resumed)
            } catch {
                out.failed.append(.init(session: s, error: HostError.from(error).message))
                note(MacPlace.name, "session \(s) on this Mac was not restarted onto doz \(version): \(HostError.from(error).message.split(separator: "\n").first ?? "")")
            }
        }
        return out
    }

    /// Whether session `s` may be restarted now: running, still behind, not stopped for git, not its workspace's while
    /// that is changing, finished or archived; then `looks` looks (about a second apart), each restart.
    func outdatedVerdict(_ s: String, caller: String?, looks: Int) async -> OutdatedRestart.Verdict {
        guard let rec = mac.records().sessions[s] else { return .skip(reason: "not-found", why: "no session \(s) on this Mac was opened by doz") }
        guard let row = await mac.rows(only: s, detail: false).first, !row.ended else {
            return .skip(reason: "not-running", why: "it is not running — \(CommandName.current) sessions restart @mac \(s) starts it again")
        }
        guard let h = row.holder, h.behind else {
            return .skip(reason: "not-behind", why: "it already runs doz \(version)")
        }
        if let why = rec.fence?.stoppedForGit {
            return .skip(reason: "stopped-for-git", why: "it is stopped for a git config change (\(why)) — \(CommandName.current) sessions resume @mac \(s) first")
        }
        if let w = workspaces.membership()["mac:" + s] {
            let r = try? workspaceRecord(w)
            if lifecycleWorkspaces.contains(w) || r?.flags.finishedAt != nil || r?.flags.archivedAt != nil {
                return .skip(reason: "workspace-changing", why: "its workspace \(w) is changing, finished or archived — restart it with the workspace")
            }
        }
        var verdict = OutdatedRestart.Verdict.restart
        for i in 0..<max(1, looks) {
            if i > 0 { try? await Task.sleep(for: .seconds(1)) }
            let look = await outdatedLook(s, argv: rec.argv, status: row.status)
            verdict = OutdatedRestart.both(verdict, OutdatedRestart.judge(session: s, argv: rec.argv, look: look, isSelf: s == caller))
            if case .skip = verdict { break }
        }
        return verdict
    }

    /// One look at session `s`: its screen now (Claude Code's cells too, when its prompt box holds something) and the
    /// state its program reports (this daemon's, else the holder's).
    func outdatedLook(_ s: String, argv: [String], status rowStatus: SessionStatus?) async -> OutdatedRestart.Look {
        let screen = await mac.liveScreen(s)
        var grid: ScreenGrid?
        if let screen, MacPlace.isClaude(argv) { grid = await claudePromptGrid(MacPlace.name, s, text: screen.text) }
        let st = statuses[MacPlace.name]?[s] ?? rowStatus
        return OutdatedRestart.Look(text: screen?.text, grid: grid, cursorY: screen?.cursorY, state: st?.state, kind: st?.kind?.rawValue)
    }

    /// After one restart onto this doz: the log, Done for you when an agent asked, and a workspace agent's log entry.
    func outdatedRestarted(_ s: String, from: String?, who: Acting, resumed: Bool) async {
        let was = from.map { "doz \($0)" } ?? "an older doz"
        note(MacPlace.name, "session \(s) on this Mac restarted onto doz \(version) (it ran \(was)), for \(who.words)"
             + (resumed ? " — its conversation continues" : ""))
        if who.isAgent {
            let e = DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                    act: "restarted \(s) onto doz \(version) (it ran \(was))", subject: "@mac/" + s)
            DoneForYou.append(store, e)
        }
        if let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) {
            try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "agent-restarted", agent: name, place: "mac:" + s,
                                                        reason: "it ran \(was): restarted onto doz \(version)"))
        }
    }
}
