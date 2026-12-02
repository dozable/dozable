import Foundation

// 803 — a workspace's No-fence Claude Code workers bypassing their permissions (`WorkspaceDefaults.workerBypass`, off by
// default; `WorkerBypass` has the pure rules). Turning it on makes agents more powerful: only whom rule 2 allows
// (`ActingFor.workerBypassRefusal`, checked by the caller before anything is written), and — keeping is consenting for the
// command an agent was kept with (`ActingFor.raised`) — it clears "kept" on each kept worker it would raise; that one is
// kept again by a person's (or an allowed agent's) keep. Turning it off narrows: nothing is cleared.
extension HostCore {
    /// The workers of `rec` whose next start the setting would make bypass: live No-fence Claude Code workers on this Mac
    /// that do not bypass already (by their own ask or their session's argv).
    func workerBypassRaised(_ rec: WorkspaceRecord) -> [(index: Int, session: String)] {
        let sessions = mac.records().sessions
        var out: [(Int, String)] = []
        for (i, a) in rec.agents.enumerated() where a.isLiveWorker && a.place.mac == true && a.permissionMode != "bypass" {
            guard let s = a.place.session, let iso = ManagerIsolation(rawValue: a.isolation ?? ""),
                  WorkerBypass.applies(isolation: iso, agent: a.kind ?? "claude-code") else { continue }
            if let r = sessions[s], MacPlace.bypassesPermissions(r.argv) { continue }
            out.append((i, s))
        }
        return out
    }

    /// The setting changed on `rec` (not written): its log lines, the edit's notes, and the kept workers it no longer keeps.
    func workerBypassApply(_ rec: inout WorkspaceRecord, on: Bool, by who: Acting, at now: Date) -> (log: [WorkspaceLogEntry], notes: [String], unkept: [(name: String, session: String)]) {
        let n = rec.name
        let changed = (rec.defaults.workerBypass == true) != on
        var notes = [WorkerBypass.effectNote(workspace: n, on: on, changed: changed)]
        guard changed else { return ([], notes, []) }
        let raised = on ? workerBypassRaised(rec) : []
        rec.defaults.workerBypass = on ? true : nil
        var log = [WorkspaceLogEntry(at: now, action: on ? "worker-bypass-on" : "worker-bypass-off", agent: who.isAgent ? who.words : nil)]
        var unkept: [(name: String, session: String)] = []
        for (i, s) in raised {
            let name = rec.agents[i].name
            if rec.agents[i].keep != nil {
                rec.agents[i].keep = nil
                unkept.append((name, s))
                log.append(WorkspaceLogEntry(at: now, by: "doz", action: "agent-unkept", agent: name,
                                             reason: "from its next start it bypasses its permissions: keep it again if that is meant"))
                notes.append("\(name) is no longer kept: from its next start it bypasses its permissions — keep it again (\(CommandName.current) workspace edit \(n) --keep-agent \(name)) if that is meant")
            }
        }
        let running = raised.map { rec.agents[$0.index].name }
        if !running.isEmpty { notes.append("unchanged until their next start: \(running.joined(separator: ", "))") }
        if on { notes.append(WorkerBypass.questionNote(workspace: n)) }
        return (log, notes, unkept)
    }

    /// After the record is written: the keeper lets go of each unkept worker (and says so in Needs you, as a raised loose
    /// agent's is said), and an agent's turning it on is recorded in Done for you.
    func workerBypassAfter(_ n: String, unkept: [(name: String, session: String)], turnedOn: Bool, by who: Acting) async {
        if !unkept.isEmpty {
            await syncWorkspaceKeeps()
            for u in unkept {
                await keeperNeedsYou(u.session, kind: "health.keep-voided", title: "\(u.name) is no longer kept: it became more powerful",
                                     text: "\(u.name) of \(n) bypasses its permissions from its next start (the workspace's setting) — keep it again (\(CommandName.current) workspace edit \(n) --keep-agent \(u.name)) if that is meant")
            }
        }
        guard turnedOn, who.isAgent else { return }
        var e = DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                act: "made \(n)'s No-fence Claude Code workers start with their permissions bypassed", subject: n)
        e.highImpact = true
        DoneForYou.append(store, e)
    }
}
