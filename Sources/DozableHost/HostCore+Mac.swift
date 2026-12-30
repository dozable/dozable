import DozableChat
import DozableKit
import Foundation

/// `@mac` in the host: every session operation on THIS Mac, answered by `MacSessions` — never through `Managed` or
/// `Sandbox`. The status watchers, statuses and `session-status` events are the sandboxes' own (`HostCore+Status`, keyed
/// by the place name `@mac`); the attach relay is `HostServer.attachMac`.
extension HostCore {
    /// An operation on `@mac` (`perform` routes every request naming it here first).
    func performMac(_ r: HostRequest) async throws -> JSONValue {
        guard MacPlace.operations.contains(r.op) else { throw MacPlace.refusal(r.op.rawValue) }
        if buildFlavor.isHelper { throw HostError(.notImplemented, BuildFlavor.helperLeavesOut("sessions on this Mac")) }
        switch r.op {
        case .sessions:
            // 885: `session` asks for that one row alone (an older daemon ignores it and answers every row — a client
            // always picks its row by name).
            return try JSONValue(encoding: await macRows(only: r.session))
        case .openSession:
            // 691: this Mac's ports are a fenced session's (its fence request carries them) — never an unfenced one's.
            if r.hostPorts?.isEmpty == false {
                throw HostError(.invalid, "--host-port is for a fenced session (doz run @mac --fenced --host-port PORT) — an unfenced one already reaches every port of this Mac")
            }
            // 692: a secret is held by a fenced session's proxy — an unfenced session has none.
            if r.secrets?.isEmpty == false, r.macFence == nil {
                throw HostError(.invalid, "--secret is for a fenced session or a sandbox — an unfenced session has no proxy to hold a secret")
            }
            return try JSONValue(encoding: try await macOpen(r))
        case .sessionLive:
            return try JSONValue(encoding: try await macLive(r))
        case .sessionScreen:
            let s = try macSession(r, "doz sessions @mac --screen SESSION")
            // 685 M1: an ended program's last screen (its holder's .final) before anything saved while it ran.
            guard let saved = mac.finalScreen(s) ?? mac.savedScreen(s) else {
                throw HostError(.notFound, "no saved screen of \(s) on this Mac — screens are saved every few minutes while it runs, and when the daemon stops")
            }
            return try JSONValue(encoding: SessionScreen(name: MacPlace.name, saved))
        case .sessionSend:
            return try JSONValue(encoding: try await macSend(r))
        case .sessionEnd:
            return try JSONValue(encoding: try await macEnd(r, cancelPending: true))
        case .sessionRestart:
            return try JSONValue(encoding: try await macRestart(r))
        case .sessionsRestartOutdated:
            return try JSONValue(encoding: try await sessionsRestartOutdated(r))        // 942
        case .sessionWait:
            return try JSONValue(encoding: try await sessionWait(r))
        case .sessionResume:
            return try JSONValue(encoding: try await macResume(r))
        case .sessionFg:
            return try JSONValue(encoding: try await macFg(r))
        case .sessionQuarantine:
            return try JSONValue(encoding: try macQuarantine(r))
        case .netPermissions, .netPolicy, .netLog:
            return try await macNet(r)
        case .sessionBridges:
            return try JSONValue(encoding: try await macBridges(r))
        case .sessionTranscripts:
            return try JSONValue(encoding: try macTranscriptsList(r))
        case .sessionForget:
            return try JSONValue(encoding: try await macForgetSessions(r))
        case .sessionKeep:
            return try JSONValue(encoding: try await macKeep(r))
        case .sessionFindConversation:
            return try JSONValue(encoding: try macFindConversation(r))
        case .sessionAnswer:
            return try JSONValue(encoding: try await macAnswer(r))
        case .filesList:
            return try JSONValue(encoding: try await macFilesList(r))      // a session's own folder, read-only
        case .sessionLooked:
            let s = try macSession(r, "doz sessions @mac SESSION")
            sessionLooked(MacPlace.name, session: s)
            return .null
        default:
            throw MacPlace.refusal(r.op.rawValue)
        }
    }

    func macSession(_ r: HostRequest, _ usage: String) throws -> String {
        guard let s = r.session else { throw HostError(.invalid, "which session? \(usage)") }
        try MacPlace.validateSessionName(s)
        return s
    }

    /// The host start (and every listing from a host): live holders are watched; stale sockets removed.
    public func adoptMacSessions() async {
        guard !readOnly else { return }
        // The fence's CA bundle's system part, made once in the background so no fenced start waits for it.
        Task.detached(priority: .utility) { _ = MacFenceNetwork.cachedSystemBundle }
        let live = await mac.adopt()
        if !live.isEmpty { note(MacPlace.name, "\(live.count) session\(live.count == 1 ? "" : "s") on this Mac adopted (\(live.joined(separator: ", ")))") }
        for s in live { await watchStatus(MacPlace.name, session: s) }
        // A fenced one's git guard again: its stored baseline, a full check (what changed while no host ran is dealt
        // with now — stripped and stopped), then the watch.
        let recs = mac.records().sessions
        // A fenced one's proxy: the socket its holder holds (connections made while no host ran wait in its backlog).
        for s in live { if let f = recs[s]?.fence { adoptFenceProxy(s, f) } }
        // 791-fix (K-LOGIN): what this daemon adopted running is a program it runs — its exits count.
        for s in live { if let p = recs[s]?.pid { keeperSeenPid[s] = p } }
        for s in live where macFenceWatches[s] == nil {
            guard let rec = recs[s], let f = rec.fence else { continue }
            let w = makeFenceWatch(s, workdir: rec.workdir, roots: [rec.workdir] + f.writable, gitCommon: f.gitCommon ?? [], sentinel: f.sentinel, anti: f.antiSentinel)
            w.pid = rec.pid.map { pid_t($0) }
            macFenceWatches[s] = w
            let found = w.guardian.adopt()          // the baseline, the watch, then a full check
            if !found.isEmpty { note(MacPlace.name, "session \(s) on this Mac: its git config changed while no daemon ran — dealt with now") }
        }
        // 798 (D-F15): a fenced one's shims name THIS build's stable paths — one started by an older build (an upgrade's
        // keg, removed by brew cleanup) reaches dozchat and fence-connect again, with no restart of its own.
        refreshAdoptedFenceShims(live, recs)
        // 683: a fenced one that ended (or is gone) while no host ran: its conversations carried back now (once).
        for (s, rec) in recs where rec.fence?.agentConfig == MacAgentConfig.privateMode && !live.contains(s) {
            if let t = await macCarryBack(s) { note(MacPlace.name, "session \(s) on this Mac ended: \(t)") }
        }
        // 797 (D-F11): each adopted Claude Code agent is reached by inbox in its session, as every (re)open does — one started
        // by an older build (on poll) is moved now, at any daemon's start (an upgrade, a restart), with no restart of its own.
        await holdAdoptedClaudeInboxes(live)
        // 808 (D-F22a): the chat server's file of held and bypassed inbox sessions, from THIS build's records, at every
        // daemon start. `holdClaudeInboxes` writes it only when it moves someone, so an agent already on inbox in a session
        // adopted from an older build (an upgrade: a file written before 807 has no `bypassed`) kept the old file until its
        // next turn or restart — and the person's first line into a bypassed session was held by Claude Code.
        await writeHeldInboxes()
    }

    /// 798 (D-F15): `MacFenceSessionFolder.refreshShims` for each adopted fenced session (said once when any changed; a
    /// failure is a log line, never a failed adoption).
    func refreshAdoptedFenceShims(_ live: [String], _ recs: [String: MacSessionRecord]) {
        let doz = MacFencePaths.resolve(HostLauncher.executablePath).map(StableExecutable.stable)
        let dozchat = MacDozchat.forFence()
        var changed: [String] = []
        for s in live {
            guard let f = recs[s]?.fence else { continue }
            do {
                if !(try MacFenceSessionFolder.refreshShims(sessionFolder: f.sessionFolder, doz: doz, dozchat: dozchat)).isEmpty { changed.append(s) }
            } catch {
                HostLog.line("\(MacPlace.name): session \(s): its shims could not be rewritten (\(error))")
            }
        }
        if !changed.isEmpty {
            note(MacPlace.name, "\(changed.count) fenced session\(changed.count == 1 ? "" : "s") on this Mac now reach\(changed.count == 1 ? "es" : "") this build's dozchat (\(changed.joined(separator: ", ")))")
        }
    }

    /// 797 (D-F11): `holdClaudeInboxes` once for each adopted session (it does nothing for one that is not Claude Code, or
    /// whose agents are on inbox in it already).
    func holdAdoptedClaudeInboxes(_ live: [String]) async {
        for s in live { _ = await holdClaudeInboxes(session: s) }
    }

    // MARK: 683 — the agent's conversations, its login, its bridges

    /// Carry a PRIVATE fenced session's conversations back into the person's own folder (and, under `keep`, Dozable's
    /// archive) — at its end, when it is forgotten, and when the host first sees its program ended or gone. Idempotent
    /// (each file's sha256 is recorded). Returns the end message (nil: nothing to say).
    func macCarryBack(_ s: String) async -> String? { await macCarryBackOutcome(s).message }

    /// The same, with what was done (nil outcome: nothing to carry — not a private fenced session).
    func macCarryBackOutcome(_ s: String) async -> (outcome: MacTranscripts.Outcome?, message: String?) {
        guard !readOnly, let rec = mac.records().sessions[s], let f = rec.fence, f.agentConfig == MacAgentConfig.privateMode,
              let id = f.agent, let r = AgentRecipes.macAgent(program: id), let m = r.launch.macConfig, let home = mac.fenceHome() else { return (nil, nil) }
        let setup = MacAgentSetup(recipe: r.id, title: r.title, config: m, mode: MacAgentConfig.privateMode, modeSource: f.agentConfigSource ?? "",
                                  history: f.history ?? AgentHistory.keep, historySource: f.historySource ?? "", agentDefault: r.launch.history?.agentDefault,
                                  historyMap: r.launch.history, personHome: home + "/" + m.homeName, personBeside: nil, agentDir: f.sessionFolder + "/agent")
        let archive = setup.history == AgentHistory.keep
            ? (MacFencePaths.resolve(mac.folder.path) ?? mac.folder.path) + "/transcripts/" + s + "/" + MacTranscripts.stamp(Date()) : nil
        let o = MacTranscripts.carryBack(agentDir: setup.agentDir, personHome: setup.personHome, folder: setup.transcriptsFolder(workdir: rec.workdir),
                                         workdir: rec.workdir, tag: f.tag, archive: archive, already: Set(f.carried ?? []))
        if Set(o.done) != Set(f.carried ?? []) { await mac.updateRecord(s) { $0.fence?.carried = Array(Set(o.done)).sorted() } }
        if !o.carried.isEmpty || !o.renamed.isEmpty || !o.skipped.isEmpty || o.refused != nil {
            HostLog.line("\(MacPlace.name): session \(s): conversations carried back \(o.carried.count + o.renamed.count), archived \(o.archived.count), skipped \(o.skipped.count)")
        }
        return (o, MacTranscripts.message(o, setup: setup, session: s))
    }

    /// 778: the account a fenced session on this Mac uses when none is asked: `mac.account` when someone set it; else, when
    /// the store declined this Mac's login, the store's default account (never `mac`) or none; else `mac`.
    public static func fencedDefaultAccount(settings: DozableSettings, accounts: AccountsFile) -> String {
        let r = settings.resolve(SettingKey.macAccount)
        if r.source != .default, case .string(let s) = r.value, !s.isEmpty, !(s == "mac" && accounts.macDeclined == true) { return s }
        if accounts.macDeclined == true {
            let d = accounts.defaultAccount
            if d != "mac", d != "default", accounts.accounts.contains(where: { $0.name == d }) { return d }
            return "none"
        }
        return settings.string(SettingKey.macAccount) ?? "mac"
    }

