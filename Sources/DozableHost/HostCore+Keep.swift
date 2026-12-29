import DozableKit
import DozableChat
import Foundation

// 790a: the keeper — kept agents on this Mac restarted when their program dies, never when it is quiet
// (docs/engineering/sessions.md, "Kept agents"). The policy is `KeepPolicy` (pure); this is where it is applied:
//
//   · `macProgramEnded` (the status watcher saw a program end, no end asked) hands EVERY exit of a kept session here —
//     exit 0 (`/exit`) too; a slow first screen or a quiet agent is never an exit (only the holder saying "ended", or no
//     holder at all, is);
//   · a 15 s backstop tick (`runKeeper`) catches what the watcher missed: a kept session ended or gone with its exit not
//     handled (an older holder, a daemon that was not running), and a due restart nobody scheduled (a new daemon);
//   · each restart is a person's restart done by the daemon: a loose session through `macReopen` under the session gate
//     (its conversation resumed, its fence and grants kept), a workspace's agent through the workspace's own wake of that
//     one agent, under the workspace's gate.
//
// Only THIS store's records and holders are ever read (`mac` is the store's; its socket folder is the store's): two
// Dozables on one Mac never see each other's kept agents.
extension HostCore {
    /// The restart being made is the keeper's (`macReopen` counts it, rather than clearing the streak as a person's does).
    @TaskLocal static var keeperRestarting = false

    /// The kept sessions that keep the daemon up (and turn on the login item's rule): kept, not stopped, not ended by you.
    public nonisolated func macKeepers() -> Int { MacSessions.keptCount(mac.records()) }

    // MARK: the hook

    /// A kept session's program ended (`code`; nil: unknown). Answers what the keeper decided (nil: it is not kept).
    @discardableResult
    func keeperSawExit(_ s: String, code: Int32?) async -> KeepPolicy.Decision? {
        guard !readOnly, !handingOver else { return nil }
        await syncWorkspaceKeeps(only: s)
        guard !keeperBusy.contains(s), !keeperPending.contains(s) else { return nil }
        keeperBusy.insert(s)
        defer { keeperBusy.remove(s) }
        guard let rec = mac.records().sessions[s], let k = rec.keep else { return nil }
        // 790b: ended by a hand-over — the next daemon's to resume, never this one's.
        guard k.loginResume == nil else { return nil }
        let now = Date()
        // 790b: a daemon whose login is not live starts nothing (it would start broken): it waits for one from your login.
        if loginState != .live, k.active {
            await mac.updateRecord(s) { r in r.keep?.waiting = "login"; r.keep?.handledPid = r.pid; r.keep?.lastExit = code; r.keep?.lastExitAt = now }
            note(MacPlace.name, "\(keptWho(s)) ended — this daemon's login is \(loginState.rawValue): it waits for a daemon from your login")
            return KeepPolicy.Decision.none
        }
        // 792 (K-F1): a death during the system's own shutdown is not a death — this daemon is stopping, or the program got a
        // SIGTERM and this daemon starts stopping within the grace (the shutdown's SIGTERM can reach either first).
        if k.active {
            var later = daemonStopping
            if !daemonStopping, code == KeepPolicy.sigtermExit {
                try? await Task.sleep(for: .seconds(KeepPolicy.shutdownGrace(mac.hostEnvironment)))
                later = daemonStopping
            }
            if KeepPolicy.diedInShutdown(code: code, stopping: daemonStopping, stoppingAfterGrace: later),
               let cur = mac.records().sessions[s]?.keep {
                let after = KeepPolicy.endedInShutdown(cur, pid: rec.pid, code: code, now: now)
                await mac.updateRecord(s) { $0.keep = after }
                note(MacPlace.name, "\(keptWho(s)) ended (\(code.map { "exit \($0)" } ?? "its holder is gone")) while Dozable was stopping — not counted as a crash; it starts again with the next daemon")
                return KeepPolicy.Decision.none
            }
        }
        // 791-fix (K-LOGIN): a program this daemon never saw running — from an older login (a reboot, a lost login), or one
        // that ended while no daemon ran — is not a death in its streak: it starts at once, as at login, nothing counted.
        if k.active, rec.pid != nil, keeperSeenPid[s] != rec.pid, rec.openedAt < keeperCoreStartedAt {
            let older = LoginGeneration.differs(rec.loginSession, from: LoginGeneration.asid(environment: mac.hostEnvironment)) == true
            await mac.updateRecord(s) { r in r.keep?.handledPid = r.pid; r.keep?.lastExit = code; r.keep?.lastExitAt = now; r.keep?.nextAt = nil }
            note(MacPlace.name, "\(keptWho(s)): its program ended before this daemon ran it — started at once, not counted toward its restarts")
            Task { [weak self] in await self?.keeperLoginStart(s, by: older ? "login" : "daemon") }
            return KeepPolicy.Decision.none
        }
        // F2: the last line its program left on screen (deckhold's `.final`), kept in the record and said.
        let lastLine = mac.finalScreen(s).flatMap { ServicePolicy.usefulLastLine(Self.lastLines($0.text, 8)) }.map { String($0.trimmingCharacters(in: .whitespaces).prefix(200)) }
        var (after, d) = KeepPolicy.onExit(k, pid: rec.pid, code: code, now: now, schedule: KeepPolicy.schedule(mac.hostEnvironment),
                                           startedAt: k.upSince ?? rec.openedAt, lastLine: lastLine)
        // What this death lost (the turn in progress, its child programs and their ports, what it scheduled in its session).
        let lost = lostWords(s)
        if case .restart = d { after.lost = lost }
        // 791m (rule 3): a command more powerful than the one it was kept for is not restarted: no longer kept, said.
        if case .restart = d, await keepVoidedIfRaised(s) { return KeepPolicy.Decision.none }
        // 790a-fix (consent covers the keeper): No fence + a bypass and no valid consent — never restarted by itself.
        if case .restart = d, let why = keeperConsentRefusal(s, rec) {
            after.nextAt = nil
            after.waiting = "consent"
            after.waitingWhy = why
            await mac.updateRecord(s) { $0.keep = after }
            note(MacPlace.name, "\(keptWho(s)) ended (\(code.map { "exit \($0)" } ?? "its holder is gone")) — \(why)")
            await keeperNeedsYou(s, kind: "health.waiting-consent", title: "\(keptName(s)) needs your consent to restart", text: why + " · " + lost)
            syncLoginItemForKeepers()
            return KeepPolicy.Decision.none
        }
        if after != k { await mac.updateRecord(s) { $0.keep = after } }
        let exit = code.map { "exit \($0)" } ?? "its holder is gone"
        switch d {
        case .none:
            return nil
        case .restart(let delay):
            note(MacPlace.name, "\(keptWho(s)) ended (\(exit)) — restarting in \(Self.seconds(delay)) · \(lost)")
            metrics?.record(run: metricsRun, action: "mac session kept restart scheduled", sandbox: MacPlace.name, image: "", startedAt: now, durationMs: 0,
                            detail: ["session": s, "exit": code.map(String.init) ?? "?", "after": Self.seconds(delay)])
            keeperSchedule(s, after: delay)
        case .stop(let why):
            note(MacPlace.name, "\(keptWho(s)) ended (\(exit)) — \(why); it stays stopped until you restart it")
            await keeperStopped(s, why: why)
            await keeperNeedsYou(s, kind: "health.stopped-restarting", title: "\(keptName(s)) stopped restarting",
                                 text: why + " — \(CommandName.current) sessions restart @mac \(s) starts it again")
            syncLoginItemForKeepers()
        }
        return d
    }

