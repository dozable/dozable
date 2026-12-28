import Darwin
import DozableChat
import DozableKit
import Foundation

// 790b: the login this daemon lives in, "up means working", a survivor's hand-over, the login start of kept agents, what a
// restart loses, and standing consent (docs/engineering/engine.md, "The login item"; sessions.md, "After a lost login").
//
//   · the daemon's login is looked at every 10 s, off its actor, and every 5 minutes with the health look (`LoginGeneration`:
//     managername + the user lookup, in THIS process's context); 934: a status answers from the last look, never a look of
//     its own per ping or per session record (`cachedLogin`, `freshLogin`); DNS and the model's API are probed beside it (`AgentHealth`) — network trouble in a
//     live login is said, and nothing is restarted;
//   · `daemon-handover` (the login item's job, from a live login, to a daemon whose login has ended): the keeper stops, each
//     running kept agent's conversation is read and its holder ended as RESUMABLE (`MacKeep.loginResume`), the sandboxes
//     hibernate (the shutdown's own steps), and the daemon exits;
//   · the next daemon (the live login's) resumes each kept agent whose record says so — or whose record is from an older
//     login and whose program no longer runs (a restart of the Mac) — with its conversation and flags (`macReopen`),
//     `lastRestartBy` `login`. No fence + a bypass needs a standing consent; without one it waits ("start at login needs
//     your consent"). Agents that were NOT kept and still run in the old login are listed as left there — never restarted
//     silently;
//   · only THIS store's records, holders and socket are ever read or asked (790.03 #8).
extension HostCore {
    // MARK: the login

    /// This daemon's login now: looked at afresh (`loginSince` follows a change). 934: the look runs `launchctl`, on a thread
    /// of its own (`LoginGeneration.stateOffThread`) — the actor is free while it runs; one look at a time, every caller
    /// during it shares it, and what it saw is applied here, after it (`applyLogin`).
    @discardableResult
    func lookAtLogin(now: Date = Date()) async -> (LoginGeneration.State, LoginGeneration.Facts) {
        if let t = loginLookTask { return await t.value }
        let env = mac.hostEnvironment
        let t = Task.detached { await LoginGeneration.stateOffThread(environment: env) }
        loginLookTask = t
        let (st, f) = await t.value
        if loginLookTask == t { loginLookTask = nil }
        applyLogin(st, f, now: now)
        return (st, f)
    }

    /// 934: what a look saw, kept for the pings (`cachedLogin`); a change is said once.
    func applyLogin(_ st: LoginGeneration.State, _ f: LoginGeneration.Facts, now: Date = Date()) {
        loginFacts = f
        loginLookedAt = now
        if st != loginState || loginSince == nil {
            if loginSince != nil { note(nil, "this daemon's login is now \(st.rawValue)" + (LoginGeneration.advice(st).map { " — " + $0 } ?? "")) }
            loginState = st
            loginSince = now
        }
    }

    /// 934: the login as last looked at — what a ping answers with; it never waits on a look unless there is none yet or
    /// the last is older than `LoginGeneration.cacheSeconds` (the background look, every 10 s, keeps it fresh). `looked`:
    /// whether this call waited for a look.
    func cachedLogin(now: Date = Date(), maxAge: Double = LoginGeneration.cacheSeconds) async
        -> (state: LoginGeneration.State, facts: LoginGeneration.Facts, looked: Bool) {
        if let f = loginFacts, let at = loginLookedAt, now.timeIntervalSince(at) < maxAge { return (loginState, f, false) }
        let (st, f) = await lookAtLogin(now: now)
        return (st, f, true)
    }