    /// The Claude login of a fenced session: the account asked (else `mac.account`) and a fresh placeholder for its variable
    /// (`CLAUDE_CODE_OAUTH_TOKEN` for this Mac's login or a setup token, `ANTHROPIC_API_KEY` for an API key) — the proxy
    /// swaps it for the real one, which stays in the vault on this Mac. `none`: no login, no placeholder.
    func fenceAccount(_ asked: String?, settings: DozableSettings) throws -> (account: String, placeholders: [String: String]) {
        let name = asked ?? Self.fencedDefaultAccount(settings: settings, accounts: accountStore.load())
        if name == "none" { return ("none", [:]) }
        let file = accountStore.load()
        // 778: a store that declined this Mac's login never reads it — not by the fallback, not when a session names `mac`.
        if name == "mac", file.macDeclined == true {
            throw HostError(.invalid, "this store declined this Mac's Claude Code login (doz account default mac takes it back) — --account NAME, or none")
        }
        let a: AccountRecord
        if let found = file.accounts.first(where: { $0.name == name }) { a = found } else if name == "mac" { a = .mac } else {
            throw HostError(.notFound, "--account \(name): no such account (doz account ls) — or --account mac, or none")
        }
        let variable: String
        switch a.kind {
        case .mac, .setupToken: variable = CredentialBinding.claudeOAuth.environmentVariable ?? "CLAUDE_CODE_OAUTH_TOKEN"
        case .apiKey: variable = CredentialBinding.anthropic.environmentVariable ?? "ANTHROPIC_API_KEY"
        default:
            throw HostError(.invalid, "--account \(name): a \(a.kind.rawValue) account cannot sign Claude Code in — this Mac's login (mac), a setup token or an Anthropic API key")
        }
        let token = CredentialVault.placeholderPrefix + (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        return (name, [variable: token])
    }

    /// Bind a fenced session's Claude login into its proxy's vault (at open, and at adoption): its placeholders honoured,
    /// the account's credential bound by the ONE account wiring (`bindAnthropicAccount`), a foreign credential the program
    /// sends refused (never anything injected beside it), no fallback to another account.
    func bindFenceAccount(_ s: String, _ p: MacFenceProxy, _ f: MacFenceRecord) {
        guard let name = f.account, name != "none" else { return }
        let vault = p.proxy.vault
        let file = accountStore.load()
        let a = file.accounts.first { $0.name == name } ?? (name == "mac" ? AccountRecord.mac : nil)
        vault.foreignPolicy = .strict
        let who = "@mac \(s)"
        vault.strictNotice = "\(who) signs in as the account \(name) through Dozable's proxy. It refused this request's own credential (fp {fp}) — "
            + "a /login or a key inside the session. Remove it (unset CLAUDE_CODE_OAUTH_TOKEN / ANTHROPIC_API_KEY overrides), or start it with another --account"
        vault.noSecretNotice = "\(who) has no Claude login behind its placeholder now — doz run @mac --account NAME (doz account ls)"
        vault.setFingerprintLabels(Dictionary(file.accounts.compactMap { a in a.fingerprint.map { ($0, a.name) } }) { a, _ in a })
        guard let a else {
            p.setCredential(.claudeOAuth, secret: nil, expiresAt: nil, environment: [:], notice: "the account \(name) this session uses no longer exists — doz run @mac --account NAME")
            vault.restorePlaceholderHashes(f.placeholderHashes ?? [:])
            return
        }
        // The other binding of the two stays bound and EMPTY (as a sandbox's): its header still counts as "the program's
        // own credential is present" — removed, an x-api-key of the program's would get our bearer injected beside it.
        let other: CredentialBinding = a.kind == .apiKey ? .claudeOAuth : .anthropic
        p.setCredential(other, secret: nil, expiresAt: nil, environment: [:], notice: nil)
        bindAnthropicAccount(a, target: p, name: "\(MacPlace.name) \(s)", file: file)
        vault.restorePlaceholderHashes(f.placeholderHashes ?? [:])
        HostLog.line("\(MacPlace.name): session \(s): its Claude login is the account \(name) (\(a.kind.rawValue)) through its proxy"
                     + (vault.hasSecret(a.kind.binding.id) ? "" : " — no credential behind it now"))
    }

    /// A fenced session's login stops following its account (its proxy is gone).
    func unbindFenceAccount(_ s: String) {
        let n = "\(MacPlace.name) \(s)"
        for (k, w) in watchers where w.subscriberNames.contains(n) {
            w.unsubscribe(n)
            if w.isEmpty && !w.standing { w.stop(); watchers[k] = nil }
        }
    }

    /// 683 M4: GitHub as the person in a fenced session's proxy — the sandboxes' machinery: the token READ ON USE (the Mac's
    /// `gh` login, or the default key, per `github.credentials`; a guarded test run only ever its fake gh), never written
    /// anywhere; the program's placeholder honoured; read-only enforced by the proxy (`GitHubGate`). The mode is the
    /// record's, narrowed live by the policy (`doz net deny @mac --session S github:push`), never widened but at a start.
    func bindFenceGitHub(_ s: String, _ p: MacFenceProxy, _ f: MacFenceRecord) {
        let vault = p.proxy.vault
        p.proxy.sshToGitHub = f.sshAgent == true
        let asked: GitHubAccess.Mode? = f.github.flatMap { GitHubAccess.Mode(rawValue: $0) }
        let byPolicy = AgentPermissions.gitHubMode(p.proxy.policy.permissions)
        let mode: GitHubAccess.Mode? = asked == nil || byPolicy == nil ? nil : (asked == .push && byPolicy == .push ? .push : .read)
        guard let mode else {
            vault.remove(CredentialBinding.github.id)
            p.proxy.github = nil
            p.proxy.githubUpstreamForTests = nil
            return
        }
        let env = mac.hostEnvironment
        let keychain = services.keychain
        let who = "@mac \(s)"
        let read: @Sendable () -> CredentialVault.SecretRead = {
            let source = DozableSettings.load(environment: env).string(SettingKey.githubCredentials) ?? "gh"
            if source == "off" { return (nil, "Dozable: GitHub as you is on for \(who), but github.credentials is off on this Mac") }
            if source == "key" {
                if let t = keychain.read(service: Access.githubKeyService, account: Keychain.user).value { return (t, nil) }
                return (nil, "Dozable: \(who) has no GitHub token (github.credentials is key) — doz access set --github-key")
            }
            // A guarded test run never reaches the person's gh.
            if TestSafety.guarded(env), (env["DOZ_TEST_GH"] ?? "").isEmpty { return (nil, "Dozable: a test run has no fake gh (DOZ_TEST_GH)") }
            return GitHubLogin.ghToken(environment: env)
        }
        let version: @Sendable () -> String = { DozableSettings.load(environment: env).string(SettingKey.githubCredentials) ?? "gh" }
        if vault.allBindings.contains(where: { $0.id == CredentialBinding.github.id }) == false || p.proxy.github?.mode != mode {
            vault.setProvider(.github, ttl: GitHubLogin.cacheSeconds, version: version, read: read)
        }
        p.proxy.github = GitHubGate(mode: mode, sandbox: who)
        p.proxy.githubUpstreamForTests = TestSafety.guarded(env) ? GitHubLogin.testUpstream(environment: env) : nil
        vault.restorePlaceholderHashes((f.placeholderHashes ?? [:]).filter { $0.value == CredentialBinding.github.id })
        HostLog.line("\(MacPlace.name): session \(s): GitHub as you (\(mode.rawValue)) through its proxy")
    }

    /// 683 M4: a fenced session's doors (`MacFenceDoor`): its SSH agent relay and gh's door, while this host serves it.
    func openFenceDoors(_ s: String, _ f: MacFenceRecord) {
        openFenceDoors(s, sshAgent: f.sshAgent == true, github: f.github != nil)
    }

    func openFenceDoors(_ s: String, sshAgent: Bool, github: Bool) {
        macDoors[s]?.close()
        macDoors[s] = nil
        guard sshAgent || github else { return }
        let dir = (mac.socket(s) as NSString).deletingLastPathComponent
        let sockets = MacFencePaths.resolve(dir) ?? dir
        let env = mac.hostEnvironment
        let agent = sshAgent ? sockets + "/" + s + ".agent" : nil
        if agent != nil, MacFenceDoor.agentSocket(env) == nil {
            note(MacPlace.name, "session \(s) on this Mac asks for your SSH agent, but this daemon sees none (SSH_AUTH_SOCK) — start one and add a key (ssh-add)")
        }
        macDoors[s] = MacFenceDoorSet(session: s, agent: agent, upstream: { MacFenceDoor.agentSocket(env) }, gh: github ? sockets + "/" + s + ".gh" : nil)
    }

    /// `doz sessions bridges @mac S [--open-url on|off] [--open-files on|off] [--clipboard write|off]`: a fenced session's
    /// bridges, changed live (the next event follows them).
    func macBridges(_ r: HostRequest) async throws -> SessionBridges {
        let s = try macSession(r, "doz sessions bridges @mac SESSION")
        guard let f = mac.records().sessions[s]?.fence else {
            throw HostError(.notFound, "no fenced session \(s) on this Mac — an unfenced session opens things itself (doz sessions @mac)")
        }
        var b = f.bridges ?? MacFenceBridges(openURL: false, openFiles: false, clipboard: false)
        guard let want = r.macBridges, want.openURL != nil || want.openFiles != nil || want.clipboard != nil else {
            return SessionBridges(session: s, bridges: b, changed: nil)
        }
        guard !readOnly else { throw HostError(.unavailable, "session-bridges needs the daemon") }
        if let v = want.openURL { b.openURL = v }
        if let v = want.openFiles { b.openFiles = v }
        if let v = want.clipboard { b.clipboard = v }
        let now = b
        await mac.updateRecord(s) { $0.fence?.bridges = now }
        let words = "open URL \(b.openURL ? "on" : "off"), open files \(b.openFiles ? "on" : "off"), clipboard \(b.clipboard ? "write" : "off")"
        note(MacPlace.name, "session \(s) on this Mac: bridges \(words) — from the next one")
        return SessionBridges(session: s, bridges: b, changed: words)
    }

    /// A fenced session put text on the clipboard just now (the time only — the dashboard says "last copy 2 min ago").
    func noteMacCopy(_ s: String) { macLastCopy[s] = Date() }

    /// `doz sessions @mac --transcripts S`: its archived conversations (newest first).
    func macTranscriptsList(_ r: HostRequest) throws -> MacTranscripts.Listing {
        let s = try macSession(r, "doz sessions @mac --transcripts SESSION")
        let root = (MacFencePaths.resolve(mac.folder.path) ?? mac.folder.path) + "/transcripts/" + s
        let items = MacTranscripts.list(root)
        let rec = mac.records().sessions[s]
        if items.isEmpty, rec == nil, MacFenceHostFS.kind(root) == nil {
            throw HostError(.notFound, "no session \(s) on this Mac, and no conversations of it kept (doz sessions @mac)")
        }
        var to: String?
        if let f = rec?.fence, let id = f.agent, let m = AgentRecipes.macAgent(program: id)?.launch.macConfig, let home = mac.fenceHome() {
            to = home + "/" + m.homeName + "/" + m.transcripts.folder(workdir: rec!.workdir)
        }
        var l = MacTranscripts.Listing(session: s, items: items, carriedTo: to)
        if let rec {
            l.workdir = rec.workdir
            let own = MacTranscriptExport.ownFiles(rec, carriedTo: to, projects: MacPlace.claudeProjects(mac.hostEnvironment))
            l.conversations = own.items
            l.notes = own.notes.isEmpty ? nil : own.notes
        }
        return l
    }

    /// A fenced session's git guard, its stop wired to every process of the fence.
    func makeFenceWatch(_ s: String, workdir: String, roots: [String], gitCommon: [String] = [], sentinel: String, anti: String) -> MacFenceWatch {
        let w = MacFenceWatch(sentinel: sentinel, anti: anti)
        w.guardian = MacFenceGitGuard(session: s, workdir: workdir, roots: roots, gitCommon: gitCommon, stateFolder: mac.fenceState(s), quarantine: mac.quarantine(s),
                                      stop: { [w] in w.stopNow() },
                                      report: { [weak self, w] v in Task { await self?.macFenceViolated(s, v, pids: w.stopped) } })
        return w
    }

    /// The git guard found a violation and stopped the session: recorded, said.
    func macFenceViolated(_ s: String, _ v: MacFenceGitViolation, pids: [Int]) async {
        let why = v.what.prefix(4).joined(separator: "; ")
        await mac.updateRecord(s) { rec in
            guard var f = rec.fence else { return }
            f.stoppedForGit = why
            f.stoppedPids = Array(Set((f.stoppedPids ?? []) + pids)).sorted()
            rec.fence = f
        }
        note(MacPlace.name, "session \(s) on this Mac STOPPED: a git config change a fenced session may not make (\(why)) in \(DisplayPath.tilde(v.path)) — "
             + "taken out and kept aside (doz sessions @mac --quarantine \(s)); doz sessions resume @mac \(s) continues it")
        metrics?.record(run: metricsRun, action: "mac session stopped (git)", sandbox: MacPlace.name, image: "", startedAt: Date(), durationMs: 0,
                        detail: ["session": s, "processes": String(pids.count)])
    }

    /// The fenced sessions this host keeps up (their git guard and proxy need a host).
    public func fencedMacSessions() async -> [String] {
        for s in Set(macFenceWatches.keys).union(macProxies.keys).sorted() where !(await mac.isRunning(s)) {
            dropFenceWatch(s)
            dropFenceProxy(s)
            macDenials.unwatch(session: s)
            // 683: its program ended by itself (or is gone): its conversations go back now.
            if let t = await macCarryBack(s) { note(MacPlace.name, "session \(s) on this Mac ended: \(t)") }
            macSessionRowEnded(s)
        }
        return Set(macFenceWatches.keys).union(macProxies.keys).sorted()
    }

    func dropFenceWatch(_ s: String) {
        macFenceWatches[s]?.guardian.cancel()
        macFenceWatches[s] = nil
    }

    /// A proxy made off the open's path takes its place (one already there — a restart raced it — is stopped first).
    func installProxy(_ s: String, _ p: MacFenceProxy) {
        // Only the session's CURRENT socket (a restart in the meantime made a new one).
        guard let f = mac.records().sessions[s]?.fence, f.proxyPort == Int(p.port) else { p.stop(); return }
        macProxies[s]?.stop()
        unbindFenceAccount(s)
        bindFenceAccount(s, p, f)
        bindFenceGitHub(s, p, f)
        bindFenceSecrets(s, p, f)                   // 692
        if macDoors[s] == nil { openFenceDoors(s, f) }
        macDoors[s]?.attach(p.proxy)
        p.start()
        macProxies[s] = p
    }

    /// This host stops serving session `s`'s proxy (its holder keeps the socket while it lives).
    func dropFenceProxy(_ s: String) {
        macProxies[s]?.stop()
        macProxies[s] = nil
        macDoors[s]?.close()
        macDoors[s] = nil
        unbindFenceAccount(s)
    }

    /// A hand-over (this host's program was replaced and only fenced sessions keep it up): every proxy stops accepting —
    /// new connections wait in the holders' backlogs for the next host — the idle ones are closed and the open tunnels
    /// get up to `timeout` seconds to finish. Returns how many were cut.
    public func drainMacProxies(timeout: Double) async -> Int {
        let all = Array(macProxies.values)
        macProxies = [:]
        let cut = await withTaskGroup(of: Int.self) { g in
            for p in all { g.addTask { await Task.detached { p.listener.drain(timeout: timeout) }.value } }
            return await g.reduce(0, +)
        }
        return cut
    }

    /// A fenced session's proxy from its holder (`GETFD`) — at adoption: the record's policy and password hash, the CA
    /// in the store. Nothing when the record has no proxy (an older one) or the holder holds nothing.
    func adoptFenceProxy(_ s: String, _ f: MacFenceRecord) {
        guard macProxies[s] == nil, let port = f.proxyPort, let secret = f.proxySecretSHA256 else { return }
        guard let fd = DeckholdSocket.heldSocket(path: mac.socket(s)) else {
            HostLog.line("\(MacPlace.name): session \(s): its holder handed no proxy socket — its network waits")
            return
        }
        guard MacFenceNetwork.port(of: fd) == UInt16(port) else {
            close(fd)
            HostLog.line("\(MacPlace.name): session \(s): its holder's socket is not its recorded port \(port) — not served")
            return
        }
        let ca = try? SandboxCA.loadOrCreate(in: URL(fileURLWithPath: mac.fenceState(s)), sandbox: "mac-\(s)")
        do {
            let p = try MacFenceProxy(session: s, fd: fd, port: UInt16(port), policy: f.policy ?? .permissions(["model"], preset: "locked"),
                                      secretSHA256: secret, ca: ca, environment: mac.hostEnvironment, hostPorts: f.hostPorts ?? [])
            bindFenceAccount(s, p, f)
            bindFenceGitHub(s, p, f)
            bindFenceSecrets(s, p, f)               // 692: read again from the keychain by a new daemon
            if macDoors[s] == nil { openFenceDoors(s, f) }
            macDoors[s]?.attach(p.proxy)
            p.start()
            macProxies[s] = p
        } catch {
            close(fd)
            HostLog.line("\(MacPlace.name): session \(s): its proxy did not start (\(error))")
        }
        macDenials.watch(session: s, tag: f.tag)
    }

    // MARK: the network of a fenced session (`doz net … @mac --session S`)

    /// `net-permissions`, `net-policy`, `net-log` for one fenced session.
    func macNet(_ r: HostRequest) async throws -> JSONValue {
        let s = try macSession(r, "doz net \(r.op == .netLog ? "log" : "show") @mac --session SESSION")
        guard let rec = mac.records().sessions[s], let f = rec.fence else {
            throw HostError(.notFound, "no fenced session \(s) on this Mac — only a fenced session has a proxy and permissions (doz sessions @mac)")
        }
        guard let stored = f.policy else {
            throw HostError(.invalid, "session \(s) on this Mac was opened before fenced sessions had a network — doz sessions restart @mac \(s) gives it one")
        }
        let live = macProxies[s]
        let policy = live?.proxy.policy ?? stored
        let records = live?.proxy.log.records ?? []
        switch r.op {
        case .netPermissions:
            var rep = PermissionPolicy.report(name: "@mac \(s)", policy: policy, base: AgentPermissions.macBase, log: records,
                                              hostPorts: live?.proxy.hostPorts ?? f.hostPorts ?? [],                // 691
                                              hostPortsLive: DozableSettings.load().bool(SettingKey.hostPortsLive))
            rep.base = nil
            rep.secrets = Self.secretRows(f.secrets, vault: live?.proxy.vault)                        // 692
            return try JSONValue(encoding: rep)
        case .netLog:
            if r.denials == true {
                return try JSONValue(encoding: FenceDenials(session: s, denialLog: readOnly ? "off" : macDenials.status, denials: macDenials.denials(s)))
            }
            return try JSONValue(encoding: records.filter { r.deniedOnly != true || $0.verdict == .denied })
        default:
            if isPolicyQuery(r) { return try JSONValue(encoding: policy) }
            guard !readOnly else { throw HostError(.unavailable, "net-policy needs the daemon") }
            // 691: `host:PORT` — this Mac's ports, edited beside the policy (the record and the live proxy).
            let hostGrant = try PermissionPolicy.hostWords(r.grant ?? []).ports, hostRevoke = try PermissionPolicy.hostWords(r.revoke ?? []).ports
            if !hostGrant.isEmpty || !hostRevoke.isEmpty {
                let list = try PermissionPolicy.editedHostPorts(f.hostPorts ?? [], model: nil, grant: hostGrant, revoke: hostRevoke,
                                                                live: DozableSettings.load().bool(SettingKey.hostPortsLive))
                await mac.updateRecord(s) { $0.fence?.hostPorts = list.isEmpty ? nil : list }
                live?.proxy.hostPorts = list
                note(MacPlace.name, "session \(s) on this Mac: this Mac's ports \(HostRoute.listText(list)) — from its next connection")
                let rest = (r.grant ?? []).contains { !HostRoute.isWord($0) } || (r.revoke ?? []).contains { !HostRoute.isWord($0) }
                if !rest && r.preset == nil && (r.allow ?? []).isEmpty && (r.deny ?? []).isEmpty && (r.removeHosts ?? []).isEmpty {
                    return try JSONValue(encoding: policy)
                }
            }
            let p = try Self.editedPolicy(policy, r, base: AgentPermissions.macBase, agent: nil)
            live?.proxy.policy = p
            await mac.updateRecord(s) { $0.fence?.policy = p }
            // GitHub as you follows the policy DOWN live (taking github:as-you or github:push away); up only at a start.
            if let live, let now = mac.records().sessions[s]?.fence { bindFenceGitHub(s, live, now) }
            note(MacPlace.name, "session \(s) on this Mac: network policy \(p.preset ?? "custom") (\(p.rules.count) rules) — from its next connection")
            return try JSONValue(encoding: p)
        }
    }

    /// `doz sessions resume @mac S`: a session stopped for a git config change continues — refused while a change outside
    /// the allowlist is there again.
    func macResume(_ r: HostRequest) async throws -> SessionResumed {
        guard !readOnly else { throw HostError(.unavailable, "session-resume needs the daemon") }
        let s = try macSession(r, "doz sessions resume @mac SESSION")
        guard let rec = mac.records().sessions[s], let f = rec.fence else {
            throw HostError(.notFound, "no fenced session \(s) on this Mac (doz sessions @mac)")
        }
        guard f.stoppedForGit != nil else {
            throw HostError(.invalid, "session \(s) on this Mac is not stopped for a git config change — suspended with Ctrl-Z? doz sessions fg @mac \(s)")
        }
        let w: MacFenceWatch
        if let have = macFenceWatches[s] { w = have } else {
            w = makeFenceWatch(s, workdir: rec.workdir, roots: [rec.workdir] + f.writable, gitCommon: f.gitCommon ?? [], sentinel: f.sentinel, anti: f.antiSentinel)
            w.pid = rec.pid.map { pid_t($0) }
            macFenceWatches[s] = w
            _ = w.guardian.adopt()
        }
        let again = w.guardian.check()
        if !again.isEmpty {
            throw HostError(.failed, "session \(s) stays stopped: a git config change a fenced session may not make is there again ("
                            + again.flatMap(\.what).prefix(3).joined(separator: "; ") + ") — taken out again; doz sessions @mac --quarantine \(s)")
        }
        let pids = (f.stoppedPids ?? []) + w.stopped
        MacFenceStop.resume(sentinel: f.sentinel, anti: f.antiSentinel, program: rec.pid.map { pid_t($0) }, also: pids)
        w.clearStopped()
        await mac.updateRecord(s) { rec in
            rec.fence?.stoppedForGit = nil
            rec.fence?.stoppedPids = nil
        }
        note(MacPlace.name, "session \(s) on this Mac resumed")
        return SessionResumed(session: s, processes: Set(pids).count)
    }

    /// 865: `doz sessions fg @mac S` (and the attach panel's `z`): SIGCONT to the program — its holder's CONTINUE when it
    /// announced one (`cont=1`), else the daemon's own `kill(pid, SIGCONT)` (an older holder). Refused for a fenced session
    /// stopped for a git config change: that stop is a guard's decision, continued only by `doz sessions resume`.
    func macFg(_ r: HostRequest) async throws -> SessionContinued {
        guard !readOnly else { throw HostError(.unavailable, "session-fg needs the daemon") }
        let s = try macSession(r, "doz sessions fg @mac SESSION")
        let rec = mac.records().sessions[s]
        if case .refuse(let why) = SessionFgPlan.decide(session: s, stoppedForGit: rec?.fence?.stoppedForGit, holderAnnouncesContinue: false) {
            throw HostError(.invalid, why)
        }
        guard case .info(let line) = await mac.state(s), let info = SessionInfo.parseList(line).first, let pid = info.pid else {
            throw await macNotRunning(s)
        }
        // Read again: a guard that stopped it meanwhile still wins.
        let plan = SessionFgPlan.decide(session: s, stoppedForGit: mac.records().sessions[s]?.fence?.stoppedForGit, holderAnnouncesContinue: info.cont)
        let program = rec?.argv.first.map { ($0 as NSString).lastPathComponent } ?? s
        let how: String
        switch plan {
        case .refuse(let why):
            throw HostError(.invalid, why)
        case .holder:
            guard await DeckholdSocket.continueProgram(path: mac.socket(s)) != nil else {
                throw HostError(.failed, "session \(s) on this Mac: its holder did not answer")
            }
            how = "holder"
        case .signal:
            guard kill(pid_t(pid), SIGCONT) == 0 else {
                throw HostError(.failed, "session \(s) on this Mac: SIGCONT to pid \(pid) failed (\(String(cString: strerror(errno))))")
            }
            how = "signal"
        }
        note(MacPlace.name, "session \(s) on this Mac: \(program) continued (fg, pid \(pid))")
        return SessionContinued(place: MacPlace.name, session: s, pid: pid, program: program, how: how)
    }

    /// `doz sessions @mac --quarantine S`: what the git guard took out, newest first (text the host wrote — never a
    /// link's content).
    func macQuarantine(_ r: HostRequest) throws -> SessionQuarantine {
        let s = try macSession(r, "doz sessions @mac --quarantine SESSION")
        let dir = mac.quarantine(s)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".txt") }.sorted(by: >)
        var items: [SessionQuarantine.Item] = []
        for n in names.prefix(50) {
            guard let d = try? MacFenceHostFS.readRegular(dir + "/" + n, maximum: 64 << 10) else { continue }
            items.append(.init(name: n, text: String(decoding: d, as: UTF8.self)))
        }
        if items.isEmpty, mac.records().sessions[s]?.fence == nil {
            throw HostError(.notFound, "no fenced session \(s) on this Mac (doz sessions @mac)")
        }
        return SessionQuarantine(session: s, items: items)
    }

    /// Open a FENCED session (`r.macFence`): its fence and folder made, its git guard's baseline recorded BEFORE the
    /// program starts, then the holder with sandbox-exec in front of the program; then the watch, followed by a full
    /// check (so a change made before the watch began is dealt with too — the order adoption uses), off the start's path.
    /// 692: `secrets` — a NEW open's `--secret` grants (none: it has none; a previous record's are revoked once its record
    /// is replaced); nil — a restart, which keeps the record's secrets (their values from memory or the keychain) with a
    /// fresh placeholder each.
    /// 792: whether a fenced agent's private home answers Claude's bypass screen: kept (by you, an agent running as you, or
    /// a trusted agent — keeping is consenting) and its own command bypasses its permissions. Pure.
    nonisolated static func acceptsBypass(kept: Bool, argv: [String]) -> Bool { kept && MacPlace.bypassesPermissions(argv) }

    func macOpenFenced(_ r: HostRequest, request: MacFenceRequest, holder: URL, name: String, argv: [String]?, workdir: String?,
                       recordedArgv: [String]?, previous: MacFenceRecord?, size: TermSize, extra: [String: String]?,
                       claudeSessionID: String? = nil, secrets given: [LaunchSecretGrant]? = nil, botSecrets: [LaunchSecret]? = nil,
                       managerStart: Data? = nil, startFolder: String = "manager",
                       keep: MacSessions.KeepOnOpen = .preserve) async throws -> (MacSessions.Opened, MacFence, [String], [String]) {
        // 691: `--permissions host:PORT` words are this Mac's ports (`--host-port`), never the policy's.
        var request = request
        if let words = request.permissions {
            let (ports, rest) = try PermissionPolicy.hostWords(PermissionPolicy.splitWords(words))
            if !ports.isEmpty {
                request.hostPorts = HostRoute.merged(request.hostPorts ?? [], add: ports)
                request.permissions = rest.isEmpty ? nil : rest
            }
        }
        guard let wd = workdir else { throw HostError(.invalid, "a fenced session needs its folder (--folder DIR; doz run sends the folder you are in)") }
        let t0 = ContinuousClock.now
        let settings = DozableSettings.load()
        let fenceRead = MacFencePaths.fenceReadEntries(settings.string(SettingKey.macFenceRead) ?? "")
        // Its permissions: as asked; a restart keeps its policy (live edits included); else the setting.
        let policy: NetworkPolicy
        // 683 M4: GitHub as you is two of the sandboxes' permissions in its policy (github:as-you, github:push).
        let gitHub = (["read": ["github:as-you"], "push": ["github:as-you", "github:push"]] as [String: [String]])[request.github ?? "off"] ?? []
        if let words = request.permissions { policy = try MacFenceNetwork.policy(words: words + gitHub) }
        else if let kept = previous?.policy { policy = kept }
        else { policy = try MacFenceNetwork.policy(words: [settings.string(SettingKey.macPermissions) ?? "standard"] + gitHub) }
        // 683: a key in the environment would sit beside the swapped login — refused (an account gives it).
        for k in (extra ?? [:]).keys where ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN"].contains(k) {
            throw HostError(.invalid, "-e \(k): a fenced session gets its Claude login through Dozable's proxy — doz run @mac --account NAME (doz account ls), never a key in its environment")
        }
        // 692: a secret's variables are never the caller's to set (a restart keeps the record's secrets).
        let keptSecrets = given == nil ? (previous?.secrets ?? []) : []
        try Self.refuseSecretVariables((given ?? []).map(\.secret) + keptSecrets + (botSecrets ?? []), extra)
        // 683: its agent's login (only a program whose embedded recipe declares a config folder: Claude Code).
        var login: (account: String?, placeholders: [String: String]) = (nil, [:])
        if let program = argv.flatMap(MacPlace.program), AgentRecipes.macAgent(program: program) != nil {
            let a = try fenceAccount(request.account, settings: settings)
            login = (a.account, a.placeholders)
        } else if request.account != nil {
            throw HostError(.invalid, "--account is for Claude Code (doz run @mac --fenced --account NAME -- claude)")
        }
        // 683 M4: GitHub as you — a placeholder in GH_TOKEN (git's helper and gh read it); the proxy swaps it on GitHub.
        if ["read", "push"].contains(request.github ?? "off") {
            for k in (extra ?? [:]).keys where ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN"].contains(k) {
                throw HostError(.invalid, "-e \(k): a fenced session with --github gets GitHub through Dozable's proxy — never a token in its environment")
            }
            login.placeholders["GH_TOKEN"] = CredentialVault.placeholderPrefix + (0..<24).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        }
        // 792: keeping is consenting — a kept agent whose command bypasses its permissions has Claude's bypass screen
        // answered in its private home (who may keep it so is rule 2's ceiling, checked before this: `keepRefusal`).
        let keptNow: Bool
        switch keep {
        case .set(let k): keptNow = k != nil
        case .preserve: keptNow = mac.records().sessions[name]?.keep.map { $0.endedByYou == nil } ?? false
        }
        let acceptBypass = Self.acceptsBypass(kept: keptNow, argv: argv ?? recordedArgv ?? [])
        // 928: a fenced agy cannot run without a loopback port of its own choosing — refused before anything is made.
        let isAgy = MacAgyHome.applies(argv: argv ?? recordedArgv ?? [])
        if isAgy, let why = MacAgyHome.refusal(anyLocalPort: request.anyLocalPort == true) { throw HostError(.invalid, why) }
        let prep = try await mac.prepareFence(session: name, workdir: wd, request: request, fenceRead: fenceRead, previous: previous,
                                              trust: MacFenceNetwork.trust(policy), argv: argv, bridges: MacFenceBridges.resolve(request, settings: settings),
                                              placeholders: login.placeholders, account: login.account, acceptBypass: acceptBypass, settings: settings)
        var f = prep.fence
        f.presetName = AgentPermissions.presetName(policy.permissions ?? [], base: AgentPermissions.macBase)
        // 692: its secrets — a new open's checked against this fence (the file outside everything it could read, the
        // destination reachable by its permissions and ports) and kept; a restart's from its record. Each gets a fresh
        // placeholder (in VAR; with file= also in `etc/secrets/VAR`, named by FILEVAR) before anything runs.
        var secretLines: [String] = []
        if let given, !given.isEmpty {
            let checked = try checkedLaunchSecrets(given, readable: Self.fenceReadableRoots(f), readableWhat: "what the session can read",
                                                   hostPorts: f.hostPorts.map(\.port),
                                                   reach: { policy.evaluateConnection(host: $0, port: $1).kind != .deny }, allowFlag: "--permissions")
            let kept = keepLaunchSecrets(owner: LaunchSecrets.macOwner(name), checked)
            f.secrets = kept.records
            secretLines = kept.lines
        } else {
            f.secrets = keptSecrets
        }
        // A workspace's manager or worker: its bot-held secret (made by the daemon, never a client's — `botLaunchSecret`), or a
        // worker's daemon-made one (`daemonWorkerSecret`, already kept), replaces one of the same variable.
        if let bs = botSecrets, !bs.isEmpty {
            f.secrets = f.secrets.filter { x in !bs.contains { $0.variable == x.variable } } + bs
        }
        for x in f.secrets { f.placeholders[x.variable] = Self.newPlaceholder() }
        f.secretFiles = try Self.writeFenceSecretFiles(f)
        // A workspace's manager (or worker): its START, host-owned under etc/ (the program reads it, never writes it).
        if let text = managerStart {
            try MacFenceHostFS.ensureDirectory(f.etc + "/" + startFolder)
            try MacFenceHostFS.writeAtomically(text, dir: f.etc + "/" + startFolder, name: "start.md", mode: 0o400)
        }
        // A new open drops what the record before it held (the record is replaced): its values leave memory, and the
        // sweep below deletes their keychain items once the new record is written.
        for old in previous?.secrets ?? [] where !f.secrets.contains(where: { $0.variable == old.variable }) {
            dropFenceSecretMemory(name, [old])
        }
        for l in secretLines { note(MacPlace.name, "session \(name): " + l) }
        // 687: listening on any port, by the setting at this open (a restart follows it too).
        f.loopbackListen = settings.string(SettingKey.macFenceLoopbackListen) == "on"
        // 822: with any local port, Dozable's own ports as they are now — refused in its profile.
        if f.anyLocalPort { f.dozablePorts = Self.dozableLocalPorts(settings) }
        dropFenceWatch(name)
        dropFenceProxy(name)
        // 683 M4: its doors listen before its program starts (the proxy is attached once this host has made it).
        openFenceDoors(name, sshAgent: f.sshAgent, github: f.github != nil)
        // The proxy: a new socket on this Mac's loopback (its holder will hold it), a new password, the session's CA.
        let (lfd, port) = try MacFenceNetwork.bindLoopback()
        f.proxyPort = port
        let password = LoopbackProxyListener.newPassword()
        let secret = LoopbackProxyListener.sha256(password)
        var ca: SandboxCA?
        do {
            let c = try SandboxCA.loadOrCreate(in: URL(fileURLWithPath: mac.fenceState(name)), sandbox: "mac-\(name)")
            try MacFenceNetwork.writeCA(c, etc: f.etc)
            ca = c
        } catch {
            HostLog.line("\(MacPlace.name): fenced session \(name): no CA (\(error)) — hosts that need request inspection are refused")
        }
        let t1 = ContinuousClock.now
        let w = makeFenceWatch(name, workdir: f.workdir, roots: f.writableRoots, gitCommon: f.gitCommon, sentinel: f.sentinel, anti: f.antiSentinel)
        let baseline: MacFenceGitBaseline
        do { baseline = try w.guardian.recordBaseline() } catch { close(lfd); dropFenceProxy(name); throw error }
        let t2 = ContinuousClock.now
        // 683: Claude Code's facts about where it runs — one combined --append-system-prompt (the record keeps the argv).
        var launch = argv
        if let a = argv, MacAgentPrompt.applies(argv: a, fenced: true, setting: settings.string(SettingKey.macAgentPrompt) ?? "fenced") {
            launch = MacAgentPrompt.argv(a, facts: MacAgentPrompt.facts(fence: f, agent: f.agent, workdir: f.workdir))
        }
        let o: MacSessions.Opened
        do {
            o = try await mac.open(session: name, argv: launch, workdir: f.workdir, extra: extra, size: size, holder: holder,
                                   recordedArgv: recordedArgv ?? argv, fence: f, gitBaseline: baseline,
                                   proxy: .init(fd: lfd, password: password, secretSHA256: secret, policy: policy, ca: ca != nil),
                                   claudeSessionID: claudeSessionID, keep: keep)
        } catch {
            close(lfd)
            dropFenceProxy(name)
            sweepLaunchSecrets()                    // 692: a secret kept for a session that never opened
            throw error
        }
        let t3 = ContinuousClock.now
        sweepLaunchSecrets()                        // 692: the record before this one (and an evicted one) may have had some
        // The holder holds its copy now; this host serves its own — made off the start's path (the proxy's TLS context
        // costs tens of ms): until it accepts, the program's connections wait in the socket's backlog.
        let env = mac.hostEnvironment
        let made = Task.detached { () -> MacFenceProxy? in
            do {
                let p = try MacFenceProxy(session: name, fd: lfd, port: port, policy: policy, secretSHA256: secret, ca: ca, environment: env,
                                          hostPorts: f.hostPorts)
                // 683: started by installProxy, once its login is bound (a request before that would pass unswapped).
                return p
            } catch {
                close(lfd)
                HostLog.line("\(MacPlace.name): fenced session \(name): its proxy did not start (\(error)) — its connections wait until the next daemon")
                return nil
            }
        }
        Task { [weak self] in
            if let p = await made.value { await self?.installProxy(name, p) }
        }
        macDenials.watch(session: name, tag: f.tag)
        func ms(_ a: ContinuousClock.Instant, _ b: ContinuousClock.Instant) -> String {
            let d = b - a
            return String(format: "%.1f", Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
        }
        HostLog.line("\(MacPlace.name): fenced open of \(name): fence and folder \(ms(t0, t1)) ms, git baseline \(ms(t1, t2)) ms, holder \(ms(t2, t3)) ms")
        w.pid = o.pid.map { pid_t($0) }
        macFenceWatches[name] = w
        let guardian = w.guardian!
        Task.detached {
            guardian.start()
            _ = guardian.check()
        }
        // 928: what a fenced agy still lacks (its sign-in without --keychain, Google's hosts its permissions refuse).
        let agyNotes = isAgy ? MacAgyHome.notes(session: name, keychain: f.keychain,
                                                allowed: { policy.evaluateConnection(host: $0, port: 443).kind != .deny }) : []
        for n in agyNotes { HostLog.line("\(MacPlace.name): session \(name): \(n)") }
        return (o, f, prep.notes + agyNotes, secretLines)
    }

    func macRows(only: String? = nil) async -> [SessionRow] {
        var rows = await mac.rows(only: only)
        // 790b: a holder still in a login that has ended (797: not merely another login than this daemon's — `HolderLogin`);
        // a kept agent's standing consent (when it needs one).
        let loginRecs = mac.records().sessions
        for i in rows.indices {
            let s = rows[i].name
            if !rows[i].ended, rows[i].gone != true, let rec = loginRecs[s], rec.keep?.loginResume == nil,
               macHolderLogin(rec, daemonState: loginState).leftBehind { rows[i].oldLogin = true }
            // F6: needed when kept with No fence and bypassed by its command, its settings or its screen.
            if let rec = loginRecs[s], rec.keep != nil {
                // 791m: keeping is consenting — no consent is ever "needed" now (the fields stay, empty, for older pages).
                let (_, _, eff) = consentFacts(rec)
                if eff.bypass { rows[i].bypassed = true; rows[i].bypassFrom = eff.from == "command" ? nil : eff.words }
            }
            if !rows[i].ended, let w = claudeWatch[s], !w.marks.isEmpty { rows[i].claudeMarks = w.marks }
            if let rec = loginRecs[s], rec.keep == nil, !rows[i].ended {
                let eff = effectiveMode(rec)
                if eff.bypass, eff.from != "command" { rows[i].bypassed = true; rows[i].bypassFrom = eff.words }
            }
        }
        for i in rows.indices where rows[i].ended {
            rows[i].status = statuses[MacPlace.name]?[rows[i].name]          // done/error outlive the program
        }
        for i in rows.indices where !rows[i].ended {
            if let kept = statuses[MacPlace.name]?[rows[i].name], let now = rows[i].status, kept.sameReport(as: now) { rows[i].status = kept }
            else { rows[i].status = stampedStatus(MacPlace.name, session: rows[i].name, rows[i].status) }   // 859
        }
        // A fenced one's network as this host serves it, and the refusals its fence logged.
        for i in rows.indices where rows[i].fence != nil {
            let s = rows[i].name
            if let p = macProxies[s] {
                rows[i].fence?.network = "proxy"
                rows[i].fence?.permissions = p.proxy.policy.permissions
                rows[i].fence?.preset = AgentPermissions.presetName(p.proxy.policy.permissions ?? [], base: AgentPermissions.macBase)
            } else if rows[i].ended, rows[i].fence?.network != "none" {
                rows[i].fence?.network = nil
            }
            if !readOnly {
                rows[i].fence?.denialLog = macDenials.status
                rows[i].fence?.denialsSeen = macDenials.denials(s).count
                rows[i].fence?.lastCopyAt = macLastCopy[s]
            }
        }
        // 683 M5: the capabilities again, with what this host knows now — the record's alone said "waiting for a host"
        // even while this host served the network, and kept saying it after the program ended. Still ONE function.
        let recs = mac.records().sessions, home = mac.fenceHome()
        for i in rows.indices where rows[i].fence != nil {
            guard let rec = recs[rows[i].name] else { continue }
            var shape = MacCapabilityShape(session: rows[i].name, record: rec, home: home)
            if let p = macProxies[rows[i].name] {
                shape.network = "proxy"
                shape.preset = PermissionPolicy.presetWord(p.proxy.policy, base: AgentPermissions.macBase)
            } else if rows[i].ended {
                shape.network = nil
            }
            rows[i].capabilities = MacFence.capabilities(shape)
        }
        if !readOnly {
            for r in rows where !r.ended { await watchStatus(MacPlace.name, session: r.name) }
        }
        let member = workspaces.membership()
        for i in rows.indices { rows[i].workspace = member["mac:" + rows[i].name] }
        return rows
    }

    func macOpen(_ given: HostRequest, botSecrets: [LaunchSecret]? = nil, managerStart: Data? = nil, startFolder: String = "manager",
                 workspaceAgent asWorkspaceAgent: Bool = false) async throws -> SessionOpened {
        guard !readOnly else { throw HostError(.unavailable, "open-session needs the daemon") }
        // 790a: a kept session is restarted from its record, which never holds an -e value.
        if given.keep == true, given.environment?.isEmpty == false { throw Self.keepWithEnvironmentRefusal }
        // 791m (rule 2): who may keep it as it will run.
        let who = acting(given)
        // 928: a workspace's manager or worker (Dozable plans its command; `launchAgentOnMac` says so — an unfenced one has
        // no START or secret here): its Remote Control at launch follows `agent.workspace_remote_control` too.
        let workspaceAgent = asWorkspaceAgent || managerStart != nil || botSecrets != nil
        if given.keep == true, let why = ActingFor.keepRefusal(who, agent: given.session ?? "it", fenced: given.macFence != nil,
                                                               bypass: given.argv.map(MacPlace.bypassesPermissions) ?? false, agentsActAsYou: agentsActAsYou) {
            throw HostError(.notPermitted, why)
        }
        let keepOnOpen: MacSessions.KeepOnOpen = .set(given.keep == true ? MacKeep(since: Date()).startedNow() : nil)
        var r = given
        // 771: a session opened in a workspace's place on this Mac reaches THIS store's chat server; an adopted agent's gets
        // its chat token too (`adoptedMacDelivery`, shared with the restart's reopen).
        var botSecrets = botSecrets
        if let s = r.session {
            let d = try adoptedMacDelivery(s, fence: r.macFence, environment: r.environment, botSecrets: botSecrets, recorded: nil)
            r.environment = d.environment; r.macFence = d.fence; botSecrets = d.botSecrets
        }
        let located = MacDeckhold.locate()
        guard let holder = located.url else {
            throw HostError(.unavailable, "sessions on this Mac need deckhold-mac beside doz — \(located.why ?? "it is not there")")
        }
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        let size = TermSize(cols: r.cols ?? TermSize.unattached.cols, rows: r.rows ?? TermSize.unattached.rows)
        // 791m (M6): a Claude started into a conversation another live Claude holds is refused, naming it.
        if let argv = r.argv, MacPlace.isClaude(argv), let id = MacPlace.askedConversation(argv) {
            let projects = MacPlace.claudeSessions(mac.hostEnvironment)
            if let pid = ClaudeConversations.holders(sessions: projects)[id]?.first {
                let owner = mac.records().sessions.first { $0.value.pid == pid }.map { "session \($0.key) on this Mac" } ?? Self.processWords(pid)
                throw HostError(.conflict, "conversation \(id) is open in another Claude (\(owner)): not started into it, so two Claudes don't write one conversation — end that one first")
            }
        }
        // 861: a terminal's handoff — unfenced only, the setting on, checked whole.
        let handoffWanted = r.terminalHandoff != nil
        // A handoff that is refused (or its file not written) never fails the start: it runs without it, said.
        var handoffNotes: [String] = []
        var handoff: TerminalHandoff?
        if let req = r.macFence {
            let name = try mac.sessionName(r.session, argv: r.argv)
            // A session of that name runs already: it is not opened twice (and its folder is not re-seeded under it).
            if await mac.isRunning(name) {
                let rec = mac.records().sessions[name]
                var s = SessionOpened(name: MacPlace.name, session: name, created: false)
                s.bypassed = rec?.bypassed
                s.fenced = rec?.fence != nil
                s.notice = rec?.fence == nil ? "\(name) already runs on this Mac UNFENCED — doz sessions end @mac \(name) first" : nil
                return s
            }
            // 853: pre-trust its folder where its program's adapter does it in the argv (Antigravity), fenced too.
            let trusted = macPreTrust(session: name, workdir: r.folder, argv: r.argv, fenced: true, who: who, workspaceAgent: workspaceAgent)
            let (o, f, notes0, secretLines) = try await macOpenFenced(r, request: req, holder: holder, name: name, argv: trusted.argv, workdir: r.folder,
                                                                     recordedArgv: trusted.argv == r.argv ? nil : r.argv, previous: mac.records().sessions[name]?.fence, size: size,
                                                                     extra: r.environment, secrets: r.secrets ?? [], botSecrets: botSecrets,
                                                                     managerStart: managerStart, startFolder: startFolder, keep: keepOnOpen)
            let notes = notes0 + (o.created ? [trusted.note].compactMap { $0 } : [])
            if let p = mac.records().sessions[o.session]?.pid { keeperSeenPid[o.session] = p }
            note(MacPlace.name, "session \(o.session) opened on this Mac, fenced" + (f.keychain ? " (Keychain open)" : "")
                 + (o.bypassed ? " — its own argv bypasses permissions" : ""))
            metrics?.record(run: metricsRun, action: "mac session open", sandbox: MacPlace.name, image: "", startedAt: Date(), durationMs: 0,
                            detail: ["session": o.session, "bypassed": o.bypassed ? "yes" : "no", "fenced": "yes"])
            if o.created { macSessionRowOpened(o.session, argv: r.argv) }
            await watchStatus(MacPlace.name, session: o.session)
            if o.created { macScheduleLearn(o.session) }
            // 795 (D-F7): its Claude Code agents are reached by inbox in it.
            let inboxNotes = o.created ? await holdClaudeInboxes(session: o.session) : []
            var s = SessionOpened(name: MacPlace.name, session: o.session, created: o.created)
            s.bypassed = o.bypassed ? true : nil
            s.fenced = true
            s.fenceLine = f.line()
            let allNotes = notes + inboxNotes
            s.fenceNotes = allNotes.isEmpty ? nil : allNotes
            s.secretLines = secretLines.isEmpty ? nil : secretLines
            if handoffWanted, let label = r.terminalHandoff?.label {
                s.notice = [s.notice, "fenced: not connected to \(label) (a fenced session never takes a terminal's handoff)"].compactMap { $0 }.joined(separator: "\n")
            }
            if o.created, given.keep == true { s.kept = true; await recordKeep(o.session, by: who); syncLoginItemForKeepers() }
            if o.created { await markHold(o.session, given.hold) }
            return s
        }
        // 792: pre-trust its folder for Claude (No fence), for whoever may start it so; 853: every vendor, by its adapter.
        let trusted = macPreTrust(session: r.session ?? "new", workdir: r.folder, argv: r.argv, who: who, workspaceAgent: workspaceAgent)
        let preTrusted = trusted.note
        // 861: the handoff's file first (the program may read it at once), then the program with its variables and prompt.
        var handoffName: String?
        if Self.terminalHandoffOn(), let given = r.terminalHandoff {
            let n = try mac.sessionName(r.session, argv: r.argv)
            if !(await mac.isRunning(n)) {
                let folder = mac.folder
                let t = Self.takeHandoff(given) { try TerminalHandoffFile.write($0, sessionsFolder: folder, session: n) }
                handoff = t.handoff
                handoffName = t.handoff != nil ? n : nil
                if let w = t.note { handoffNotes.append(w) }
            }
        }
        let launch = Self.macHandoffArgv(trusted.argv, workdir: r.folder, handoff: handoffName != nil ? handoff : nil)
        let o: MacSessions.Opened
        do {
            o = try await mac.open(session: r.session, argv: launch.argv, workdir: r.folder, extra: r.environment,
                                   size: size, holder: holder, recordedArgv: r.argv, keep: keepOnOpen,
                                   handoff: handoffName != nil ? handoff : nil, handoffInjected: launch.injected,
                                   handoffRecord: .set(handoffName != nil ? handoff.map { MacHandoffRef($0) } : nil))
        } catch {
            if let n = handoffName, mac.records().sessions[n]?.handoff == nil { TerminalHandoffFile.remove(sessionsFolder: mac.folder, session: n) }
            throw error
        }
        if o.created, let h = handoff, handoffName == o.session {
            note(MacPlace.name, "session \(o.session) on this Mac got \(h.label)'s handoff (\(h.names.count) variables)")
        }
        if o.created {
            note(MacPlace.name, "session \(o.session) opened on this Mac (no isolation)" + (o.bypassed ? " — its own argv bypasses permissions" : "")
                 + (o.pathSource.map { "; PATH from the \($0)" } ?? ""))
            metrics?.record(run: metricsRun, action: "mac session open", sandbox: MacPlace.name, image: "", startedAt: Date(), durationMs: 0,
                            detail: ["session": o.session, "bypassed": o.bypassed ? "yes" : "no"])
            macSessionRowOpened(o.session, argv: r.argv)
        }
        await watchStatus(MacPlace.name, session: o.session)
        if o.created { macScheduleLearn(o.session); if let p = mac.records().sessions[o.session]?.pid { keeperSeenPid[o.session] = p } }
        // 795 (D-F7): its Claude Code agents are reached by inbox in it.
        let inboxNotes = o.created ? await holdClaudeInboxes(session: o.session) : []
        var s = SessionOpened(name: MacPlace.name, session: o.session, created: o.created)
        s.bypassed = o.bypassed ? true : nil
        s.pid = o.pid
        s.handoff = mac.records().sessions[o.session]?.handoff
        if handoffWanted, handoff == nil, !Self.terminalHandoffOn() { s.notice = [s.notice, "the terminal's handoff is off (mac.terminal_handoff)"].compactMap { $0 }.joined(separator: "\n") }
        if o.created, !handoffNotes.isEmpty { s.notice = ([s.notice].compactMap { $0 } + handoffNotes).joined(separator: "\n") }
        if !inboxNotes.isEmpty { s.notice = ([s.notice].compactMap { $0 } + inboxNotes).joined(separator: "\n") }
        if o.created, let p = preTrusted { s.notice = [s.notice, p].compactMap { $0 }.joined(separator: "\n") }
        if o.created, given.keep == true { s.kept = true; await recordKeep(o.session, by: who); syncLoginItemForKeepers() }
        if o.created { await markHold(o.session, given.hold) }
        return s
    }

    /// 861: the handoff an unfenced restart starts with: the one given (checked, its file rewritten), else the session's own
    /// file (checked again); gone or refused: none, said in a note. The setting off: none.
    func macReopenHandoff(_ s: String, rec: MacSessionRecord, given: TerminalHandoff?, notes: inout [String]) -> TerminalHandoff? {
        guard Self.terminalHandoffOn() else {
            if given != nil || rec.handoff != nil { notes.append("the terminal's handoff is off (mac.terminal_handoff) — it runs without it") }
            return nil
        }
        if let g = given {
            let folder = mac.folder
            let t = Self.takeHandoff(g) { try TerminalHandoffFile.write($0, sessionsFolder: folder, session: s) }
            if let w = t.note { notes.append(w) }
            return t.handoff
        }
        guard let ref = rec.handoff else { return nil }
        if let h = TerminalHandoffFile.read(sessionsFolder: mac.folder, session: s) { return h }
        notes.append("its handoff from \(ref.label) could not be read back — it runs without it (attach it from that app's terminal to connect it again)")
        return nil
    }

    /// 861: an attach from a terminal that hands off: the session's handoff file rewritten to that terminal's (so its
    /// program reaches the app it was last attached from) — unfenced sessions with a handoff only, the setting on. The
    /// app was told which program it is by the CLI's `connect` before this attach. 915: only a session whose RUNNING
    /// program started with a handoff — one that started without stays so, whatever an attach carries.
    func macAttachHandoff(_ s: String, given: TerminalHandoff?) async {
        guard let given, Self.terminalHandoffOn(), let rec = mac.records().sessions[s], rec.fence == nil, rec.startedWithHandoff,
              let h = try? given.validated() else { return }
        do {
            try TerminalHandoffFile.write(h, sessionsFolder: mac.folder, session: s)
            await mac.updateRecord(s) { $0.handoff = MacHandoffRef(h) }
            note(MacPlace.name, "session \(s) on this Mac attached from \(h.label): its handoff now points there")
        } catch {
            note(MacPlace.name, "session \(s): its handoff file could not be written (\(error.localizedDescription))")
        }
    }

    /// 828: a NEW open is hold's exactly when `doz hold` asked (a record of the same name before it never lends its mark;
    /// a restart keeps the record's — `MacSessions.open`).
    func markHold(_ s: String, _ hold: MacHeld?) async {
        await mac.updateRecord(s) { $0.hold = hold }
    }

    /// 790a: `--keep` with `-e`.
    public static let keepWithEnvironmentRefusal = HostError(.invalid, "a kept session restarts without -e values (they are never stored) — put them in the program's own config, or run it without --keep")

    /// 861: a terminal's handoff checked whole and its file written — or, refused or not written, none and a note: a
    /// handoff never fails a start or a restart, and nothing of one half-taken (its variables, its file) is ever applied.
    nonisolated static func takeHandoff(_ given: TerminalHandoff, write: (TerminalHandoff) throws -> Void) -> (handoff: TerminalHandoff?, note: String?) {
        let h: TerminalHandoff
        do { h = try given.validated() } catch {
            return (nil, "not connected to \(TerminalHandoff.hasControl(given.label) ? "its app" : given.label): \(HostError.from(error).message) — it runs without it")
        }
        do { try write(h) } catch {
            return (nil, "not connected to \(h.label): its handoff file could not be written (\(HostError.from(error).message)) — it runs without it")
        }
        return (h, nil)
    }

    /// 861: `mac.terminal_handoff` (on by default).
    nonisolated static func terminalHandoffOn() -> Bool { DozableSettings.load().string(SettingKey.macTerminalHandoff) != "off" }

    /// 861: an UNFENCED session's argv with a terminal's handoff: its `--model` (Claude Code without one of its own) and its
    /// prompt in the ONE `--append-system-prompt`, after the facts when `mac.agent_prompt` gives them. Whether the prompt
    /// went in (the handoff's injected mark is set only then). No handoff: `macPromptArgv`.
    static func macHandoffArgv(_ argv: [String]?, workdir: String?, handoff: TerminalHandoff?) -> (argv: [String]?, injected: Bool) {
        guard let h = handoff, let given = argv, !given.isEmpty else { return (macPromptArgv(argv, workdir: workdir), false) }
        let a = h.addModel(given)
        guard let p = h.prompt, !p.isEmpty else { return (macPromptArgv(a, workdir: workdir), false) }
        let facts = MacAgentPrompt.applies(argv: a, fenced: false, setting: DozableSettings.load().string(SettingKey.macAgentPrompt) ?? "fenced")
            ? MacAgentPrompt.facts(fence: nil, agent: nil, workdir: workdir ?? NSHomeDirectory()) : nil
        let out = MacAgentPrompt.argv(a, facts: facts, hostPrompt: p)
        return (out.argv, out.injected)
    }

    /// 683: an UNFENCED Claude Code session's facts, only with `mac.agent_prompt = always` (nil argv: unchanged).
    static func macPromptArgv(_ argv: [String]?, workdir: String?) -> [String]? {
        guard let a = argv, MacAgentPrompt.applies(argv: a, fenced: false, setting: DozableSettings.load().string(SettingKey.macAgentPrompt) ?? "fenced") else { return argv }
        return MacAgentPrompt.argv(a, facts: MacAgentPrompt.facts(fence: nil, agent: nil, workdir: workdir ?? NSHomeDirectory()))
    }

    /// 818: the not-running state of session `s` as the attached panel computes it (`NotRunning.state`).
    /// 819 (the peer, from the owner's terminal): who holds a conversation, in words a person can find it by — its
    /// command, its terminal and its folder: "claude -r — process 92196, on ttys042, in ~/Developer/x".
    nonisolated static func processWords(_ pid: Int) -> String {
        guard let f = ProcessLook.facts(pid) else { return "process \(pid)" }
        var parts = ["process \(pid)"]
        if let t = f.ttyName { parts.append("on \(t)") }
        if let c = f.cwd { parts.append("in \(DisplayPath.tilde(c))") }
        // The program's name and its first argument when that is short and not an option's value ("claude -r", "claude").
        let name = f.argv.first.map { ($0 as NSString).lastPathComponent } ?? ""
        let first = f.argv.dropFirst().first.flatMap { $0.count <= 12 && !$0.hasPrefix("--") ? $0 : nil }
        let cmd = ([name] + (first.map { [$0] } ?? [])).filter { !$0.isEmpty }.joined(separator: " ")
        return (cmd.isEmpty ? "" : cmd + " — ") + parts.joined(separator: ", ")
    }

    func macNotRunningState(_ s: String, code: Int32?, endedAt: Date?) -> NotRunning {
        let rec = mac.records().sessions[s]
        // A look, not a watch: the keeper's record as it stands (never "deciding" — which program's exit it handled is a
        // question for a viewer that saw the exit; a fast restart loop kept a look at "deciding" — the peer).
        return NotRunning.state(session: s, record: rec, endedPid: nil, exitCode: code, endedAt: endedAt,
                                endedByYou: macEndedByYou(s, pid: rec?.pid), restartInProgress: macRestartInProgress(s))
    }

    func macLive(_ r: HostRequest) async throws -> SessionLive {
        let s = try macSession(r, "doz sessions screen @mac SESSION")
        if let l = await mac.liveScreen(s) {
            var out = SessionLive(sandbox: MacPlace.name, session: s, live: true, text: l.text, cols: l.cols, rows: l.rows,
                                  cursorX: l.cursorX, cursorY: l.cursorY, screen: l.screen)
            out.status = statuses[MacPlace.name]?[s]
            // 816 (791.B14): a Claude Code prompt box — a draft or Claude's suggestion, told apart by the cells.
            if let rec = mac.records().sessions[s], MacPlace.isClaude(rec.argv) {
                out.input = ClaudeScreenSignals.read(l.text, grid: await claudePromptGrid(MacPlace.name, s, text: l.text)).input
            }
            return out
        }
        let state = await mac.state(s)
        // 685 M1: its program ended — the last screen it left (read where it lies; a look writes nothing).
        if case .ended(let code) = state {
            guard let last = mac.endedScreen(s) else {
                throw HostError(.notFound, "the session \(s) on this Mac has ended (exit \(code.map(String.init) ?? "?")) — no last screen "
                                + "(it was started by an older doz) — doz sessions restart @mac \(s) starts it again")
            }
            var out = SessionLive(sandbox: MacPlace.name, session: s, live: false, text: last.text, cols: last.info.cols, rows: last.info.rows,
                                  cursorX: nil, cursorY: nil, screen: last.info.screen)
            out.savedAt = last.info.savedAt
            out.reason = "ended"
            out.exitCode = code
            out.status = statuses[MacPlace.name]?[s]
            out.notRunning = macNotRunningState(s, code: code, endedAt: last.info.savedAt)
            return out
        }
        // Its holder is gone (not ended): the screen saved last, said so.
        if state == .stale || state == .noSession, let saved = mac.savedScreen(s) {
            var out = SessionLive(sandbox: MacPlace.name, session: s, live: false, text: saved.text, cols: saved.info.cols, rows: saved.info.rows,
                                  cursorX: nil, cursorY: nil, screen: saved.info.screen)
            out.savedAt = saved.info.savedAt
            out.reason = "gone"
            out.status = statuses[MacPlace.name]?[s]
            out.notRunning = macNotRunningState(s, code: nil, endedAt: saved.info.savedAt)
            return out
        }
        throw await macNotRunning(s)
    }

    /// The periodic capture's part for this Mac (`daemon.screen_capture_minutes`).
    func captureMacScreens(reason: String = "periodic") async {
        let r = await mac.captureScreens(changedOnly: true, reason: reason)
        if !r.captured.isEmpty || !r.failed.isEmpty {
            HostLog.line("\(MacPlace.name): \(reason) screen capture — saved \(r.captured.joined(separator: ", "))"
                         + (r.failed.isEmpty ? "" : "; failed \(r.failed.joined(separator: ", "))") + String(format: " (%.0f ms)", r.milliseconds))
        }
    }

    /// 751: a guarded `doz daemon stop` (`TestSafety.endsHeldSessionsAtStop`) ends every session on this Mac THIS store
    /// holds — by its record and the pid its own holder names in this store's socket folder (`MacSessions.end`), never a
    /// process found by name — so its holder exits too. Answers how many were ended. Outside a test nothing calls it.
    public func macEndHeldAtTestStop() async -> Int {
        guard !readOnly, TestSafety.endsHeldSessionsAtStop(store: store.root) else { return 0 }
        var ended = 0
        for row in await mac.rows() where !row.ended && row.gone != true {
            if let how = try? await mac.end(row.name), how != .notRunning, how != .stuck { ended += 1 }
        }
        return ended
    }

    /// A host stop: the sessions on this Mac keep running (their screens saved once more) — how many.
    public func macSessionsAtExit() async -> Int {
        guard !readOnly else { return 0 }
        await captureMacScreens(reason: "daemon stop")
        return (await mac.rows()).filter { !$0.ended }.count
    }

    /// Why session `s` cannot be read or typed into now.
    func macNotRunning(_ s: String) async -> HostError {
        switch await mac.state(s) {
        case .ended(let code):
            return HostError(.notFound, "the session \(s) on this Mac has ended (exit \(code.map(String.init) ?? "?")) — doz sessions restart @mac \(s) starts it again")
        case .info:
            return HostError(.failed, "the session \(s) on this Mac did not answer in time")
        case .stale, .noSession:
            if mac.records().sessions[s] != nil {
                return HostError(.notFound, "the session \(s) on this Mac is gone (the Mac restarted, or its holder was killed) — doz sessions restart @mac \(s) starts it again")
            }
            return HostError(.notFound, "no session \(s) on this Mac (doz sessions @mac lists them)")
        }
    }

    func macSend(_ r: HostRequest) async throws -> SessionSent {
        let s = try macSession(r, "doz sessions send @mac SESSION …")
        guard let bytes = r.input, !bytes.isEmpty else { throw HostError(.invalid, "nothing to send — --text, --keys or --enter") }
        guard bytes.count <= SessionInput.maximumBytes else {
            throw HostError(.invalid, "at most \(SessionInput.maximumBytes / 1024) KiB in one send (this is \(bytes.count) bytes)")
        }
        let t0 = ContinuousClock.now
        let receipt: SessionInput.Receipt
        // FEEDS: one typist at a time per session — a critical notice's look-and-type holds the same gate.
        let key = MacPlace.name + "/" + s
        await feedSessions.gate.lock(key)
        defer { feedSessions.gate.unlock(key) }
        do { receipt = try await DeckholdSocket.send(path: mac.socket(s), pieces: Self.sendPieces(r, bytes)) } catch { throw HostError.from(error) }
        switch receipt {
        case .delivered:
            return SessionSent(sandbox: MacPlace.name, session: s, bytes: bytes.count, woke: false, milliseconds: ms(since: t0))
        case .noSession, .ended:
            throw await macNotRunning(s)
        }
    }

    /// `cancelPending` (818): the `session-end` HostOp itself (`doz sessions end`, the attached panel's `e`) — a kept session
    /// whose program is not running but whose restart is pending is marked ended by you and kept, not forgotten. The
    /// daemon's own callers (a worker's end and `--rm`, a manager's stop, a workspace's lifecycle) keep the behaviour before.
    func macEnd(_ r: HostRequest, cancelPending: Bool = false) async throws -> SessionEnded {
        guard !readOnly else { throw HostError(.unavailable, "session-end needs the daemon") }
        let s = try macSession(r, "doz sessions end @mac SESSION")
        if cancelPending { macEndRequested.insert(s) }
        defer { if cancelPending { macEndRequested.remove(s) } }
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        // The dashboard ends a running session only: one that is not running is never forgotten from here (forgetting is
        // this Mac's own browser's Remove — `session-forget`).
        if r.onlyRunning == true {
            guard case .info = await mac.state(s) else {
                throw HostError(.invalid, "session \(s) on this Mac is not running — removing it is Remove in this Mac's own browser, or doz sessions @mac --forget \(s)")
            }
        }
        let fence = mac.records().sessions[s]?.fence
        // A stopped fenced session: continued first, so its program can hang up like any other.
        if let f = fence, f.stoppedForGit != nil {
            MacFenceStop.resume(sentinel: f.sentinel, anti: f.antiSentinel, program: mac.records().sessions[s]?.pid.map { pid_t($0) }, also: f.stoppedPids ?? [])
        }
        // 685 M1: the conversation it holds, recorded before it ends (a restart later resumes it).
        await macLearnClaudeID(s)
        // 790a: your end is never a death — a kept session is not restarted until you start it (marked BEFORE it ends, so
        // neither the watcher nor the backstop can take its exit for one).
        let kept = mac.records().sessions[s]?.keep
        let running: Bool
        if case .info = await mac.state(s) { running = true } else { running = false }
        if kept != nil, running {
            let at = Date()
            await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.endedByYou($0, now: at) } }
            keeperPending.remove(s)
            syncLoginItemForKeepers()
        }
        // 818: a kept session whose program is not running but whose restart is pending (due, under way, or waiting): your
        // end cancels it — "ended by you", its record kept (never forgotten from here while something was pending).
        if cancelPending, let k = kept, !running, k.endedByYou == nil, k.stoppedAt == nil, k.exitedCleanly == nil, k.suspendedAt == nil {
            let at = Date()
            await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.endedByYou($0, now: at) } }
            keeperPending.remove(s)
            syncLoginItemForKeepers()
            note(MacPlace.name, "session \(s) on this Mac: its kept restart was cancelled (ended by you)")
            var out = SessionEnded(name: MacPlace.name, session: s, how: "not-running")
            out.notice = "its restart is cancelled: it stays kept, and is not restarted until you start it — \(CommandName.current) sessions restart @mac \(s) starts it again"
            return out
        }
        if kept == nil, running, let pid = mac.records().sessions[s]?.pid { macEndedByYouPids[s] = pid }
        let how = try await mac.end(s)
        // Whatever of the fence outlived its program (a detached child) ends with it: nothing would watch it any more.
        // Its proxy ends too (its holder, gone, closed its copy of the socket; this host closes its own).
        if let f = fence {
            for p in MacFenceStop.members(sentinel: f.sentinel, anti: f.antiSentinel, program: nil).pids { kill(p, SIGKILL) }
            dropFenceProxy(s)
            macDenials.unwatch(session: s)
        }
        // 683: a private agent folder's conversations go back to the person's own (and the archive) — before anything
        // of the session folder is forgotten.
        let carried = how == .stuck ? nil : await macCarryBack(s)
        switch how {
        case .notRunning:
            // Not running: an ended or gone one is forgotten (its record and exit) — nothing else to end.
            var known = mac.records().sessions[s] != nil
            if !known, case .ended = await mac.state(s) { known = true }
            guard known else { throw HostError(.notFound, "no session \(s) on this Mac (doz sessions @mac)") }
            await macForget(s, fence: fence)
        case .stuck:
            throw HostError(.failed, "session \(s) on this Mac did not end, even after SIGKILL — a program stuck in the kernel")
        default:
            dropFenceWatch(s)
            note(MacPlace.name, "session \(s) on this Mac ended (\(how.rawValue))" + (carried.map { " — " + $0 } ?? ""))
            macSessionRowEnded(s)
        }
        var out = SessionEnded(name: MacPlace.name, session: s, how: how.rawValue)
        out.notice = carried
        if kept != nil, how != .notRunning, workspaces.membership()["mac:" + s] == nil {
            let k = "it stays kept, and is not restarted until you start it: doz sessions restart @mac \(s) starts it again; doz sessions unkeep @mac \(s) stops keeping it"
            out.notice = carried.map { $0 + "; " + k } ?? k
        }
        return out
    }

    /// Forget a session that does not run: its watch, its denials, its record and files, its secrets. The caller holds the
    /// session gate and has carried its conversations back.
    func macForget(_ s: String, fence: MacFenceRecord?) async {
        // 791n: a moved agent's carried environment (a keychain item) and its token folder go with its record.
        if let rec = mac.records().sessions[s] {
            if rec.carriedEnvironment != nil { CarriedEnvironment.remove(services.keychain, store: store.root, session: s) }
            if rec.agent != nil, rec.fence == nil { try? FileManager.default.removeItem(atPath: workerTokenFolder(s)) }
        }
        dropFenceWatch(s)
        macDenials.forget(session: s)
        await mac.forget(s)
        // 692: its secrets go with its record — their values from memory, their keychain items deleted.
        if let gone = fence?.secrets { dropFenceSecretMemory(s, gone) }
        sweepLaunchSecrets()
    }

    /// `session-forget`: the named sessions, or every ended or gone one (`forgetEnded`), forgotten — each carried back first
    /// (idempotent), under the session gate. Kept, with why: a running session, a workspace's (its workspace forgets it), one
    /// whose carry-back was refused or skipped a file. `dryRun`: what would be, nothing changed (in-process with no daemon).
    func macForgetSessions(_ r: HostRequest) async throws -> SessionsForgotten {
        let dry = r.dryRun == true
        if !dry && readOnly { throw HostError(.unavailable, "session-forget needs the daemon (--dry-run looks without one)") }
        var named = (r.sessions ?? []) + (r.session.map { [$0] } ?? [])
        for s in named { try MacPlace.validateSessionName(s) }
        if !dry { await sessionGate.lock(MacPlace.name) }
        defer { if !dry { sessionGate.unlock(MacPlace.name) } }
        let rows = await macRows()
        if r.forgetEnded == true { named = Array(Set(named + rows.filter(\.ended).map(\.name))).sorted() }
        var out = SessionsForgotten(forgotten: [], kept: [], dryRun: dry ? true : nil)
        var notices: [String] = []
        let member = workspaces.membership()
        for s in named {
            guard let row = rows.first(where: { $0.name == s }) else {
                out.kept.append(.init(name: s, why: "no such session on this Mac (doz sessions @mac)"))
                continue
            }
            if !row.ended {
                out.kept.append(.init(name: s, why: "it is running — doz sessions end @mac \(s) ends it first"))
                continue
            }
            if let w = member["mac:" + s] ?? row.workspace {
                // The one exception: discarding a finished workspace's session (no run open) — it starts fresh on wake.
                let finished = (try? workspaceRecord(w)).map { $0.flags.finishedAt != nil && $0.openRun == nil } ?? false
                if !(r.discardTranscripts == true && finished) {
                    out.kept.append(.init(name: s, why: r.discardTranscripts == true
                        ? "in workspace \(w), whose run is open — doz workspace finish \(w) first (its archive keeps the conversations)"
                        : "in workspace \(w): doz workspace release \(w) \(s), or the workspace's own end, forgets it"))
                    continue
                }
            }
            let fence = mac.records().sessions[s]?.fence
            if dry { out.forgotten.append(s); continue }
            // A fenced session's conversations go back to the person (and the archive) first — never forgotten with them.
            if fence?.agentConfig == MacAgentConfig.privateMode {
                let o = await macCarryBackOutcome(s)
                if let m = o.message { notices.append("\(s): \(m)") }
                if let refused = o.outcome?.refused {
                    out.kept.append(.init(name: s, why: "its conversations could not be carried back (\(refused)) — kept so nothing is lost"))
                    continue
                }
                // A conversation that could not be carried (a link, too large, another folder's lines) keeps the session;
                // what is never carried by design (a folder, a file that is no conversation) does not.
                let lost = (o.outcome?.skipped ?? []).filter { MacTranscripts.isTranscriptName(String($0.prefix { $0 != " " })) }
                if !lost.isEmpty {
                    out.kept.append(.init(name: s, why: "a conversation of it was not carried back (\(lost.prefix(3).joined(separator: "; "))) — kept so nothing is lost"))
                    continue
                }
            }
            if r.discardTranscripts == true {
                let d = macDiscardTranscripts(s, workspace: member["mac:" + s] ?? row.workspace)
                if let why = d.refused { out.kept.append(.init(name: s, why: why)); continue }
                notices += d.notes
                if let w = member["mac:" + s] ?? row.workspace {
                    try? workspaces.append(w, WorkspaceLogEntry(action: "transcripts-discarded", agent: s, place: "mac:" + s, removed: d.removed, run: d.run))
                    notices.append("\(s): its record is forgotten — it starts fresh on wake")
                }
            }
            await macForget(s, fence: fence)
            out.forgotten.append(s)
        }
        if !out.forgotten.isEmpty && !dry { HostLog.line("\(MacPlace.name): forgot \(out.forgotten.count) ended session(s): \(out.forgotten.joined(separator: ", "))") }
        out.notices = notices.isEmpty ? nil : notices
        return out
    }

    /// A session's conversations discarded where a closed run's verified archive holds them (`TranscriptDiscard`). Refused
    /// (nothing removed) when no such archive names its files.
    func macDiscardTranscripts(_ s: String, workspace: String?) -> (removed: Int, notes: [String], run: String?, refused: String?) {
        var files: [RunArchive.File] = []
        var run: String?
        let recs = workspace.flatMap { try? workspaceRecord($0) }.map { [$0] } ?? workspaces.records()
        for rec in recs {
            for r in rec.runs.reversed() where !r.isOpen {
                guard let a = r.archive else { continue }
                let v = RunArchive.verify(root: storeRoot + "/" + a)
                guard v.ok, let m = v.manifest else { continue }
                let mine = m.files.filter { $0.session == s && $0.sourceSHA256 != nil }
                if !mine.isEmpty { files += mine; run = run ?? r.id }
            }
        }
        guard !files.isEmpty else {
            return (0, [], nil, "no closed run's verified archive holds its conversations — finish its workspace first, or forget it without --discard-transcripts")
        }
        var r = HostRequest(.sessionTranscripts, name: MacPlace.name)
        r.session = s
        let own = (try? macTranscriptsList(r))?.conversations ?? []
        let kept = (MacFencePaths.resolve(mac.folder.path) ?? mac.folder.path) + "/transcripts/" + s
        var removed = 0
        var notes: [String] = []
        var seen = Set<String>()
        for t in TranscriptDiscard.targets(session: s, archived: files, keptRoot: kept, own: own) where seen.insert(t.path).inserted {
            switch TranscriptDiscard.remove(t.path, sha256: t.sha256) {
            case .removed: removed += 1
            case .kept(let why): notes.append("\(s): \((t.path as NSString).lastPathComponent) kept — \(why)")
            }
        }
        notes.insert("\(s): \(removed) conversation file\(removed == 1 ? "" : "s") discarded (run \(run ?? "?")'s archive keeps \(removed == 1 ? "it" : "them"))", at: 0)
        return (removed, notes, run, nil)
    }

    func macRestart(_ r: HostRequest) async throws -> SessionRestarted {
        guard !readOnly else { throw HostError(.unavailable, "session-restart needs the daemon") }
        let s = try macSession(r, "doz sessions restart @mac SESSION")
        guard let rec = mac.records().sessions[s] else {
            throw HostError(.notFound, "session \(s) on this Mac was not opened by doz, so its program is not known — doz sessions end @mac \(s), then doz run @mac --session \(s) -- CMD")
        }
        if let f = rec.fence, let why = f.stoppedForGit {
            throw HostError(.invalid, "session \(s) on this Mac is stopped for a git config change (\(why)) — doz sessions resume @mac \(s) first")
        }
        let located = MacDeckhold.locate()
        guard let holder = located.url else {
            throw HostError(.unavailable, "sessions on this Mac need deckhold-mac beside doz — \(located.why ?? "it is not there")")
        }
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        // 928: `doz hold NAME --restart-built-in` — every check before anything ends; nothing to add: not restarted.
        let who = acting(r)
        var builtIn: MacBuiltInUpgrade?
        if r.builtIn == true {
            switch try macBuiltInUpgrade(s, rec: mac.records().sessions[s] ?? rec, who: who) {
            case .unchanged(let line):
                var same = SessionRestarted(name: MacPlace.name, session: s, ended: "not-restarted", resumed: false,
                                            command: rec.argv.joined(separator: " "), notice: line)
                same.unchanged = true
                return same
            case .upgrade(let u):
                builtIn = u
            }
        }
        var size = TermSize(cols: r.cols ?? 0, rows: r.rows ?? 0)
        if case .info(let line) = await mac.state(s), let was = SessionInfo.parseList(line).first?.size, r.cols == nil { size = was }
        // 685 M1: the conversation its Claude Code holds NOW — read before its program ends (and recorded).
        let held = await macLearnClaudeID(s)
        // 791m: a chosen conversation (`--conversation ID`, one find-conversation listed) and, for a moved folder, its new
        // folder (`--folder DIR`) — both checked before anything ends.
        let chosen = try macChosenConversation(s, rec, r)
        let ownPid: Int?
        if case .info(let line) = await mac.state(s) { ownPid = SessionInfo.parseList(line).first?.pid } else { ownPid = nil }
        // 791m (M5): what the restart needs is checked BEFORE anything ends — its folder, and the conversation it would
        // resume. Either gone: refused, the agent left running, and said in this Mac's Needs you.
        if chosen?.folder == nil, let why = macRestartRefusal(s, rec, held: held, fresh: r.fresh == true) {
            await keeperNeedsYou(s, kind: "health.conversation-gone", title: "\(keptName(s)): its folder or conversation is gone", text: why)
            throw HostError(.invalid, why)
        }
        // 791m (M6): never into a conversation another live process holds — two Claudes would write one conversation.
        if r.fresh != true, let why = macHeldElsewhere(s, rec, id: chosen?.id ?? held ?? rec.claudeSessionID, ownPid: ownPid) {
            throw HostError(.conflict, why)
        }
        var notes: [String] = []
        var reopenRec = rec
        if let c = chosen, let f = c.folder {
            // The folder moved: the record follows it, and Claude finds the conversation under the new folder's name.
            if let copied = try macCarryConversation(c.id, from: rec.workdir, to: f, rec: rec) { notes.append(copied) }
            await mac.updateRecord(s) { $0.workdir = f }
            reopenRec.workdir = f
            notes.append("its folder is now \(DisplayPath.tilde(f))")
        }
        // 928 (rule 3): a kept session upgraded by YOU stays kept — its keep saved again for the new command BEFORE it ends;
        // by anyone else the keep is compared after the reopen (and cleared): its old command is what it was kept for.
        if let u = builtIn, let k = mac.records().sessions[s]?.keep, k.workspace == nil {
            if ActingFor.builtInKeepsKeep(who) {
                var upgraded = mac.records().sessions[s] ?? rec
                upgraded.argv = u.argv
                let cmd = consentFacts(upgraded).command
                await mac.updateRecord(s) { $0.keep?.keptCommand = cmd }
            } else if k.keptCommand == nil, let now = mac.records().sessions[s] {
                let cmd = consentFacts(now).command
                await mac.updateRecord(s) { $0.keep?.keptCommand = cmd }
            }
        }
        // 942: a holder older than the running doz — the restart brings it up to date (said in the answer).
        let wasBehind = await mac.rows(only: s, detail: false).first?.holder?.behind == true
        // #673: a terminal attached to it stays attached — its relay sees this restart and attaches to the new program.
        macRestarting.insert(s)
        defer { macRestarting.remove(s) }
        let how = try await mac.end(s)
        if how == .stuck { throw HostError(.failed, "session \(s) on this Mac did not end, even after SIGKILL") }
        var again = mac.records().sessions[s] ?? reopenRec
        if let u = builtIn { again.argv = u.argv }          // 928: `mac.open` saves it as the record's command
        var out: SessionRestarted
        do {
            out = try await macReopen(s, rec: again, holder: holder, fresh: r.fresh == true, size: size,
                                      knownID: chosen?.id ?? held, ended: how.rawValue, request: r)
        } catch {
            if let u = builtIn, mac.records().sessions[s]?.argv == u.argv { await macBuiltInRecorded(s, u, who: who) }
            throw error
        }
        if let u = builtIn { out.notice = ([await macBuiltInRecorded(s, u, who: who)] + (out.notice.map { [$0] } ?? [])).joined(separator: "; ") }
        if !notes.isEmpty { out.notice = (notes + (out.notice.map { [$0] } ?? [])).joined(separator: "; ") }
        if wasBehind { out.holderVersion = version }
        return out
    }

    /// 928: what `macBuiltInUpgrade` decided.
    enum MacBuiltInCheck {
        case unchanged(String)
        case upgrade(MacBuiltInUpgrade)
    }

    /// 928: a held session's command with the built-in's own flags (`VendorAgent.builtInUpgrade`), for whom, and in words.
    struct MacBuiltInUpgrade {
        var argv: [String]
        var added: [VendorBuiltInChange]
        /// The built-in's hold name (`agy`).
        var hold: String
    }

    /// 928: `session-restart` with `builtIn` — checked before anything ends: a session `doz hold` made, running a program with
    /// an adapter whose built-in adds something its command can take, and rule 2's ceiling for a bypass
    /// (`ActingFor.builtInRefusal`). Throws the refusal.
    func macBuiltInUpgrade(_ s: String, rec: MacSessionRecord, who: Acting) throws -> MacBuiltInCheck {
        guard rec.hold != nil else {
            throw HostError(.invalid, "session \(s) on this Mac is not one doz hold made — the built-in's own flags are only for doz hold's own sessions")
        }
        guard let adapter = VendorAgents.adapter(argv: rec.argv) else {
            throw HostError(.invalid, "session \(s) runs \(rec.argv.joined(separator: " ")), not a program doz hold knows — doz unhold ends it, and doz hold NAME starts the built-in afresh")
        }
        let hold = adapter.holdNames[0]
        switch adapter.builtInUpgrade(rec.argv) {
        case .same:
            return .unchanged("session \(s) already runs with doz hold \(hold)'s own flags — nothing restarted")
        case .cannot(let why):
            throw HostError(.invalid, "session \(s) can't take doz hold \(hold)'s own flags: \(why) — not restarted (doz unhold \(hold), then doz hold \(hold), starts the built-in afresh)")
        case .argv(let new, let added):
            if let why = ActingFor.builtInRefusal(who, agent: keptName(s), fenced: rec.fence != nil, agentsActAsYou: agentsActAsYou) {
                throw HostError(.notPermitted, why)
            }
            return .upgrade(MacBuiltInUpgrade(argv: new, added: added, hold: hold))
        }
    }

    /// 928: after the restart with the built-in's own flags — the mark says the built-in decided its command, the log says
    /// it, an agent's act is in Done for you, and a keep made for its old command by anyone but you is cleared (said in
    /// Needs you). The line for the person.
    @discardableResult
    func macBuiltInRecorded(_ s: String, _ u: MacBuiltInUpgrade, who: Acting) async -> String {
        await mac.updateRecord(s) { $0.hold = MacHeld(source: "the built-in \(u.hold)") }
        let words = u.added.map(\.now).joined(separator: ", ")
        let line = "now runs \(u.argv.joined(separator: " ")) — \(words)"
        note(MacPlace.name, "session \(s) on this Mac restarted with doz hold \(u.hold)'s own flags, for \(who.words): \(line)")
        if who.isAgent {
            let noFence = mac.records().sessions[s]?.fence == nil
            var e = DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                    act: "restarted \(s) with doz hold \(u.hold)'s own flags (\(words))", subject: "@mac/" + s)
            e.highImpact = noFence ? true : nil
            DoneForYou.append(store, e)
        }
        if !ActingFor.builtInKeepsKeep(who) { _ = await keepVoidedIfRaised(s) }
        return line
    }

    /// 791m: `--conversation ID` (and `--folder DIR`) of a restart, checked: a Claude Code agent, an id, a folder that is there
    /// and the conversation found in its folder (or, with a new folder, in its old one). nil: none chosen.
    func macChosenConversation(_ s: String, _ rec: MacSessionRecord, _ r: HostRequest) throws -> (id: String, folder: String?)? {
        guard let given = r.conversation else {
            if r.folder != nil { throw HostError(.invalid, "--folder goes with --conversation ID: which conversation does it resume there? (\(CommandName.current) sessions find-conversation @mac \(s))") }
            return nil
        }
        // 853: the program's adapter takes (or refuses) the id; Claude Code's checks below are its own.
        guard let adapter = VendorAgents.adapter(argv: rec.argv), adapter is ClaudeCodeAgent || adapter.resumesChosen else {
            throw HostError(.invalid, "\(s) does not run Claude Code: --conversation is a Claude conversation's id")
        }
        guard r.fresh != true else { throw HostError(.invalid, "--conversation and --fresh contradict each other") }
        let id = try adapter.checkChosenConversation(given, folder: r.folder, session: s)
        guard adapter is ClaudeCodeAgent else { return (id, nil) }
        let projects = macClaudeFolders(rec).projects
        var folder: String?
        if let f = r.folder {
            guard f.hasPrefix("/") else { throw HostError(.invalid, "--folder takes an absolute path") }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: f, isDirectory: &isDir), isDir.boolValue else {
                throw HostError(.invalid, "\(DisplayPath.tilde(f)) is not a folder")
            }
            guard rec.fence == nil else {
                throw HostError(.invalid, "a Fenced agent's folder is part of its fence: start it again in its new folder with \(CommandName.current) run @mac")
            }
            folder = URL(fileURLWithPath: f).resolvingSymlinksInPath().standardizedFileURL.path
        }
        let found = [folder, rec.workdir].compactMap { $0 }.contains { MacPlace.claudeTranscriptExists(id: id, workdir: $0, projects: projects) }
        guard found else {
            throw HostError(.notFound, "no conversation \(id) in \(DisplayPath.tilde(folder ?? rec.workdir))'s conversations — \(CommandName.current) sessions find-conversation @mac \(s) lists them")
        }
        return (id, folder)
    }

    /// 791m: a conversation kept under an agent's OLD folder, copied (never moved, never over a file) to where Claude keeps
    /// its NEW folder's — Claude resumes a conversation only from the folder it belongs to. The copy is a regular file of
    /// this user's read with no link in its path, written exclusively 0600. nil: nothing to copy (it is there already).
    func macCarryConversation(_ id: String, from old: String, to new: String, rec: MacSessionRecord) throws -> String? {
        let projects = MacFencePaths.resolve(macClaudeFolders(rec).projects) ?? macClaudeFolders(rec).projects
        if MacPlace.claudeTranscriptExists(id: id, workdir: new, projects: projects) { return nil }
        guard let src = MacPlace.folderForms(old).map({ projects + "/" + MacPlace.claudeProjectFolderName($0) + "/" + id + ".jsonl" })
            .first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw HostError(.notFound, "its conversation \(id) is not under its old folder's conversations")
        }
        let data: Data
        do { data = try MacFenceHostFS.readRegular(src, maximum: 256 << 20) } catch {
            throw HostError(.failed, "its conversation could not be read from its old folder's: \(error)")
        }
        let dir = projects + "/" + MacPlace.claudeProjectFolderName(MacPlace.folderForms(new).last ?? new)
        if mkdir(dir, 0o700) != 0, errno != EEXIST { throw HostError(.failed, "cannot make Claude's folder for \(DisplayPath.tilde(new)): \(String(cString: strerror(errno)))") }
        let fd = Darwin.open(dir + "/" + id + ".jsonl", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw HostError(.failed, "cannot write its conversation for its new folder: \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        let ok = data.withUnsafeBytes { b -> Bool in
            var off = 0
            while off < b.count { let n = write(fd, b.baseAddress! + off, b.count - off); if n <= 0 { return false }; off += n }
            return true
        }
        guard ok else { throw HostError(.failed, "its conversation could not be written for its new folder") }
        return "its conversation was copied for its new folder (its old folder's copy is kept)"
    }

    /// 791m (M6): who else holds conversation `id` now — another live Claude Code process (nil: no one, or no id).
    func macHeldElsewhere(_ s: String, _ rec: MacSessionRecord, id: String?, ownPid: Int?) -> String? {
        guard let id, MacPlace.isClaude(rec.argv) else { return nil }
        let others = (ClaudeConversations.holders(sessions: macClaudeFolders(rec).sessions)[id] ?? []).filter { $0 != ownPid }
        guard let pid = others.first else { return nil }
        let owner = mac.records().sessions.first { $0.key != s && $0.value.pid == pid }.map { "session \($0.key) on this Mac" } ?? Self.processWords(pid)
        return "\(s)'s conversation \(id) is open in another Claude (\(owner)): not restarted into it, so two Claudes don't write one conversation — end that one first, or \(CommandName.current) sessions restart @mac \(s) --fresh"
    }

    /// `session-find-conversation`: the conversations of a session's folder (and `folder`), newest first — read-only.
    func macFindConversation(_ r: HostRequest) throws -> ClaudeConversations.Listing {
        var folders: [String] = []
        var rec: MacSessionRecord?
        if let s = r.session {
            try MacPlace.validateSessionName(s)
            guard let x = mac.records().sessions[s] else { throw HostError(.notFound, "no session \(s) on this Mac was opened by doz") }
            guard MacPlace.isClaude(x.argv) else { throw HostError(.invalid, "\(s) does not run Claude Code: it has no Claude conversations") }
            rec = x
            folders.append(x.workdir)
        }
        if let f = r.folder {
            guard f.hasPrefix("/") else { throw HostError(.invalid, "--folder takes an absolute path") }
            if !folders.contains(f) { folders.append(f) }
        }
        guard !folders.isEmpty else { throw HostError(.invalid, "whose conversations? \(CommandName.current) sessions find-conversation @mac SESSION, or --folder DIR") }
        let where_: (projects: String, sessions: String) = rec.map(macClaudeFolders) ?? (MacPlace.claudeProjects(mac.hostEnvironment), MacPlace.claudeSessions(mac.hostEnvironment))
        let list = ClaudeConversations.list(folders: folders, projects: where_.projects, holders: ClaudeConversations.holders(sessions: where_.sessions),
                                            current: rec?.claudeSessionID)
        var out = ClaudeConversations.Listing(session: r.session, folders: folders, candidates: list)
        if let s = r.session {
            out.resume = "\(CommandName.current) sessions restart @mac \(s) --conversation ID" + (r.folder != nil && r.folder != rec?.workdir ? " --folder \(r.folder!)" : "")
        }
        if list.isEmpty { out.notice = "Claude keeps no conversation for " + folders.map { DisplayPath.tilde($0) }.joined(separator: " or ") }
        return out
    }

    /// 791m (M5): why session `s` can't be restarted as it is (nil: it can) — its folder is gone, or the conversation it would
    /// resume is no longer where Claude keeps that folder's conversations (a moved folder, a pruned file). Checked before
    /// anything ends. The fix names `find-conversation`.
    func macRestartRefusal(_ s: String, _ rec: MacSessionRecord, held: String?, fresh: Bool) -> String? {
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: rec.workdir, isDirectory: &isDir) || !isDir.boolValue {
            return "\(s)'s folder \(DisplayPath.tilde(rec.workdir)) is gone (moved or removed): not restarted, it is left as it is — "
                + "\(CommandName.current) sessions find-conversation @mac \(s) lists its conversations; start it again from its new folder"
        }
        // A conversation not yet written (a new session, or one that has said nothing) is normal: the restart starts its id
        // afresh (`MacPlace.restartArgv`) — only a gone FOLDER is refused here.
        _ = (held, fresh)
        return nil
    }

    /// 685 M1: open session `s` again from its record — the restart's second half (the program has ended). Claude Code
    /// resumes ITS conversation (`MacPlace.restartArgv`: the id it held, else the record's learned one, else its argv's;
    /// never `--continue` beside `--session-id`). Then a 2 s window: a program that dies at once is an ERROR that says
    /// "exited at once (exit N)" with its own last lines, and its last screen becomes the session's saved screen; one
    /// that comes up loses the screen of the run before.
    func macReopen(_ s: String, rec: MacSessionRecord, holder: URL, fresh: Bool, size: TermSize, knownID: String?, ended: String,
                   request r: HostRequest, extra: [String: String]? = nil, botSecrets: [LaunchSecret]? = nil,
                   managerStart: Data? = nil, startFolder: String = "manager") async throws -> SessionRestarted {
        var notes: [String] = []
        // 771: a reopen (a restart) of a session in a workspace's place delivers what a new open does — CHAT_URL, and an
        // adopted agent's chat token — with the same precedence (what it is given, and its record's own secrets, win).
        let extraGiven = extra
        let delivered = try adoptedMacDelivery(s, fence: rec.fence?.request, environment: extra, botSecrets: botSecrets, recorded: rec.fence?.secrets)
        var extra = delivered.environment
        let botSecrets = delivered.botSecrets
        // 791n: a moved agent's session gets its chat token again, and its carried environment back (never lost at a restart).
        if rec.fence == nil, let agent = rec.agent {
            extra = agentMacDelivery(s, agent: agent).merging(extra ?? [:]) { _, given in given }
        }
        var carried: [String: String]?
        if let ref = rec.carriedEnvironment {
            guard let c = CarriedEnvironment.read(services.keychain, store: store.root, session: s, fingerprint: ref.fingerprint) else {
                throw HostError(.unavailable, "session \(s)'s environment could not be read back from the login keychain (is it unlocked?) — not started without it")
            }
            carried = c
        }
        // 683: its conversations so far go back to the person's own first (a private agent folder keeps them too).
        if let t = await macCarryBack(s) { notes.append(t) }
        // 683: a fenced session with its own (private) config folder resumes from THAT folder's conversations.
        let folders = macClaudeFolders(rec)
        // 798 (D-F13): a workspace's manager or worker is planned again (its allow-list, Read rules and START this build's);
        // any other session keeps its argv exactly.
        let relaunch = await dozableAgentRelaunch(s, rec: rec)
        let base = relaunch?.argv ?? rec.argv
        // #668 (Bug 3): a No-fence manager or worker gets its chat token file again, as its start gave it.
        // The token note already says it runs without CHAT_TOKEN_FILE: the generic note below leaves it out.
        var saidMissing: Set<String> = []
        if let rl = relaunch, !rl.fenced, extra?[ManagerLaunch.tokenFileVariable] == nil {
            let t = unfencedAgentTokenFile(s)
            if let f = t.file { extra = (extra ?? [:]).merging([ManagerLaunch.tokenFileVariable: f]) { mine, _ in mine } }
            if let n = t.note { notes.append(n); saidMissing.insert(ManagerLaunch.tokenFileVariable) }
        }
        if let rl = relaunch, !rl.fenced, let start = rl.start, let n = rewriteUnfencedStart(s, start) { notes.append(n) }
        // 853: how it continues its conversation is its program's adapter's (Claude Code's as before 853) — the program it
        // restarts (`base`), as `MacPlace.restartArgv` asked.
        let adapter = VendorAgents.adapter(argv: base)
        let context = VendorRestartContext(fresh: fresh, knownID: knownID ?? rec.claudeSessionID,
                                           transcriptExists: { MacPlace.claudeTranscriptExists(id: $0, workdir: rec.workdir, projects: folders.projects) },
                                           hasConversation: { MacPlace.claudeHasConversation(workdir: rec.workdir, projects: folders.projects) },
                                           folderShared: await macFolderShared(s, rec: rec))
        let plan = adapter?.restartArgv(base, context) ?? VendorRestartPlan(argv: base, how: .none)
        let (argv, how) = (plan.argv, plan.how)
        if let n = plan.note { notes.append(n) }
        // claude --continue with no conversation in the folder exits at once — and the session with it: it starts fresh.
        if adapter is ClaudeCodeAgent, !fresh, how == .none {
            notes.append("no earlier conversation in \(DisplayPath.tilde(rec.workdir)) — claude starts a new one")
        }
        // Only the ones this reopen does not give again (a workspace agent's CHAT_URL and CHAT_TOKEN_FILE come back above).
        if extraGiven == nil, carried == nil, let keys = rec.environmentKeys?.filter({ extra?[$0] == nil && !saidMissing.contains($0) }), !keys.isEmpty {
            notes.append("the variables it was opened with (\(keys.joined(separator: ", "))) are not kept — it runs without them")
        }
        // The id the new program holds from its start (a resumed or re-opened id); else it learns its own.
        let carriedID: String?
        switch how {
        case .resume(let id), .sessionID(let id): carriedID = adapter?.learnsConversationID == true ? id : nil
        case .continued, .none: carriedID = nil
        }
        let openSize = TermSize(cols: size.cols > 0 ? size.cols : 80, rows: size.rows > 0 ? size.rows : 24)
        // 818: the keeper's restart, and you asked to end it while it got here: nothing starts.
        if Self.keeperRestarting, macEndRequested.contains(s) { throw KeeperCancelled() }
        let o: MacSessions.Opened
        if let f = rec.fence {
            // The same grants, this build's template, a new tag; the session's folder re-seeded.
            dropFenceWatch(s)
            for p in MacFenceStop.members(sentinel: f.sentinel, anti: f.antiSentinel, program: nil).pids { kill(p, SIGKILL) }
            if r.terminalHandoff != nil { notes.append("fenced: not connected to \(r.terminalHandoff!.label) (a fenced session never takes a terminal's handoff)") }
            // 853: an argv-carried pre-trust (Antigravity) again — the record keeps `base`.
            let trusted = macPreTrust(session: s, workdir: rec.workdir, argv: argv, fenced: true, who: acting(r), restart: true,
                                      workspaceAgent: relaunch != nil || managerStart != nil)
            if let p = trusted.note { notes.append(p) }     // 928: what its launch could not apply (a restart's trust says nothing)
            o = try await macOpenFenced(r, request: delivered.fence ?? f.request, holder: holder, name: s, argv: trusted.argv, workdir: rec.workdir,
                                        recordedArgv: base, previous: f, size: openSize, extra: extra, claudeSessionID: carriedID,
                                        botSecrets: botSecrets, managerStart: managerStart ?? relaunch?.start,
                                        startFolder: managerStart != nil ? startFolder : (relaunch?.startFolder ?? startFolder)).0
        } else {
            // 792: pre-trust its folder for Claude (No fence) — the restart's caller, as at its first start; 853: every vendor.
            let trusted = macPreTrust(session: s, workdir: rec.workdir, argv: argv, who: acting(r), restart: true,
                                      workspaceAgent: relaunch != nil || managerStart != nil)
            if let p = trusted.note { notes.append(p) }
            // 861: a restart from a terminal that hands off (Ctrl-] r there) takes ITS handoff; any other restart (the
            // keeper's, a command) applies the one the session runs with again, from its file.
            let handoff = macReopenHandoff(s, rec: rec, given: r.terminalHandoff, notes: &notes)
            // The record: the one given when it was taken; else the session's own (kept — the file may come back).
            let given = r.terminalHandoff != nil && handoff != nil
            let launch = Self.macHandoffArgv(trusted.argv, workdir: rec.workdir, handoff: handoff)
            o = try await mac.open(session: s, argv: launch.argv, workdir: rec.workdir, extra: extra, size: openSize,
                                   holder: holder, recordedArgv: base, claudeSessionID: carriedID, carried: carried,
                                   handoff: handoff, handoffInjected: launch.injected,
                                   handoffRecord: given ? .set(handoff.map { MacHandoffRef($0) }) : .preserve)
        }
        // 790a: a restart that is not the keeper's (yours, a workspace's start or wake) clears the kept streak; not counted.
        if o.created, !Self.keeperRestarting, mac.records().sessions[s]?.keep != nil {
            let at = Date()
            await mac.updateRecord(s) { $0.keep = $0.keep.map { KeepPolicy.startedByPerson($0, now: at) } }
            keeperPending.remove(s)
            syncLoginItemForKeepers()
        }
        await watchStatus(MacPlace.name, session: s)
        if o.created {
            if let code = await macExitedAtOnce(s) {
                // Its OWN last screen, kept as the session's (replacing an older one) — `sessions screen` shows it.
                let last = await mac.keepFinalScreen(s) ?? mac.endedScreen(s)
                let lines = last.map { Self.lastLines($0.text) } ?? []
                let exit = code.map { "exit \($0)" } ?? "exit code unknown"
                note(MacPlace.name, "session \(s) on this Mac exited at once after its restart (\(exit))")
                metrics?.record(run: metricsRun, action: "mac session restart failed", sandbox: MacPlace.name, image: "", startedAt: Date(), durationMs: 0,
                                detail: ["session": s, "exit": code.map(String.init) ?? "?"])
                throw HostError(.failed, "session \(s) on this Mac exited at once (\(exit)) — "
                                + (lines.isEmpty ? (last == nil ? "no last screen was kept" : "it printed nothing")
                                                 : "its last lines:\n" + lines.map { "  " + $0 }.joined(separator: "\n"))
                                + "\n(doz sessions screen @mac \(s) shows its last screen; the command was: \(argv.joined(separator: " ")))")
            }
            // It came up: the screen of the run before is not its screen.
            await mac.removeSavedScreen(s)
            if let p = mac.records().sessions[s]?.pid { keeperSeenPid[s] = p }
            macScheduleLearn(s)
            // 795 (D-F7): its Claude Code agents are reached by inbox in it — every restart (yours, the keeper's, a login's).
            notes += await holdClaudeInboxes(session: s)
        }
        let what = adapter?.restartWords(how) ?? ""
        note(MacPlace.name, "session \(s) on this Mac restarted" + what)
        var out = SessionRestarted(name: MacPlace.name, session: s, ended: ended, resumed: how != .none,
                                   command: argv.joined(separator: " "), notice: notes.isEmpty ? nil : notes.joined(separator: "; "))
        out.resumedID = carriedID
        if !o.created { out.notice = (out.notice.map { $0 + "; " } ?? "") + "it was already running again" }
        return out
    }

    /// The last `n` non-empty rows of a screen's text.
    static func lastLines(_ text: String, _ n: Int = 5) -> [String] {
        Array(text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.suffix(n))
    }

    /// 685 M1: a session just (re)opened, watched for `seconds` (QUERY every 100 ms): its exit code (`.some(nil)`: it
    /// ended, the code unknown) when its program ended in that window, else nil.
    func macExitedAtOnce(_ s: String, within seconds: Double = 2) async -> Int32?? {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            // 818: the keeper's restart, and you asked to end it meanwhile: no more looking — the end comes next.
            if Self.keeperRestarting, macEndRequested.contains(s) { return nil }
            switch await mac.state(s) {
            case .ended(let code): return .some(code)
            case .noSession: return .some(nil)
            case .info, .stale: break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// 853: another RUNNING session of the same program's adapter works in `rec`'s folder — a per-folder continue (agy's
    /// `-c`) could open that one's conversation.
    func macFolderShared(_ s: String, rec: MacSessionRecord) async -> Bool {
        guard let a = VendorAgents.adapter(argv: rec.argv), a.continuesByFolder else { return false }
        let mine = a.id
        let folder = HoldNaming.canonical(rec.workdir)
        for (other, r) in mac.records().sessions where other != s && VendorAgents.adapter(argv: r.argv)?.id == mine
            && HoldNaming.canonical(r.workdir) == folder {
            if await mac.isRunning(other) { return true }
        }
        return false
    }

    // MARK: 685 M1 — the conversation a Claude Code session holds

    /// Where session `rec`'s Claude Code keeps its conversations and which process holds which: a PRIVATE fenced
    /// session's own agent folder, else this Mac's (`CLAUDE_CONFIG_DIR`, else ~/.claude — guarded runs: the seams).
    func macClaudeFolders(_ rec: MacSessionRecord) -> (projects: String, sessions: String) {
        if let f = rec.fence, f.agentConfig == MacAgentConfig.privateMode {
            return (f.sessionFolder + "/agent/projects", f.sessionFolder + "/agent/sessions")
        }
        return (MacPlace.claudeProjects(mac.hostEnvironment), MacPlace.claudeSessions(mac.hostEnvironment))
    }

    /// Read (and record) the conversation session `s`'s Claude Code holds now — from `<sessions>/<pid>.json`, nothing else
    /// of Claude's folder. Called 10 s after an open, when it turns idle (at most once a minute) and just before a
    /// restart or end. nil: not Claude Code, not running, or it says none.
    @discardableResult
    func macLearnClaudeID(_ s: String) async -> String? {
        guard !readOnly, let rec = mac.records().sessions[s], VendorAgents.adapter(argv: rec.argv)?.learnsConversationID == true,
              case .info(let line) = await mac.state(s), let pid = SessionInfo.parseList(line).first?.pid,
              let id = MacPlace.claudeHeldSessionID(sessions: macClaudeFolders(rec).sessions, pid: pid) else { return nil }
        macLearnedAt[s] = Date()
        // 791m (M2): a `/rename` survives a restart — the name Claude shows is carried into the command it restarts with.
        if let held = MacPlace.claudeHeldName(sessions: macClaudeFolders(rec).sessions, pid: pid), MacPlace.carriesName(rec.argv, held: held) {
            await mac.updateRecord(s) { $0.argv = MacPlace.withDisplayName($0.argv, held.name) }
            HostLog.line("\(MacPlace.name): session \(s): its Claude name is now \(held.name) — kept at its next restart")
        }
        if rec.claudeSessionID != id || !(rec.claudeSessionIDs ?? []).contains(id) {
            await mac.updateRecord(s) { r in
                r.claudeSessionID = id
                r.claudeSessionIDs = MacSessionRecord.adding(id, to: r.claudeSessionIDs)
            }
            HostLog.line("\(MacPlace.name): session \(s): its Claude conversation is \(id)")
        }
        await bindInboxes(session: s)
        return id
    }

    /// 790a-fix (F5): every inbox participant delivered into session `s` is bound to the conversation id THIS store recorded
    /// for it — the chat server then finds the Claude session by that id, never by a name another store's session could
    /// share. Nothing when no id is known yet (delivery stays by name until then).
    func bindInboxes(session s: String) async {
        await writeHeldInboxes()
        guard !readOnly, let id = mac.records().sessions[s]?.claudeSessionID, let chat = botChat,
              let d = try? ChatDirectory.load(ChatPaths(store: store)) else { return }
        for p in d.participants where p.inboxSession == s && p.sessionID != id {
            do { try await chat.bindInbox(p.name, sessionID: id) } catch {
                note(MacPlace.name, "\(p.name)'s inbox could not be bound to session \(s)'s conversation: \(HostError.from(error).message)")
            }
        }
    }

    /// 794 (B2, B3): every inbox participant delivered into a FENCED session this daemon holds, written for the chat server
    /// (`held-sessions.json`, `ChatHeldSessions`): its Claude Code's records folder in the session's own folder, the pid that
    /// runs it, and the only folder its messaging socket may be in. An unfenced session is found in the person's folder as
    /// before. Written only when it changes; nothing when chat has no inbox participant.
    func writeHeldInboxes() async {
        guard !readOnly else { return }
        let paths = ChatPaths(store: store)
        guard let d = try? ChatDirectory.load(paths) else { return }
        var held: [String: ChatHeldSession] = [:]
        let records = mac.records().sessions
        let places = try? mac.fencePlaces()
        // 807: whose own session runs No-fence and bypassed — the chat server attests a line's class only into these.
        let bypassed = HeldInbox.bypassed(participants: d.participants.compactMap { p in p.inboxSession.map { (p.name, $0) } },
                                          records: records)
        for p in d.participants {
            guard let s = p.inboxSession, let rec = records[s], let f = rec.fence, f.agentConfig == MacAgentConfig.privateMode,
                  case .info(let line) = await mac.state(s), let pid = SessionInfo.parseList(line).first?.pid, pid > 0 else { continue }
            guard let places else { return }   // never written without the fenced sessions it must name
            held[p.name] = ChatHeldSession(session: s, sessions: f.sessionFolder + "/agent/sessions", pid: Int32(pid),
                                           sockets: MacFence.claudeSocketFolder(runtime: MacFence.runtimeFolder(userTemp: places.userTemp, sessionFolder: f.sessionFolder)))
        }
        let want = ChatHeldSessions(held: held, bypassed: bypassed.isEmpty ? nil : bypassed)
        if ChatHeldSessions.read(paths.held) == want { return }
        if held.isEmpty && bypassed.isEmpty && FileManager.default.contents(atPath: paths.held) == nil { return }
        guard let data = try? HostWire.prettyEncoder.encode(want) else { return }
        do {
            try paths.ensureFolder()
            try paths.write("held-sessions.json", data + Data("\n".utf8))
            HostLog.line("chat: inbox delivery into fenced sessions: " + (held.isEmpty ? "none" : held.keys.sorted().map { "\($0) → \(held[$0]!.session)" }.joined(separator: ", ")))
            if !bypassed.isEmpty { HostLog.line("chat: inbox delivery into bypassed sessions, attested for you and their own kind only: " + bypassed.joined(separator: ", ")) }
        } catch {
            note(MacPlace.name, "the chat server's list of fenced inbox sessions could not be written: \(HostError.from(error).message)")
        }
    }

    /// Learn a Claude Code session's conversation `seconds` after it opened (it writes its record once it starts).
    func macScheduleLearn(_ s: String, after seconds: Double = 10) {
        guard !readOnly, let rec = mac.records().sessions[s], VendorAgents.adapter(argv: rec.argv)?.learnsConversationID == true else { return }
        // 794: a fenced inbox session is known to the chat server by its pid at once (its Claude Code records itself soon);
        // 808: and a No-fence bypassed one is named as such at once — not only once its conversation is learnt.
        Task { [weak self] in await self?.writeHeldInboxes() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            await self?.macLearnClaudeID(s)
        }
    }

    /// A session on this Mac turned idle after working: its conversation may have changed (`/clear`, `/resume`) — read
    /// again, at most once a minute.
    func macStatusChanged(_ s: String, from old: ProgramStatus.State?, to new: ProgramStatus.State?) {
        // 790a-fix: whether it is mid-turn (what a restart loses) follows each change it reports; an end reports none.
        if new == .working { keeperWorking.insert(s) } else if let new, new != .working { keeperWorking.remove(s) }
        guard old == .working, new == .idle, Date().timeIntervalSince(macLearnedAt[s] ?? .distantPast) >= 60 else { return }
        macLearnedAt[s] = Date()
        Task { await self.macLearnClaudeID(s) }
    }
}

/// One fenced session's git guard and how it stops the session (`MacFenceStop`, on the guard's own queue — at once,
/// before anything is reported).
final class MacFenceWatch: @unchecked Sendable {
    let sentinel: String
    let anti: String
    var guardian: MacFenceGitGuard!
    private let lock = NSLock()
    private var _pid: pid_t?
    private var _stopped: Set<Int> = []

    init(sentinel: String, anti: String) {
        self.sentinel = sentinel
        self.anti = anti
    }

    /// The program's pid (the fallback's group leader).
    var pid: pid_t? {
        get { lock.withLock { _pid } }
        set { lock.withLock { _pid = newValue } }
    }

    /// Every process stopped so far.
    var stopped: [Int] { lock.withLock { _stopped.sorted() } }

    func clearStopped() { lock.withLock { _stopped = [] } }

    func stopNow() {
        let r = MacFenceStop.stop(sentinel: sentinel, anti: anti, program: pid)
        lock.withLock { _stopped.formUnion(r.pids.map(Int.init)) }
        if r.how != "sandbox_check" { HostLog.line("@mac: a fenced session was stopped by its group (\(r.how))") }
    }
}

extension HostCore {
    /// 747: a session on this Mac gets a `sessions` row like a sandbox's (`sandbox = '@mac'`): its program by its basename
    /// only — never the command line.
    func macSessionRowOpened(_ session: String, argv: [String]?) {
        guard let metrics else { return }
        let program = argv?.first.map { ($0 as NSString).lastPathComponent } ?? "shell"
        let id = metrics.sessionOpened(run: metricsRun, sandbox: MacPlace.name, image: nil, session: session, command: program,
                                       openedAt: Date(), openMs: 0)
        if id > 0 { macSessionRows[session] = id }
    }

    func macSessionRowEnded(_ session: String, exitCode: Int32? = nil) {
        guard let id = macSessionRows.removeValue(forKey: session) else { return }
        metrics?.sessionEnded(id, exitCode: exitCode)
    }
}

extension HostCore {
    /// 771: what a session opened in place `key` (`sandbox:NAME`, `mac:SESSION`) gets when the place is a workspace's:
    /// `CHAT_URL` from this store's page port (`AgentLaunch.workspacePlaceEnvironment`). nil: nothing.
    func workspacePlaceChatEnvironment(_ key: String, isolation: ManagerIsolation, asked: [String: String]?) -> [String: String]? {
        let chat = ChatSettingsView.read()
        return AgentLaunch.workspacePlaceEnvironment(member: workspaces.membership()[key] != nil, chatOn: chat.enabled, isolation: isolation,
                                                     pagePort: chat.pagePort, asked: asked)
    }
}

extension HostCore {
    /// 771: what a session opened — or reopened by a restart — in place `mac:SESSION` gets beside what it was given: `CHAT_URL`
    /// (this store's page port) when the place is a workspace's, and, when it is an adopted agent's (with a token), its chat
    /// token — fenced, as its launch secret with the page port among the ports it reaches; unfenced, a 0600 file named by
    /// `CHAT_TOKEN_FILE`. What it was given wins: its own environment, a launch secret of its own (`botSecrets`, or one its
    /// record holds — `recorded`) of the same variable.
    func adoptedMacDelivery(_ s: String, fence: MacFenceRequest?, environment: [String: String]?, botSecrets: [LaunchSecret]?,
                            recorded: [LaunchSecret]?) throws -> (environment: [String: String]?, fence: MacFenceRequest?, botSecrets: [LaunchSecret]?) {
        var env = environment, f = fence, bots = botSecrets
        if let add = workspacePlaceChatEnvironment("mac:" + s, isolation: f == nil ? .unfenced : .fenced, asked: env) {
            env = (env ?? [:]).merging(add) { mine, _ in mine }
        }
        let own = env?[ManagerLaunch.tokenVariable] != nil || env?[ManagerLaunch.tokenFileVariable] != nil
            || (bots ?? []).contains { $0.variable == ManagerLaunch.tokenVariable }
            || (recorded ?? []).contains { $0.variable == ManagerLaunch.tokenVariable && !($0.keychainService.map(AdoptedToken.isAdopted) ?? false) }
        guard !own, let secret = adoptedChatSecret(placeKey: "mac:" + s) else { return (env, f, bots) }
        if var req = f {
            bots = (bots ?? []) + [secret]
            if !(req.hostPorts ?? []).contains(where: { $0.port == secret.port }) { req.hostPorts = (req.hostPorts ?? []) + [HostPort(port: secret.port)] }
            f = req
        } else if let k = secret.keychainService, let v = services.keychain.read(service: k, account: Keychain.user).value,
                  CredentialFingerprint.of(v) == secret.fingerprint {
            TestSafety.enforce(TestSafety.managerTokenViolation(store: store.root))
            let files = try writeAgentTokenFolder(workerTokenFolder(s), token: v, start: Data(), who: s)
            env = (env ?? [:]).merging([ManagerLaunch.tokenFileVariable: files.tokenFile]) { mine, _ in mine }
        }
        return (env, f, bots)
    }
}

extension HostCore {
    /// 822: Dozable's own ports on this Mac's loopback — the dashboards (`LocalDashboards`: `doz ui`'s, `doz serve`'s, the
    /// setting `serve.port`) and the chat server's page and line ports — refused to a fenced session that may otherwise
    /// connect to any local port (`--any-local-port`).
    static func dozableLocalPorts(_ settings: DozableSettings) -> [UInt16] {
        var p = LocalDashboards.protectedPorts
        // The chat server's default ports too, whatever this store's settings say (another store on this Mac — yours beside
        // a test one — most likely uses them).
        p.formUnion(defaultChatPorts)
        for k in [SettingKey.chatPagePort, SettingKey.chatLinePort] {
            let v = settings.int(k)
            if (1...65_535).contains(v) { p.insert(UInt16(v)) }
        }
        return p.sorted()
    }
    static let defaultChatPorts: Set<UInt16> = [8790, 8791]
}