    /// 818: the restart found the session ended by you once it held the gate — nothing started.
    struct KeeperCancelled: Error {}

    /// The restart, `after` seconds from now (one per session).
    func keeperSchedule(_ s: String, after: TimeInterval) {
        guard keeperPending.insert(s).inserted else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(after * 1000)))
            await self?.keeperRestart(s)
        }
    }

    /// The scheduled restart: re-checked first (a person's restart, an end, an unkeep in the meantime makes it nothing).
    func keeperRestart(_ s: String) async {
        keeperPending.remove(s)
        guard !readOnly, let rec = mac.records().sessions[s], let k = rec.keep, k.active, k.nextAt != nil else { return }
        if await mac.isRunning(s) {
            await mac.updateRecord(s) { $0.keep?.nextAt = nil }
            return
        }
        // Consent revoked during the backoff: not restarted.
        if let why = keeperConsentRefusal(s, rec) {
            await mac.updateRecord(s) { $0.keep?.nextAt = nil; $0.keep?.waiting = "consent"; $0.keep?.waitingWhy = why }
            note(MacPlace.name, "\(keptWho(s)) — \(why)")
            await keeperNeedsYou(s, kind: "health.waiting-consent", title: "\(keptName(s)) needs your consent to restart", text: why)
            return
        }
        // 791m (M6): its conversation is open in another Claude — it waits ("held-elsewhere") until that one lets go.
        if let why = macHeldElsewhere(s, rec, id: rec.claudeSessionID, ownPid: nil) {
            await mac.updateRecord(s) { $0.keep?.nextAt = nil; $0.keep?.waiting = "held-elsewhere"; $0.keep?.waitingWhy = why }
            note(MacPlace.name, "\(keptWho(s)) — \(why)")
            await keeperNeedsYou(s, kind: "health.held-elsewhere", title: "\(keptName(s)): its conversation is open in another Claude", text: why)
            return
        }
        // F3: the restart is under way — no longer "restarting in 0 s" while it starts.
        await mac.updateRecord(s) { $0.keep?.nextAt = nil }
        // The new run starts now (not after the open's 2 s "exited at once" look): F2 measures from here.
        let runStart = Date()
        var failure: String?
        do {
            try await HostCore.$keeperRestarting.withValue(true) {
                if let w = k.workspace { try await keeperRestartWorkspaceAgent(w, session: s) } else { try await keeperRestartLoose(s) }
            }
        } catch is KeeperCancelled {
            note(MacPlace.name, "\(keptWho(s)): its restart was cancelled — ended by you while it waited to start")
            return
        } catch {
            failure = HostError.from(error).message
        }
        // 818: ended by you while it was starting (a restart past the gate's look): the program it started is ended too,
        // so the session is what the panel says — ended by you, not running.
        if let k = mac.records().sessions[s]?.keep, let by = k.endedByYou, by >= runStart, await mac.isRunning(s) {
            _ = try? await mac.end(s)
            note(MacPlace.name, "\(keptWho(s)): ended by you while it restarted — the program it had just started is ended")
            return
        }
        let now = Date()
        // 791m: after any keeper action, a look at the network (a death may be the network's; nothing restarts for it).
        healthLookSoon()
        await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.restarted($0, now: runStart) } }
        let total = mac.records().sessions[s]?.keep?.total ?? 0
        if let failure {
            note(MacPlace.name, "\(keptWho(s)): the restart failed (\(failure.split(separator: "\n").first ?? ""))")
        } else {
            let lost = mac.records().sessions[s]?.keep?.lost
            note(MacPlace.name, "\(keptWho(s)) restarted (\(total)× since kept)" + (lost.map { " · " + $0 } ?? ""))
            // A loose agent: the owner hears of it (Needs you, daemon status); a workspace's: its manager, in its room (791m,
            // H7: who it is, its state, its last line and what was lost — enough to act on).
            let after = mac.records().sessions[s]?.keep
            let who = k.workspace.flatMap { workspaceAgentName($0, session: s) } ?? keptName(s)
            let exit = after?.lastExit.map { "exit \($0)" } ?? "its holder gone"
            await keeperNeedsYou(s, kind: "health.restarted", title: "\(who) died (\(exit)) and was restarted",
                                 text: "\(who) is kept running and died (\(exit)); it was restarted (\(total)× since kept)"
                                     + (after?.lastLine.map { ". Its last line: " + $0 } ?? "")
                                     + (lost.map { ". " + $0.prefix(1).uppercased() + $0.dropFirst() } ?? "") + ".")
            metrics?.record(run: metricsRun, action: "mac session kept restart", sandbox: MacPlace.name, image: "", startedAt: now, durationMs: 0,
                            detail: ["session": s, "total": String(total)])
        }
        if let w = k.workspace, let name = workspaceAgentName(w, session: s) {
            try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "agent-restarted", agent: name, place: "mac:" + s,
                                                        reason: failure == nil ? "kept: \(total)× since kept" : "kept: the restart failed"))
        }
        // A restart that did not come up (it exited at once, or could not start) is the next exit — also when no new program
        // was recorded (the same pid as the exit just handled).
        if !(await mac.isRunning(s)) {
            await mac.updateRecord(s) { r in if r.keep?.handledPid == r.pid { r.keep?.handledPid = nil } }
            if case .ended(let code) = await mac.state(s) { await keeperSawExit(s, code: code) } else { await keeperSawExit(s, code: nil) }
        }
    }

    /// A loose session opened again from its record, as `doz sessions restart` does (its program has ended).
    func keeperRestartLoose(_ s: String) async throws {
        // 791e: a service's session starts from its service record (its --env-files read again; the record holds no value).
        if let svc = ServiceStore.forSession(store, s) {
            if await mac.isRunning(s) { return }
            try await serviceLaunch(svc, byKeeper: true)
            return
        }
        guard let holder = MacDeckhold.locate().url else { throw HostError(.unavailable, "sessions on this Mac need deckhold-mac beside doz") }
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        guard let rec = mac.records().sessions[s] else { throw HostError(.notFound, "its record is gone") }
        // 818: under the gate, again — you may have ended it (`e` in the panel, `doz sessions end`) while this restart
        // waited for the gate: then nothing starts (the peer saw "Ended by you", then the program start anyway).
        if let k = rec.keep, !k.active { throw KeeperCancelled() }
        if macEndRequested.contains(s) { throw KeeperCancelled() }
        if let why = rec.fence?.stoppedForGit { throw HostError(.invalid, "it is stopped for a git config change (\(why))") }
        if await mac.isRunning(s) { return }
        // 791m (M5): its folder and its conversation first — a restart that cannot work is not tried.
        if let why = macRestartRefusal(s, rec, held: nil, fresh: false) {
            await keeperNeedsYou(s, kind: "health.conversation-gone", title: "\(keptName(s)): its folder or conversation is gone", text: why)
            throw HostError(.invalid, why)
        }
        let ended: String
        if case .ended(let code) = await mac.state(s) { ended = code.map { "exit \($0)" } ?? "ended" } else { ended = "gone" }
        _ = try await macReopen(s, rec: rec, holder: holder, fresh: false, size: rec.size ?? .unattached,
                                knownID: nil, ended: ended, request: HostRequest(.sessionRestart, name: MacPlace.name))
    }

    /// A workspace's agent on this Mac started again by the workspace's own wake of that one agent, under its gate — only
    /// while it is still the workspace's running agent (not stopped, asleep, ended, being added; the workspace not changing,
    /// finished or archived).
    func keeperRestartWorkspaceAgent(_ n: String, session s: String) async throws {
        await workspaceGate.lock("workspace:" + n)
        defer { workspaceGate.unlock("workspace:" + n) }
        guard !lifecycleWorkspaces.contains(n) else { throw HostError(.invalidPhase, "\(n) is changing (sleep, wake, finish…)") }
        let rec = try workspaceRecord(n)
        guard rec.flags.finishedAt == nil, rec.flags.archivedAt == nil,
              let a = rec.agents.last(where: { $0.place.mac == true && $0.place.session == s && $0.endedAt == nil }),
              a.pendingAt == nil, a.stoppedAt == nil else {
            throw HostError(.invalidPhase, "it is not a running agent of \(n) now")
        }
        let results = await wakeChange(rec, LifecycleChange(key: a.name, agents: [a]))
        if let bad = results.first(where: { !$0.ok }) { throw HostError(.failed, bad.text) }
    }

    /// The name of the workspace `n`'s agent in session `s` (nil: none).
    nonisolated func workspaceAgentName(_ n: String, session s: String) -> String? {
        (try? workspaces.read(n))?.agents.last { $0.place.mac == true && $0.place.session == s && $0.endedAt == nil }?.name
    }

    // MARK: consent and the owner

    /// Why the keeper may not restart session `s` by itself (nil: it may): No fence, its command bypasses its permissions,
    /// and no valid standing consent — it comes back only once you consent (790a-fix; the owner's ruling: consent covers
    /// every automatic start, the keeper's and the login's).
    func keeperConsentRefusal(_ s: String, _ rec: MacSessionRecord) -> String? {
        // 791m: keeping is consenting — nothing more is asked before an automatic start (rule 1).
        _ = (s, rec)
        return nil
    }

    /// 791e (the peer's nit): a service's own name in what a person reads — never its session's (`svc-NAME`).
    nonisolated func keptName(_ s: String) -> String { ServiceStore.forSession(store, s).map { "the service \($0.name)" } ?? s }
    nonisolated func keptWho(_ s: String) -> String { ServiceStore.forSession(store, s).map { "the service \($0.name)" } ?? "kept agent \(s) on this Mac" }

    /// The command that gives `subject` its consent.
    nonisolated func consentCommand(_ subject: String) -> String { StartConsent.agreeCommand(subject, command: CommandName.current) }

    /// An owner-level notice about kept session `s` (790a-fix F1): a loose agent has no room, so it goes to this Mac's own
    /// Needs you (`HostStatus.needsYou`, kept a day, read by `daemon status` and the menu bar); a workspace's agent's goes to
    /// its room's health feed too. Dozable has no macOS notification of its own: this is the owner's channel.
    func keeperNeedsYou(_ s: String, kind: String, title: String, text: String) async {
        var item = FeedNeedsYou(at: Date(), feed: "health", kind: kind, title: title, text: text, source: "this Mac · " + s,
                                id: String(UUID().uuidString.prefix(8)).lowercased())
        item.dismissible = Self.needsYouInformational(kind) ? true : nil
        // 791m (the Agents feed): a workspace's agent's notice goes to its workspace's room, where its manager reads it; This
        // Mac's Needs you keeps only what needs a person (consent, an account, Claude's question, stopped restarting). A loose
        // agent has no room: everything goes to Needs you.
        let ws = mac.records().sessions[s]?.keep?.workspace ?? workspaces.membership()["mac:" + s]
        if ws == nil || !Self.needsYouInformational(kind) {
            // One per agent and kind: the newest says it.
            let kept = (feedNeedsYou[MacPlace.name] ?? []).filter { !($0.source == item.source && $0.kind == kind) }
            feedNeedsYou[MacPlace.name] = Array((kept + [item]).suffix(20))
        }
        guard let w = ws, let name = workspaceAgentName(w, session: s) else { return }
        let notice = ChatNotice(kind: kind, severity: Self.needsYouInformational(kind) ? "warning" : "critical",
                                subject: ChatNoticeSubject(type: "identity", name: name),
                                source: ChatNoticeSource(name: "this Mac", log: "health"), text: text,
                                action: ChatNoticeAction(label: "Status", command: "doz", args: ["worker", "status", w, name]),
                                dedupe: "\(kind):\(name):" + chatNewID(), title: title)
        // 792 (G6): in a workspace group's member with no manager of its own, what needs a person goes to the group manager
        // that watches it, as the agent's manager (addressed to it in the room); you still have it in Needs you.
        _ = try? await postFeedNotice(w, feed: "health", notice: notice, toName: Self.needsYouInformational(kind) ? nil : groupWatcher(w))
    }

    /// The group manager that watches workspace `w` — when `w` is a group's member with no manager of its own (nil otherwise).
    nonisolated func groupWatcher(_ w: String) -> String? {
        guard let rec = try? workspaces.read(w), rec.manager == nil, let g = groups.records().first(where: { $0.has(w) }) else { return nil }
        return g.manager?.bot
    }

    /// A notice that only informs (a restart and what it lost, a Remote Control nudge): dismissible, and it ages out.
    static func needsYouInformational(_ kind: String) -> Bool {
        !["health.stopped-restarting", "health.waiting-consent", "account.trouble", "claude.question"].contains(kind)
    }

    /// F7: whether a notice about an agent still holds — it clears when its cause does: unkept, ended by you, a person's
    /// restart, consent given, the agent gone. Information holds while the agent is still kept and not ended.
    func needsYouHolds(_ n: FeedNeedsYou, _ recs: [String: MacSessionRecord]) -> Bool {
        if n.kind == "health.network-trouble" { return healthReport?.verdict == "network-trouble" }
        guard let src = n.source, src.hasPrefix("this Mac · ") else { return true }
        // 791f: a schedule's skipped send holds while its last send was skipped (cleared by its next delivery, or its rm).
        if n.kind == "schedule.skipped" { return ScheduleStore.read(store).schedules[String(src.dropFirst("this Mac · schedule ".count))]?.downSaid == true }
        let s = String(src.dropFirst("this Mac · ".count))
        guard let rec = recs[s] else { return false }
        let k = rec.keep
        switch n.kind {
        case "health.stopped-restarting": return k?.stoppedAt != nil && k?.endedByYou == nil
        case "health.waiting-consent": return k?.waiting == "consent" && k?.endedByYou == nil
        case "health.held-elsewhere": return k?.waiting == "held-elsewhere" && k?.endedByYou == nil
        case "account.trouble": return k?.waiting == "account" || (k == nil && claudeWatch[s]?.account != nil)
        case "claude.question": return k?.waiting == "question" || claudeWatch[s]?.question != nil
        // 928: "no longer kept" holds while it is not kept again (it was cleared by the very keep it reports gone).
        case "health.keep-voided": return k == nil
        default: return k != nil && k?.endedByYou == nil
        }
    }

    /// `needs-you-dismiss`: an informational notice dismissed (one that needs you clears only with its cause).
    func needsYouDismiss(_ r: HostRequest) throws -> NeedsYouDismissed {
        guard let id = r.needsYouID, !id.isEmpty else { throw HostError(.invalid, "which notice? its id (daemon status --json needsYou)") }
        let all = feedNeedsYou[MacPlace.name] ?? []
        guard let n = all.first(where: { $0.id == id }) else {
            if id.hasPrefix("derived:") { throw HostError(.invalid, "it clears by itself when its cause does — restart, unkeep or end the agent, or give its consent") }
            throw HostError(.notFound, "no notice \(id) (it may have cleared already)")
        }
        guard Self.needsYouInformational(n.kind) else {
            throw HostError(.invalid, "\(n.title) needs you: it clears by itself when its cause does — restart, unkeep or end the agent, or give its consent")
        }
        feedNeedsYou[MacPlace.name] = all.filter { $0.id != id }
        return NeedsYouDismissed(id: id, title: n.title)
    }

    /// This Mac's own Needs you now: the notices of the last day that still hold, and every kept agent that waits for you
    /// or stopped restarting (from the records, so a daemon's restart keeps them).
    func macNeedsYouNow() -> [FeedNeedsYou] {
        let cut = Date().addingTimeInterval(-FeedNeedsYou.keptFor)
        let recs = mac.records().sessions
        var out = (feedNeedsYou[MacPlace.name] ?? []).filter { $0.at > cut && needsYouHolds($0, recs) }
        feedNeedsYou[MacPlace.name] = out.isEmpty ? nil : out
        for (s, rec) in mac.records().sessions.sorted(by: { $0.key < $1.key }) {
            guard let k = rec.keep, k.endedByYou == nil else { continue }
            let src = "this Mac · " + s
            if k.stoppedAt != nil, !out.contains(where: { $0.source == src && $0.kind == "health.stopped-restarting" }) {
                out.append(FeedNeedsYou(at: k.stoppedAt!, feed: "health", kind: "health.stopped-restarting", title: "\(keptName(s)) stopped restarting",
                                        text: (k.stoppedWhy ?? "") + " — \(CommandName.current) sessions restart @mac \(s) starts it again", source: src,
                                        id: "derived:stopped:" + s))
            } else if k.waiting == "question", !out.contains(where: { $0.source == src && $0.kind == "claude.question" }) {
                out.append(FeedNeedsYou(at: k.lastExitAt ?? k.since, feed: "health", kind: "claude.question", title: "\(keptName(s)) needs you: Claude asks a question",
                                        text: k.waitingWhy ?? "answer it in the agent", source: src, id: "derived:question:" + s))
            } else if k.waiting == "account", !out.contains(where: { $0.source == src && $0.kind == "account.trouble" }) {
                out.append(FeedNeedsYou(at: k.lastExitAt ?? k.since, feed: "accounts", kind: "account.trouble", title: "\(keptName(s)) needs you: its account",
                                        text: k.waitingWhy ?? "its account needs you", source: src, id: "derived:account:" + s))
            }
        }
        return out.sorted { $0.at > $1.at }
    }

    // MARK: stopped restarting

    /// It stopped restarting: said in its workspace's room as a notice and Dozable's own Ask (Restart again / Leave it stopped).
    /// A loose agent has no room: the daemon's log and `doz sessions @mac` say it.
    func keeperStopped(_ s: String, why: String) async {
        guard let k = mac.records().sessions[s]?.keep, let n = k.workspace, let name = workspaceAgentName(n, session: s),
              let rec = try? workspaceRecord(n) else { return }
        feedAgentStoppedRestarting(n, agent: name, why: why)
        try? workspaces.append(n, WorkspaceLogEntry(by: "doz", action: "agent-stopped-restarting", agent: name, place: "mac:" + s, reason: why))
        guard let room = rec.mainRoom?.chatRoom, let chat = workspaceChat, await chat.readiness() == .ready else { return }
        let spec: JValue = .map([
            "options": .array([.map(["id": .string("restart"), "label": .string("Restart again")]),
                               .map(["id": .string("leave"), "label": .string("Leave it stopped")])]),
            "about": .map(["agent": .string(name), "workspace": .string(n)]),
            "reason": .string("\(name) is kept running and \(why)"),
        ])
        do {
            let v = try await chat.control("systemAsk", .map(["room": .string(room), "msgId": .string(chatNewID()),
                                                             "question": .string("\(name) \(why). Restart it again?"), "ask": spec]))
            if let id = v.field("asked")?.field("msgId")?.stringValue {
                await mac.updateRecord(s) { $0.keep?.askID = id; $0.keep?.askRoom = room }
            }
        } catch {
            note(nil, "workspace \(n): the Ask for \(name) was not posted (\(HostError.from(error).message)) — \(CommandName.current) sessions restart @mac \(s) restarts it")
        }
    }

    /// Each stopped agent's Ask answered: Restart again → restarted (as yours: the streak cleared); Leave it stopped, a
    /// decline, an expiry → it stays stopped (the Ask forgotten). After a `chat-decide` in `room`, and at each tick.
    func keeperAsksAnswered(room: String? = nil) async {
        guard !readOnly, let chat = workspaceChat, await chat.readiness() == .ready else { return }
        for (s, rec) in mac.records().sessions {
            guard let k = rec.keep, let id = k.askID, let r = k.askRoom, room == nil || room == r else { continue }
            guard let (status, m) = try? chat.lookAsk(room: r, ref: id), status == 200, let a = ChatAsk.read(message: m), a.state != "open" else { continue }
            let restart = a.state == "decided" && a.decision.map { !$0.declined && $0.option == "restart" } == true
            await mac.updateRecord(s) { $0.keep?.askID = nil; $0.keep?.askRoom = nil }
            guard restart else {
                note(MacPlace.name, "\(keptWho(s)): left stopped (its Ask was \(a.state == "decided" ? "answered Leave it stopped" : a.state))")
                continue
            }
            await keeperRestartByYou(s)
        }
    }

    /// You restarted a stopped kept agent (its Ask): the streak cleared, then started as a person's restart is.
    func keeperRestartByYou(_ s: String) async {
        let now = Date()
        await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.startedByPerson($0, now: now) } }
        syncLoginItemForKeepers()
        guard let k = mac.records().sessions[s]?.keep else { return }
        do {
            if let w = k.workspace { try await keeperRestartWorkspaceAgent(w, session: s) } else { try await keeperRestartLoose(s) }
            note(MacPlace.name, "\(keptWho(s)) restarted by you")
        } catch {
            note(MacPlace.name, "\(keptWho(s)): your restart failed (\(HostError.from(error).message))")
        }
    }

    // MARK: the backstop

    /// Every 15 s while the daemon runs: a kept session ended or gone whose exit was not handled, or a due restart nobody
    /// scheduled; the Asks answered; the workspaces' policies onto their sessions' records.
    public nonisolated func runKeeper() async {
        try? await Task.sleep(for: .seconds(2))
        while !Task.isCancelled {
            await keeperTick()
            try? await Task.sleep(for: .seconds(15))
        }
    }

    func keeperTick(now: Date = Date()) async {
        guard !readOnly, !handingOver else { return }
        await syncWorkspaceKeeps()
        for (s, rec) in mac.records().sessions {
            guard rec.keep != nil, !keeperPending.contains(s), !keeperBusy.contains(s) else { continue }
            // 790b: a login start due (a hand-over's resumable end, a wait for your login, a record of an older login).
            let running = await mac.isRunning(s)
            if keeperLoginDue(s, rec, running: running) {
                await keeperLoginStart(s)
                continue
            }
            if running { keeperRemember(s, pid: rec.pid) }
            // 791m (M6): waiting while another Claude held its conversation — that one let go: restarted now.
            if let k = rec.keep, k.waiting == "held-elsewhere", !running, macHeldElsewhere(s, rec, id: rec.claudeSessionID, ownPid: nil) == nil {
                await mac.updateRecord(s) { $0.keep?.waiting = nil; $0.keep?.waitingWhy = nil; $0.keep?.nextAt = now }
                note(MacPlace.name, "\(keptWho(s)): its conversation is free again — restarting it")
                keeperSchedule(s, after: 0)
                continue
            }
            guard let k = rec.keep, k.active else { continue }
            if let due = k.nextAt {
                // A restart was due when no daemon ran (or its task was lost): now, or at its time.
                keeperSchedule(s, after: max(0, due.timeIntervalSince(now)))
                continue
            }
            switch await mac.state(s) {
            case .ended(let code):
                if k.handledPid == nil || k.handledPid != rec.pid { await keeperSawExit(s, code: code) }
            case .noSession:
                if k.handledPid == nil || k.handledPid != rec.pid { await keeperSawExit(s, code: nil) }
            case .stale:
                // A socket nothing answers: only a death when its program is gone (a busy holder is never a death).
                if let p = rec.pid, p > 1, kill(pid_t(p), 0) != 0, k.handledPid != rec.pid { await keeperSawExit(s, code: nil) }
            case .info:
                continue
            }
        }
        await keeperAsksAnswered()
        doneForYouDigestTick(now: now)
    }

    // MARK: workspaces' policies

    /// Each workspace agent's keep policy (`WorkspaceAgent.keep`) onto its session's record on this Mac: kept when the policy
    /// says so, not kept when it no longer does (only a record the workspace kept — a loose `--keep` is the person's).
    func syncWorkspaceKeeps(only: String? = nil) async {
        guard !readOnly else { return }
        var want: [String: (workspace: String, keep: AgentKeep)] = [:]
        for w in workspaces.records() where w.flags.archivedAt == nil {
            for a in w.agents where a.endedAt == nil && a.retiredAt == nil && a.place.mac == true {
                guard let s = a.place.session, let k = a.keep else { continue }
                want[s] = (w.name, k)
            }
        }
        var changed = false
        for (s, rec) in mac.records().sessions where only == nil || s == only {
            if let w = want[s] {
                if rec.keep == nil {
                    // An exit before the keep is not the keeper's: kept from its next start (as `doz sessions keep`).
                    let running = await mac.isRunning(s)
                    await mac.updateRecord(s) { r in
                        var k = MacKeep(since: Date(), workspace: w.workspace, atLogin: w.keep.atLogin)
                        k.restart = w.keep.restart
                        k.upSince = running ? r.openedAt : nil
                        k.handledPid = running ? nil : r.pid
                        r.keep = k
                    }
                    changed = true
                } else if rec.keep?.workspace != w.workspace || rec.keep?.atLogin != w.keep.atLogin || rec.keep?.restart != w.keep.restart {
                    await mac.updateRecord(s) { $0.keep?.workspace = w.workspace; $0.keep?.atLogin = w.keep.atLogin; $0.keep?.restart = w.keep.restart }
                }
            } else if rec.keep?.workspace != nil {
                await mac.updateRecord(s) { $0.keep = nil }
                changed = true
            }
        }
        if changed { syncLoginItemForKeepers() }
    }

    // MARK: the login item

    /// The kept count changed: the login item follows its rule (`daemon.login_item on` and always on or a kept agent) — added,
    /// or removed. A person's keep turned the rule on; nothing is written while the setting is not `on`.
    nonisolated func syncLoginItemForKeepers() {
        let store = self.store
        let env = mac.hostEnvironment
        Task.detached {
            let chatOn = ChatSettingsView.read().enabled
            let n = MacSessions.keptCount(store: store) + (chatOn ? 1 : 0)
            let program = StableExecutable.path(for: HostLauncher.executablePath)
            let r = DaemonLoginItem.sync(store: store, mode: .command, keepers: n, program: program, environment: env)
            if r.decision.action != .none { HostLog.line("login item: " + r.line) }
        }
    }

    // MARK: `doz sessions keep|unkeep @mac S`

    func macKeep(_ r: HostRequest) async throws -> SessionKept {
        guard !readOnly else { throw HostError(.unavailable, "session-keep needs the daemon") }
        guard let s = r.session else { throw HostError(.invalid, "which session? \(CommandName.current) sessions keep @mac SESSION") }
        try MacPlace.validateSessionName(s)
        guard let want = r.keep else { throw HostError(.invalid, "keep or unkeep?") }
        let who = acting(r)
        if want, let rec = mac.records().sessions[s], let why = keepRefusal(who, session: s, rec: rec) { throw HostError(.notPermitted, why) }
        // A workspace's agent: its identity's policy (as doz workspace edit W --keep-agent NAME), then its session's record.
        if let w = workspaces.membership()["mac:" + s] {
            guard let name = workspaceAgentName(w, session: s) else { throw HostError(.notFound, "\(s) is not a running agent of \(w)") }
            _ = try await workspaceUpdate(w) { r in try Self.applyKeepEdits(&r, keep: want ? [name] : [], unkeep: want ? [] : [name]) }
            await syncWorkspaceKeeps()
            if want { await recordKeep(s, by: who) }
            let now = mac.records().sessions[s]?.keep
            return SessionKept(session: s, kept: now != nil, keep: now.map(MacKeepRow.init),
                               notice: "\(name) of \(w) " + (want ? "is kept running" : "is no longer kept running")
                                   + (SpaceRecordRef.of(try workspaceRecord(w)) != nil ? " — its space file decides again at the next up" : ""))
        }
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        guard let rec = mac.records().sessions[s] else {
            throw HostError(.notFound, "no session \(s) on this Mac was opened by doz (\(CommandName.current) sessions @mac) — \(CommandName.current) run @mac --keep --session \(s) -- CMD")
        }
        let running = await mac.isRunning(s)
        var notice: String?
        if want {
            let now = Date()
            await mac.updateRecord(s) { r in
                if var k = r.keep {
                    // Kept again: a stopped one starts afresh (your keep is a person's say).
                    k.stoppedAt = nil; k.stoppedWhy = nil; k.restarts = []; k.askID = nil; k.askRoom = nil
                    r.keep = k
                } else {
                    var k = MacKeep(since: now)
                    k.upSince = running ? r.openedAt : nil
                    k.handledPid = running ? nil : r.pid      // an exit before the keep is not the keeper's
                    r.keep = k
                }
            }
            if !running { notice = "it is not running: \(CommandName.current) sessions restart @mac \(s) starts it (it is kept from then on)" }
            await recordKeep(s, by: who)
        } else {
            await mac.updateRecord(s) { $0.keep = nil }
            keeperPending.remove(s)
            note(MacPlace.name, "session \(s) on this Mac is no longer kept running")
        }
        if (rec.keep != nil) != want { syncLoginItemForKeepers() }
        let now = mac.records().sessions[s]?.keep
        return SessionKept(session: s, kept: now != nil, keep: now.map(MacKeepRow.init), notice: notice)
    }

    // MARK: workspace agents (`doz workspace edit --keep-agent / --no-keep-agent`)

    /// The edit's keep part: each named agent's identity kept or not (on this Mac only — a Sandbox agent is refused).
    static func applyKeepEdits(_ r: inout WorkspaceRecord, keep: [String], unkeep: [String]) throws -> [WorkspaceLogEntry] {
        var log: [WorkspaceLogEntry] = []
        for (names, on) in [(keep, true), (unkeep, false)] {
            for name in names {
                guard let i = r.agents.lastIndex(where: { $0.name == name && $0.endedAt == nil }) else {
                    throw HostError(.notFound, "\(r.name) has no agent \(name) (\(CommandName.current) worker ls \(r.name))")
                }
                if on, r.agents[i].place.mac != true {
                    throw HostError(.notImplemented, "\(name) runs in a Sandbox: keeping a Sandbox agent running comes in a later version — only an agent on this Mac is kept")
                }
                guard (r.agents[i].keep != nil) != on else { continue }
                r.agents[i].keep = on ? AgentKeep() : nil
                log.append(WorkspaceLogEntry(by: "you", action: on ? "agent-kept" : "agent-unkept", agent: name))
            }
        }
        return log
    }

    static func seconds(_ t: TimeInterval) -> String {
        t < 10 && t != t.rounded() ? String(format: "%.1f s", t) : "\(Int(t.rounded())) s"
    }
}

extension MacSessions {
    /// The kept sessions of `records` that count (kept, not stopped, not ended by you, not waiting).
    public static func keptCount(_ records: MacSessionRecords) -> Int { records.sessions.values.filter { $0.keep?.active == true }.count }

    /// The same, read from `store`'s own record file (no daemon asked; only this store).
    public static func keptCount(store: DozableStore) -> Int {
        let url = store.root.appendingPathComponent("mac-sessions").appendingPathComponent("sessions.json")
        return keptCount(MacSessionRecordsCache.shared.records(at: url))
    }
}

/// `doz sessions keep|unkeep @mac S`'s answer.
public struct SessionKept: Codable, Equatable, Sendable {
    public var session: String
    public var kept: Bool
    public var keep: MacKeepRow?
    public var notice: String?
    public init(session: String, kept: Bool, keep: MacKeepRow?, notice: String?) {
        self.session = session; self.kept = kept; self.keep = keep; self.notice = notice
    }
}

/// `needs-you-dismiss`'s answer.
public struct NeedsYouDismissed: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
}