    /// 934: the look at this daemon's login, every `LoginGeneration.lookSeconds`, so a ping never waits on one.
    public nonisolated func runLoginLooks() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(LoginGeneration.lookSeconds))
            await lookAtLogin()
        }
    }

    /// 934: the login part of `daemon status` — this daemon's login from the last look (never a look per ping:
    /// `cachedLogin`; `fresh`: a look now, for the login item's check of a surviving daemon and doctor), its health and this
    /// Mac's needs-you. `looked`: whether it waited for a look.
    struct LoginPart: Sendable {
        var asid: Int32?
        var state: LoginGeneration.State
        var since: Date?
        var health: HealthReport?
        var needsYou: [FeedNeedsYou]
        var looked: Bool

        func apply(_ st: inout HostStatus) {
            st.loginSession = asid
            st.login = state.rawValue
            st.loginDead = state == .dead
            st.loginSince = since
            st.health = health
            st.needsYou = needsYou.isEmpty ? nil : needsYou
        }
    }

    func loginPart(fresh: Bool = false, timer: PingTimer? = nil) async -> LoginPart {
        let t0 = DispatchTime.now()
        let (state, f, looked): (LoginGeneration.State, LoginGeneration.Facts, Bool)
        if fresh { let (s, x) = await lookAtLogin(); (state, f, looked) = (s, x, true) } else { (state, f, looked) = await cachedLogin() }
        timer?.record("login.look", PingTimer.ms(since: t0))
        let ny = timer?.timeSync("login.needsYou") { macNeedsYouNow() } ?? macNeedsYouNow()
        return LoginPart(asid: f.asid, state: state, since: loginSince, health: healthReport, needsYou: ny, looked: looked)
    }

    /// `st` with the login part of `daemon status` and the sessions left in an old login (`running`: the sessions whose
    /// holders answer now; nil: listed here). Answers it, and whether it waited for a look.
    func withLogin(_ st: HostStatus, fresh: Bool = false, running: Set<String>? = nil, timer: PingTimer? = nil) async -> (HostStatus, looked: Bool) {
        var status = st
        let part = await loginPart(fresh: fresh, timer: timer)
        part.apply(&status)
        let old = await oldLoginSessions(running: running, state: part.state)
        status.oldLoginSessions = old.isEmpty ? nil : old
        return (status, part.looked)
    }

    /// The sessions on this Mac whose holder runs in a login that has ENDED (797: not merely another login than this
    /// daemon's — an upgrade's daemon in another login adopts them; `HolderLogin`). 934: only the running ones are judged —
    /// from ONE listing of the socket folder (`running`, else listed now), with the daemon's login as last looked at
    /// (`state`): no socket dialled and no `launchctl` run per record (64 records, 44 from an older login, cost every ping
    /// 4 s: a look per record, on this actor).
    func oldLoginSessions(running: Set<String>? = nil, state: LoginGeneration.State? = nil) async -> [String] {
        guard !readOnly else { return [] }
        let live: Set<String>
        if let running { live = running } else { live = Self.runningNames(await mac.listing()) }
        let st: LoginGeneration.State
        if let state { st = state } else { st = await cachedLogin().state }
        return mac.records().sessions.sorted(by: { $0.key < $1.key })
            .filter { live.contains($0.key) && $0.value.keep?.loginResume == nil && macHolderLogin($0.value, daemonState: st).leftBehind }
            .map(\.key)
    }

    /// 934: the sessions a listing found running (their holder answered, the program not ended).
    nonisolated static func runningNames(_ l: DeckholdSocket.Listing) -> Set<String> {
        Set(l.sessions.filter { !$0.isEnded }.map(\.name))
    }

    /// 797 (D-F10): which login session record `rec`'s program runs in, as against this daemon's (`HolderLogin`). 934: with
    /// the daemon's login state as the caller last looked at it — never a look of its own.
    nonisolated func macHolderLogin(_ rec: MacSessionRecord, daemonState: LoginGeneration.State) -> HolderLogin.Where {
        Self.holderLogin(rec, environment: mac.hostEnvironment, daemonState: daemonState)
    }

    /// The same, in `env` (`HolderLoginTests`): this daemon's asid and login state, the program's start and the
    /// WindowServer's — each through its seam in a guarded run. 934: `daemonState` is the daemon's last look (the same for
    /// every record — a look per record cost a `launchctl` run each); the starts are read only past the id comparison.
    static func holderLogin(_ rec: MacSessionRecord, environment env: [String: String], daemonState state: LoginGeneration.State) -> HolderLogin.Where {
        let mine = LoginGeneration.asid(environment: env)
        guard LoginGeneration.differs(rec.loginSession, from: mine) == true else { return .same }
        return HolderLogin.decide(record: rec.loginSession, daemon: mine, daemonState: state,
                                  programStart: HolderLogin.programStart(rec.pid, environment: env),
                                  windowServerStart: HolderLogin.windowServerStart(environment: env))
    }

    // MARK: 797 (D-F10) — a session in a background login, brought into this one

    /// At a daemon's start, after the adoption: each running session whose program is in a background login (ssh — started
    /// by a daemon that ran there) while this daemon is in the live desktop login. An unfenced Claude Code agent has none of
    /// the desktop's Keychain there (its own login of Claude fails: 401), so it is restarted into this login once it is idle —
    /// its name, agent, folder, flags and conversation kept (`macRestart`, as `doz sessions restart` does) — and said in one
    /// line. A fenced one reaches its model and keys through this daemon: adopted, said. Anything else is adopted and said,
    /// with how to bring it in. Never a session in a login that ENDED (listed, never restarted silently — 790b), never in
    /// the read-only core, never by a daemon that is not in the live desktop login itself.
    func bringIntoThisLogin() async {
        guard !readOnly else { return }
        let (state, _) = await lookAtLogin()
        guard state == .live else { return }
        for (s, rec) in mac.records().sessions.sorted(by: { $0.key < $1.key }) where !backgroundLoginNoted.contains(s) {
            guard macHolderLogin(rec, daemonState: state) == .background, await mac.isRunning(s) else { continue }
            backgroundLoginNoted.insert(s)
            // Restarted on its own only when it is a workspace's agent (Dozable started it for that workspace); a session
            // you started yourself (`doz run … -- claude …`) is yours to restart — said, never touched (review, 797).
            if MacPlace.isClaude(rec.argv), rec.fence == nil, workspaces.membership()["mac:" + s] != nil {
                Task { [weak self] in await self?.restartIntoThisLogin(s, pid: rec.pid) }
            } else if rec.fence != nil {
                note(MacPlace.name, "session \(s) on this Mac runs in a background login (ssh): adopted — fenced, it reaches its model and keys through this daemon")
            } else {
                note(MacPlace.name, "session \(s) on this Mac runs in a background login (ssh), without your desktop's Keychain: adopted — "
                     + "\(CommandName.current) sessions restart @mac \(s) brings it into your login")
            }
        }
    }

    /// The restart of `bringIntoThisLogin`: once the agent is not mid-turn (up to 10 minutes; a turn is never cut), and only
    /// while it is still the program that was found (`pid`). Kept ones are restarted as the keeper's (their streak kept).
    func restartIntoThisLogin(_ s: String, pid: Int?, settle: Duration = .seconds(5), patience: TimeInterval = 600) async {
        try? await Task.sleep(for: settle)
        let deadline = Date().addingTimeInterval(patience)
        while statuses[MacPlace.name]?[s]?.state == .working, Date() < deadline { try? await Task.sleep(for: settle) }
        guard !handingOver, let rec = mac.records().sessions[s], rec.pid == pid, await mac.isRunning(s) else { return }
        if statuses[MacPlace.name]?[s]?.state == .working {
            note(MacPlace.name, "session \(s) on this Mac runs in a background login (ssh), without your desktop's Keychain, and is still working: "
                 + "not restarted (its turn would be cut) — \(CommandName.current) sessions restart @mac \(s) brings it into your login")
            return
        }
        var r = HostRequest(.sessionRestart, name: MacPlace.name)
        r.session = s
        let kept = rec.keep?.active == true
        do {
            let out = kept ? try await HostCore.$keeperRestarting.withValue(true) { try await macRestart(r) } : try await macRestart(r)
            note(MacPlace.name, "session \(s) on this Mac ran in a background login (ssh), without your desktop's Keychain: restarted in your login"
                 + (out.resumedID.map { " — its conversation \($0) resumed" } ?? ""))
            if let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) {
                try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "agent-restarted", agent: name, place: "mac:" + s,
                                                            reason: "it ran in a background login (ssh): restarted in your login"))
            }
        } catch {
            note(MacPlace.name, "session \(s) on this Mac runs in a background login (ssh), without your desktop's Keychain, and could not be restarted "
                 + "in your login (\(HostError.from(error).message.split(separator: "\n").first ?? "")) — \(CommandName.current) sessions restart @mac \(s)")
        }
    }

    // MARK: up means working — every 5 minutes

    public nonisolated func runHealth() async {
        let env = mac.hostEnvironment
        var interval = AgentHealth.interval
        if TestSafety.guarded(env), let s = env["DOZ_TEST_HEALTH_INTERVAL"], let v = Double(s), v > 0 { interval = v }
        try? await Task.sleep(for: .seconds(min(5, interval)))
        while !Task.isCancelled {
            await healthLook()
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    func healthLook(now: Date = Date()) async {
        guard !readOnly else { return }
        let (login, _) = await lookAtLogin(now: now)
        let env = mac.hostEnvironment
        // In a dead login DNS fails in microseconds and the API with it: nothing more to learn there.
        let dns: AgentHealth.Probe = login == .dead ? .failed : await AgentHealth.dns(environment: env)
        let api: AgentHealth.Probe = login == .dead || dns == .failed ? .unknown : await AgentHealth.api(environment: env)
        let v = AgentHealth.decideDaemon(login: login, dns: dns, api: api)
        var r = HealthReport(login: login, dns: dns, api: api, verdict: v, at: now)
        let before = healthReport
        // 791m: since when — kept across looks while the trouble lasts.
        if r.verdict == "network-trouble" { r.since = before?.verdict == "network-trouble" ? (before?.since ?? before?.at) : now }
        healthReport = r
        guard r.verdict != before?.verdict else { return }
        switch v {
        case .networkTrouble(let what):
            note(nil, "network trouble: \(what) — nothing is restarted (Dozable says when it answers again)")
            // 791m: This Mac's Needs you (it clears when the probes pass) and an Agents card in each room whose workspace
            // keeps agents — its manager can tell "my helper is idle" from "my helper can't reach its model".
            var item = FeedNeedsYou(at: now, feed: "health", kind: "health.network-trouble", title: "Network trouble on this Mac",
                                    text: (r.troubleLine ?? what) + ". Agents may not reach their model; nothing is restarted for it.",
                                    source: "this Mac", id: "network-" + String(Int(now.timeIntervalSince1970)))
            item.dismissible = nil
            feedNeedsYou[MacPlace.name] = Array(((feedNeedsYou[MacPlace.name] ?? []).filter { $0.kind != "health.network-trouble" } + [item]).suffix(20))
            for w in workspacesWithKeptAgents() {
                let notice = ChatNotice(kind: "health.network-trouble", severity: "warning", subject: ChatNoticeSubject(type: "workspace", name: w),
                                        source: ChatNoticeSource(name: "this Mac", log: "health"),
                                        text: "This Mac's network trouble: \(what) (since \(Self.hhmm(r.since ?? now))). Your agents may not reach their model — an agent that is quiet now may be waiting on the network, not idle. Nothing is restarted for it.",
                                        action: ChatNoticeAction(label: "Check", command: "doz", args: ["doctor"]),
                                        dedupe: "health.network-trouble:" + chatNewID(), title: "Network trouble on this Mac")
                _ = try? await postFeedNotice(w, feed: "health", notice: notice)
            }
        case .survivor, .noDesktopLogin:
            note(nil, v.words)
        case .working where before?.verdict == "network-trouble":
            note(nil, "the network answers again")
            feedNeedsYou[MacPlace.name] = (feedNeedsYou[MacPlace.name] ?? []).filter { $0.kind != "health.network-trouble" }
            for w in workspacesWithKeptAgents() {
                let notice = ChatNotice(kind: "health.network-ok", severity: "info", subject: ChatNoticeSubject(type: "workspace", name: w),
                                        source: ChatNoticeSource(name: "this Mac", log: "health"),
                                        text: "This Mac's network answers again (it was in trouble since \(Self.hhmm(before?.since ?? before?.at ?? now))).",
                                        action: nil, dedupe: "health.network-ok:" + chatNewID(), title: "The network answers again")
                _ = try? await postFeedNotice(w, feed: "health", notice: notice)
            }
        default:
            break
        }
    }

    static func hhmm(_ d: Date) -> String { SharedDateFormats.string(d, format: "HH:mm") }

    /// 791m: the workspaces that keep an agent on this Mac (their rooms get the network's cards).
    func workspacesWithKeptAgents() -> [String] {
        Set(mac.records().sessions.values.compactMap { $0.keep?.workspace }).sorted()
    }

    /// 791m: a look soon after a keeper action (a restart, a death): at most one at a time, never more than once in 20 s.
    func healthLookSoon() {
        guard !readOnly, Date().timeIntervalSince(healthLookAskedAt) > 20 else { return }
        healthLookAskedAt = Date()
        Task { [weak self] in await self?.healthLook() }
    }

    // MARK: the hand-over (the OLD daemon)

    /// `daemon-handover` `dead-login`: refused while this daemon's login is live. Then the keeper stops, and each running
    /// kept agent is ended as resumable (its conversation read first). Answers the sessions so ended. The caller then shuts
    /// down with the sandboxes hibernated.
    func handOverForLostLogin(reason: String?) async throws -> [String] {
        guard !readOnly else { throw HostError(.unavailable, "daemon-handover needs the daemon") }
        guard reason == "dead-login" else { throw HostError(.invalid, "daemon-handover: only for a lost login (dead-login)") }
        let (st, _) = await lookAtLogin()
        guard st != .live else {
            throw HostError(.invalid, "this daemon's login is live — nothing handed over (\(CommandName.current) daemon restart replaces it on purpose)")
        }
        handingOver = true
        var ended: [String] = []
        for (s, rec) in mac.records().sessions.sorted(by: { $0.key < $1.key }) {
            guard let k = rec.keep, k.active, await mac.isRunning(s) else { continue }
            _ = await macLearnClaudeID(s)
            let pid = rec.pid
            let at = Date()
            await mac.updateRecord(s) { r in r.keep?.loginResume = at; r.keep?.handledPid = pid; r.keep?.nextAt = nil }
            if let how = try? await mac.end(s), how != .stuck { ended.append(s) }
        }
        let left = await oldLoginLeftHere()
        note(nil, "handing over (a lost login): \(ended.count) kept agent\(ended.count == 1 ? "" : "s") ended to resume in the new login"
             + (ended.isEmpty ? "" : " (\(ended.joined(separator: ", ")))")
             + (left.isEmpty ? "" : "; left running in this login (not kept): \(left.joined(separator: ", "))"))
        return ended
    }

    /// The running sessions that are not kept (the hand-over leaves them).
    private func oldLoginLeftHere() async -> [String] {
        var out: [String] = []
        for (s, rec) in mac.records().sessions.sorted(by: { $0.key < $1.key }) where rec.keep?.active != true {
            if await mac.isRunning(s) { out.append(s) }
        }
        return out
    }

    // MARK: the login start (the NEW daemon)

    /// Whether kept session `s` is due a login start now: ended by a hand-over, waiting for a daemon from your login (and
    /// this one is), or recorded in an older login with its program gone (the Mac restarted).
    func keeperLoginDue(_ s: String, _ rec: MacSessionRecord, running: Bool) -> Bool {
        guard let k = rec.keep, k.endedByYou == nil, k.stoppedAt == nil, !running, loginState == .live else { return false }
        if k.loginResume != nil { return true }
        if k.waiting == "login" { return true }
        guard k.waiting == nil else { return false }
        return LoginGeneration.differs(rec.loginSession, from: LoginGeneration.asid(environment: mac.hostEnvironment)) == true
    }

    /// The login start of kept session `s`: a consent when it needs one, then resumed as itself (its conversation and flags).
    func keeperLoginStart(_ s: String, by: String = "login") async {
        guard !readOnly, !handingOver, let rec = mac.records().sessions[s], let k = rec.keep else { return }
        guard keeperBusy.insert(s).inserted else { return }
        defer { keeperBusy.remove(s) }
        // 791m: keeping is consenting — a kept agent starts at login (unless its command became more powerful: rule 3).
        _ = k
        if await keepVoidedIfRaised(s) { return }
        let lost = lostWords(s)
        var failure: String?
        do {
            try await HostCore.$keeperRestarting.withValue(true) {
                if let w = k.workspace { try await keeperRestartWorkspaceAgent(w, session: s) } else { try await keeperRestartLoose(s) }
            }
        } catch {
            failure = HostError.from(error).message
        }
        let now = Date()
        await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.resumedAtLogin($0, now: now, by: by) } }
        let id = mac.records().sessions[s]?.claudeSessionID
        if let failure {
            note(MacPlace.name, "kept agent \(s) on this Mac: its start at login failed (\(failure.split(separator: "\n").first ?? ""))")
        } else {
            note(MacPlace.name, "kept agent \(s) on this Mac started at login" + (id.map { " — its conversation \($0) resumed" } ?? "") + " · " + lost)
        }
        if let w = k.workspace, let name = workspaceAgentName(w, session: s) {
            try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "agent-restarted", agent: name, place: "mac:" + s,
                                                        reason: failure == nil ? "kept: started at login" : "kept: the start at login failed"))
            if failure == nil { feedAgentRestartedAtLogin(w, agent: name, lost: lost) }
        }
    }

    /// The health feed: a kept workspace agent started again at login — and what that restart lost.
    func feedAgentRestartedAtLogin(_ n: String, agent: String, lost: String) {
        let notice = ChatNotice(kind: "health.restarted-at-login", severity: "info", subject: ChatNoticeSubject(type: "identity", name: agent),
                                source: ChatNoticeSource(name: "this Mac", log: "health"),
                                text: "It is kept running and was started again in your new login, its conversation resumed. \(lost.prefix(1).uppercased() + lost.dropFirst()).",
                                action: ChatNoticeAction(label: "See", command: "doz", args: ["workspace", "state", n]),
                                dedupe: "health.restarted-at-login:\(agent):" + chatNewID(), title: "\(agent) started again after a lost login")
        Task { [weak self] in _ = try? await self?.postFeedNotice(n, feed: "health", notice: notice) }
    }

    /// After the adoption: the sessions still running in an older login, said once each (the health feed for a workspace's).
    func noteLeftInOldLogin() async {
        let old = await oldLoginSessions().filter { !oldLoginNoted.contains($0) }
        guard !old.isEmpty else { return }
        oldLoginNoted.formUnion(old)
        note(MacPlace.name, "left in the old login (not kept): \(old.joined(separator: ", ")) — they run without DNS or Keychain "
             + "if that login has ended; restart them: " + old.map { "\(CommandName.current) sessions restart @mac \($0)" }.joined(separator: ", "))
        for s in old {
            guard let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) else { continue }
            let notice = ChatNotice(kind: "health.old-login", severity: "warning", subject: ChatNoticeSubject(type: "identity", name: name),
                                    source: ChatNoticeSource(name: "this Mac", log: "health"),
                                    text: "It still runs in a login that has ended (it is not kept, so it was not started again). Restart it to bring it into your login.",
                                    action: ChatNoticeAction(label: "Restart", command: "doz", args: ["sessions", "restart", "@mac", s]),
                                    dedupe: "health.old-login:\(name)", title: "\(name) was left in the old login")
            _ = try? await postFeedNotice(w, feed: "health", notice: notice)
        }
    }

    // MARK: what a restart loses

    /// From the keeper's tick: a running kept session's child programs and whether it is mid-turn.
    func keeperRemember(_ s: String, pid: Int?) {
        if let p = pid, p > 1 { keeperSeenPid[s] = p }
        if let p = pid, p > 1 { keeperChildren[s] = ChildProgram.of(pid_t(p)) }
        if statuses[MacPlace.name]?[s]?.state == .working { keeperWorking.insert(s) }
        else if let st = statuses[MacPlace.name]?[s]?.state, st != .working { keeperWorking.remove(s) }
    }

    /// "lost: the turn in progress, its child programs node :4319, python3, and anything it scheduled in its session".
    func lostWords(_ s: String) -> String {
        var parts: [String] = []
        // The turn in progress: it was working at its death (its last known status).
        if ServiceStore.forSession(store, s) == nil, keeperWorking.contains(s) || statuses[MacPlace.name]?[s]?.state == .working { parts.append("the turn in progress") }
        let kids = keeperChildren[s] ?? []
        if !kids.isEmpty { parts.append("its child programs " + ChildProgram.words(kids)) }
        else { parts.append("no child programs") }
        // A service is a program, not an agent: its child programs and their ports only (791e, the peer's nit).
        if ServiceStore.forSession(store, s) == nil { parts.append("anything it scheduled inside its session (a /loop, a reminder)") }
        return "lost: " + parts.joined(separator: ", ")
    }

    // MARK: standing consent

    /// F6: whether session `rec` needs a consent to start by itself, the command one is for (its EFFECTIVE permission mode),
    /// and what says it is bypassed.
    nonisolated func consentFacts(_ rec: MacSessionRecord) -> (needed: Bool, command: StartConsent.Command, effective: ClaudePermissionMode.Effective) {
        let eff = effectiveMode(rec)
        let cmd = StartConsent.normalise(argv: rec.argv, workdir: rec.workdir, fenced: rec.fence != nil, mode: eff.mode)
        return (rec.fence == nil && eff.bypass, cmd, eff)
    }

    /// F6: its effective permission mode — its command, Claude's settings (read only), what its screen showed.
    nonisolated func effectiveMode(_ rec: MacSessionRecord) -> ClaudePermissionMode.Effective {
        ClaudePermissionMode.effective(argv: rec.argv, workdir: rec.workdir, environment: mac.hostEnvironment, screenBypass: rec.bypassFrom == "screen")
    }

    /// The consent subject of session `s`: its workspace's agent (`W/NAME`), else the loose `@mac/S`.
    nonisolated func consentSubject(session s: String) -> String {
        if let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) { return StartConsent.subject(workspace: w, agent: name) }
        return StartConsent.subject(session: s)
    }

    /// The session a consent request names (a loose session, or a workspace's agent on this Mac).
    func consentSession(_ c: ConsentRequest) throws -> String {
        if let w = c.workspace, let a = c.agent {
            let rec = try workspaceRecord(w)
            guard let ag = rec.agents.last(where: { $0.name == a && $0.endedAt == nil }) else {
                throw HostError(.notFound, "\(w) has no agent \(a) (\(CommandName.current) worker ls \(w))")
            }
            guard ag.place.mac == true, let s = ag.place.session else {
                throw HostError(.notImplemented, "\(a) runs in a Sandbox: start at login is for an agent on this Mac")
            }
            return s
        }
        guard let s = c.session else { throw HostError(.invalid, "whose consent? @mac SESSION, or WORKSPACE/AGENT") }
        try MacPlace.validateSessionName(s)
        return s
    }

    func consentGive(_ r: HostRequest) async throws -> ConsentAnswer {
        guard !readOnly else { throw HostError(.unavailable, "consent-give needs the daemon") }
        let c = r.consent ?? ConsentRequest()
        let s = try consentSession(c)
        guard let rec = mac.records().sessions[s] else { throw HostError(.notFound, "no session \(s) on this Mac was opened by doz (\(CommandName.current) sessions @mac)") }
        let (isNeeded, cmd, eff) = consentFacts(rec)
        if c.preview == true {
            var a = ConsentAnswer(subject: consentSubject(session: s), given: false)
            a.command = cmd
            a.commandSHA256 = cmd.sha256
            a.needed = isNeeded
            a.bypassFrom = eff.words
            return a
        }
        _ = (isNeeded, eff)
        if let want = c.ifCommand, want != cmd.sha256 {
            throw HostError(.conflict, "its command changed since it was shown — nothing given; look again")
        }
        // 791m: keeping is consenting — `consent` stays one release as an alias that keeps the agent, said so.
        let subject = consentSubject(session: s)
        var k = HostRequest(.sessionKeep, name: MacPlace.name)
        k.session = s
        k.keep = true
        k.actor = r.actor
        k.v = HostProtocol.keepVersion
        if c.from == "browser" { k.actor = RequestActor(from: "browser") }
        _ = try await macKeep(k)
        let words = mac.records().sessions[s]?.keep?.keptBy ?? "you"
        return ConsentAnswer(subject: subject, given: true, consent: nil,
                             notice: "keeping is consenting now: \(s) is kept running (kept by \(words)) — there is no separate consent; \(CommandName.current) sessions keep @mac \(s) does the same, unkeep undoes it")
    }

    func consentRevoke(_ r: HostRequest) async throws -> ConsentAnswer {
        guard !readOnly else { throw HostError(.unavailable, "consent-revoke needs the daemon") }
        let c = r.consent ?? ConsentRequest()
        let subject: String
        if let w = c.workspace, let a = c.agent { subject = StartConsent.subject(workspace: w, agent: a) }
        else if let s = c.session { try MacPlace.validateSessionName(s); subject = consentSubject(session: s) }
        else { throw HostError(.invalid, "whose consent? @mac SESSION, or WORKSPACE/AGENT") }
        let gone = try StartConsent.revoke(store, subject: subject)
        // 791m: keeping is consenting — revoking is no longer keeping.
        if let s = try? consentSession(c), mac.records().sessions[s]?.keep != nil {
            var k = HostRequest(.sessionKeep, name: MacPlace.name)
            k.session = s
            k.keep = false
            _ = try await macKeep(k)
            return ConsentAnswer(subject: subject, revoked: true, notice: "\(s) is no longer kept running (keeping is consenting; unkeep does the same)")
        }
        return ConsentAnswer(subject: subject, revoked: gone, notice: gone ? nil : "\(subject) was not kept")
    }

    nonisolated func consentList() -> ConsentAnswer { ConsentAnswer(consents: StartConsent.read(store).consents) }
}

