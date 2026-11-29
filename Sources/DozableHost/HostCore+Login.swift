import Darwin
import DozableChat
import DozableKit
import Foundation

// 790b: the login this daemon lives in, "up means working", a survivor's hand-over, the login start of kept agents, what a
// restart loses, and standing consent (docs/engineering/engine.md, "The login item"; sessions.md, "After a lost login").
//
//   · the daemon's login is looked at for every status and every 5 minutes (`LoginGeneration`: managername + the user
//     lookup, in THIS process's context); DNS and the model's API are probed beside it (`AgentHealth`) — network trouble in a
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

    /// This daemon's login now (looked at again; `loginSince` follows a change).
    @discardableResult
    func lookAtLogin(now: Date = Date()) -> (LoginGeneration.State, LoginGeneration.Facts) {
        let (st, f) = LoginGeneration.state(environment: mac.hostEnvironment)
        if st != loginState || loginSince == nil {
            if loginSince != nil { note(nil, "this daemon's login is now \(st.rawValue)" + (LoginGeneration.advice(st).map { " — " + $0 } ?? "")) }
            loginState = st
            loginSince = now
        }
        return (st, f)
    }

    /// `st` with the login part of `daemon status` (each look is fresh).
    func withLogin(_ status: HostStatus) async -> HostStatus {
        var st = status
        let (state, f) = lookAtLogin()
        st.loginSession = f.asid
        st.login = state.rawValue
        st.loginDead = state == .dead
        st.loginSince = loginSince
        st.health = healthReport
        let old = await oldLoginSessions()
        st.oldLoginSessions = old.isEmpty ? nil : old
        let ny = macNeedsYouNow()
        st.needsYou = ny.isEmpty ? nil : ny
        return st
    }

    /// The sessions on this Mac whose holder runs in an older login than this daemon's.
    func oldLoginSessions() async -> [String] {
        guard !readOnly else { return [] }
        let mine = LoginGeneration.asid(environment: mac.hostEnvironment)
        var out: [String] = []
        for (s, rec) in mac.records().sessions.sorted(by: { $0.key < $1.key })
        where LoginGeneration.differs(rec.loginSession, from: mine) == true && rec.keep?.loginResume == nil {
            if await mac.isRunning(s) { out.append(s) }
        }
        return out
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
        let (login, _) = lookAtLogin(now: now)
        let env = mac.hostEnvironment
        // In a dead login DNS fails in microseconds and the API with it: nothing more to learn there.
        let dns: AgentHealth.Probe = login == .dead ? .failed : await AgentHealth.dns(environment: env)
        let api: AgentHealth.Probe = login == .dead || dns == .failed ? .unknown : await AgentHealth.api(environment: env)
        let v = AgentHealth.decideDaemon(login: login, dns: dns, api: api)
        let r = HealthReport(login: login, dns: dns, api: api, verdict: v, at: now)
        let before = healthReport?.verdict
        healthReport = r
        guard r.verdict != before else { return }
        switch v {
        case .networkTrouble(let what):
            note(nil, "network trouble: \(what) — nothing is restarted (Dozable says when it answers again)")
            for rec in feedLiveWorkspaces() {
                let notice = ChatNotice(kind: "health.network-trouble", severity: "warning", subject: ChatNoticeSubject(type: "workspace", name: rec.name),
                                        source: ChatNoticeSource(name: "this Mac", log: "health"),
                                        text: "This Mac's network trouble: \(what). Agents may fail to reach their model; nothing is restarted for it.",
                                        action: ChatNoticeAction(label: "Check", command: "doz", args: ["doctor"]),
                                        dedupe: "health.network-trouble", title: "Network trouble on this Mac")
                _ = try? await postFeedNotice(rec.name, feed: "health", notice: notice)
            }
        case .survivor, .noDesktopLogin:
            note(nil, v.words)
        case .working where before == "network-trouble":
            note(nil, "the network answers again")
        default:
            break
        }
    }

    // MARK: the hand-over (the OLD daemon)

    /// `daemon-handover` `dead-login`: refused while this daemon's login is live. Then the keeper stops, and each running
    /// kept agent is ended as resumable (its conversation read first). Answers the sessions so ended. The caller then shuts
    /// down with the sandboxes hibernated.
    func handOverForLostLogin(reason: String?) async throws -> [String] {
        guard !readOnly else { throw HostError(.unavailable, "daemon-handover needs the daemon") }
        guard reason == "dead-login" else { throw HostError(.invalid, "daemon-handover: only for a lost login (dead-login)") }
        let (st, _) = lookAtLogin()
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
    func keeperLoginStart(_ s: String) async {
        guard !readOnly, !handingOver, let rec = mac.records().sessions[s], let k = rec.keep else { return }
        guard keeperBusy.insert(s).inserted else { return }
        defer { keeperBusy.remove(s) }
        let (needed, cmd, _) = consentFacts(rec)
        let subject = consentSubject(session: s)
        switch StartConsent.check(StartConsent.read(store), subject: subject, command: cmd, needed: needed) {
        case .missing, .voided:
            let why: String
            if case .voided(let w) = StartConsent.check(StartConsent.read(store), subject: subject, command: cmd, needed: needed) { why = w } else { why = "none was given" }
            let words = "start at login needs your consent (\(why)) — \(consentCommand(subject))"
            let waitingWhy = "start at login needs your consent (\(consentCommand(subject)))"
            await mac.updateRecord(s) { $0.keep?.waiting = "consent"; $0.keep?.waitingWhy = waitingWhy; $0.keep?.loginResume = nil }
            note(MacPlace.name, "kept agent \(s) on this Mac was not started at login: " + words)
            if let w = k.workspace, let name = workspaceAgentName(w, session: s) {
                try? workspaces.append(w, WorkspaceLogEntry(by: "doz", action: "agent-waiting-consent", agent: name, place: "mac:" + s, reason: why))
            }
            await keeperNeedsYou(s, kind: "health.waiting-consent", title: "\(s) was not started at login", text: words)
            syncLoginItemForKeepers()
            return
        case .notNeeded, .valid:
            break
        }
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
        await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.resumedAtLogin($0, now: now) } }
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
        guard c.from == "terminal" || c.from == "browser" else {
            throw HostError(.invalid, "a consent is given at a terminal on this Mac or in this Mac's own browser")
        }
        if let want = c.ifCommand, want != cmd.sha256 {
            throw HostError(.conflict, "its command changed since it was shown — nothing given; look again")
        }
        let subject = consentSubject(session: s)
        guard isNeeded else {
            return ConsentAnswer(subject: subject, given: false, notice: "\(s) needs no consent: it is Fenced, or its command does not bypass its permissions — it starts at login when kept")
        }
        let record = try StartConsent.give(store, subject: subject, command: cmd, by: c.from ?? "terminal")
        note(MacPlace.name, "standing consent given for \(subject) to start at login (\(record.by)): \(cmd.words)")
        var notice: String? = rec.keep == nil ? "it is not kept running: \(CommandName.current) sessions keep @mac \(s) keeps it (consent alone starts nothing)" : nil
        // Waiting for this: started now (your consent is your say, here at the Mac).
        if rec.keep?.waiting == "consent" {
            // You consented, here at the Mac: started now, as yours.
            notice = "it was waiting for your consent — starting it now"
            Task { await self.keeperRestartByYou(s) }
        }
        return ConsentAnswer(subject: subject, given: true, consent: record, notice: notice)
    }

    func consentRevoke(_ r: HostRequest) async throws -> ConsentAnswer {
        guard !readOnly else { throw HostError(.unavailable, "consent-revoke needs the daemon") }
        let c = r.consent ?? ConsentRequest()
        let subject: String
        if let w = c.workspace, let a = c.agent { subject = StartConsent.subject(workspace: w, agent: a) }
        else if let s = c.session { try MacPlace.validateSessionName(s); subject = consentSubject(session: s) }
        else { throw HostError(.invalid, "whose consent? @mac SESSION, or WORKSPACE/AGENT") }
        let gone = try StartConsent.revoke(store, subject: subject)
        if gone { note(MacPlace.name, "standing consent revoked for \(subject)") }
        return ConsentAnswer(subject: subject, revoked: gone, notice: gone ? nil : "there was no consent for \(subject)")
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