/// 790b: a child program of an agent (what a restart of it loses): its name and the TCP ports it listens on.
public struct ChildProgram: Codable, Equatable, Sendable {
    public var pid: Int32
    public var name: String
    public var ports: [Int]

    /// "node :4319, python3".
    public static func words(_ kids: [ChildProgram]) -> String {
        kids.prefix(8).map { $0.name + ($0.ports.isEmpty ? "" : " " + $0.ports.prefix(3).map { ":\($0)" }.joined(separator: " ")) }
            .joined(separator: ", ") + (kids.count > 8 ? " and \(kids.count - 8) more" : "")
    }

    /// Every descendant of `pid` (to a depth of 4, at most 32), each with its listening ports.
    public static func of(_ pid: pid_t) -> [ChildProgram] {
        var out: [ChildProgram] = []
        var frontier = [pid]
        for _ in 0..<4 {
            var next: [pid_t] = []
            for p in frontier {
                let n = proc_listchildpids(p, nil, 0)
                guard n > 0 else { continue }
                var kids = [pid_t](repeating: 0, count: Int(n) + 16)
                let m = Int(kids.withUnsafeMutableBufferPointer { proc_listchildpids(p, $0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size)) })
                for k in kids.prefix(max(0, m)) where k > 1 {
                    next.append(k)
                    var buf = [CChar](repeating: 0, count: 256)
                    let len = proc_name(k, &buf, UInt32(buf.count))
                    let name = len > 0 ? String(decoding: buf.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : "pid \(k)"
                    out.append(ChildProgram(pid: k, name: name, ports: listeningPorts(k)))
                    if out.count >= 32 { return out }
                }
            }
            frontier = next
            if frontier.isEmpty { break }
        }
        return out
    }

    /// The TCP ports `pid` listens on.
    static func listeningPorts(_ pid: pid_t) -> [Int] {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count + 8)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return [] }
        var ports: Set<Int> = []
        for fd in fds.prefix(Int(got) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var si = socket_fdinfo()
            let sz = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &si, sz) == sz else { continue }
            guard si.psi.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = si.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if port > 0 { ports.insert(port) }
        }
        return ports.sorted()
    }
}
