import Darwin
import DozableKit
import Foundation

// 791n — `doz agent new NAME --from VENDOR:ID` in the daemon (AgentMove.swift has the types and the state machine;
// sessions.md, "Continuing a conversation started elsewhere"). The plan is read-only (answered in-process with no daemon);
// `agent-from` checks the plan again, makes or binds the identity, writes the move and runs it in a task of its own — the
// caller may end (an agent can move itself), and a daemon restart continues it from its record.

/// The plan with what it was built from that is never sent: the carried VALUES and the holder.
struct AgentFromFacts {
    var plan: AgentFromPlan
    var carried: [String: String]
    var holder: ConversationHolder?
}

extension HostCore {
    nonisolated var agentMoves: AgentMoveStore { AgentMoveStore(store: store.root) }

    func performAgentFrom(_ r: HostRequest) async throws -> JSONValue {
        let a = r.agentFrom ?? AgentFromRequest()
        guard let v = a.version, v >= HostProtocol.agentFromVersion else {
            throw HostError(.version, "this request comes from an older doz: update it (nothing was done)")
        }
        switch r.op {
        case .agentFromPlan:
            return try JSONValue(encoding: try agentFromFacts(a, who: acting(r)).plan)
        case .agentMoveShow:
            guard let key = a.move ?? a.name, let m = agentMoves.find(key) else {
                throw HostError(.notFound, "no move of \(a.move ?? a.name ?? "that agent") into Dozable")
            }
            return try JSONValue(encoding: m)
        case .agentFrom:
            guard !readOnly else { throw HostError(.unavailable, "agent-from needs the daemon") }
            return try JSONValue(encoding: try await agentFromAccept(r, a))
        case .agentMoveCancel:
            guard !readOnly else { throw HostError(.unavailable, "agent-move-cancel needs the daemon") }
            return try JSONValue(encoding: try agentMoveCancel(a))
        default:
            throw HostError(.invalid, "not an agent move operation: \(r.op.rawValue)")
        }
    }

    // MARK: the plan

    /// A process this move may look at — in a guarded run only the harness's own (`TestSafety.processViolation`).
    nonisolated func agentMoveFacts(_ pid: Int) -> ProcessFacts? {
        let f = ProcessLook.facts(pid)
        TestSafety.enforce(TestSafety.processViolation(pid: pid, argv: f?.argv ?? [], executable: f?.executable ?? ProcessLook.executable(pid)))
        return f
    }

    nonisolated var agentMoveSessionsFolder: String { MacPlace.claudeSessions(mac.hostEnvironment) }

    nonisolated func agentMoveHolders(_ id: String) -> [ConversationHolder] {
        TestSafety.enforce(TestSafety.claudeFoldersViolation(mac.hostEnvironment))
        return ClaudeResume.holders(id, sessions: agentMoveSessionsFolder, alive: ProcessLook.alive)
    }

    nonisolated var agentMoveDefaultTimeout: Double {
        Double(DozableSettings.load(environment: mac.hostEnvironment).int(SettingKey.agentMoveTimeout))
    }

    /// Everything the move would do, checked — nothing written, nothing signalled.
    func agentFromFacts(_ a: AgentFromRequest, who: Acting = .you) throws -> AgentFromFacts {
        guard let name = a.name, !name.isEmpty else { throw HostError(.usage, "which agent? doz agent new NAME --from claude:ID") }
        if let why = ChatNames.refusal(name) { throw HostError(.invalid, why) }
        guard let from = a.from else { throw HostError(.usage, "--from VENDOR:ID names the conversation it continues") }
        let (vendor, id) = try VendorResume.parse(from)
        let place = a.place ?? "mac"
        guard place == "mac" else {
            throw HostError(.unavailable, "--where \(place.prefix(40)): only mac for now — a conversation started on this Mac can't move into a Sandbox or another Mac and stay the same (another home, files and network)")
        }
        let program = VendorResume.programs[vendor] ?? vendor
        let env = mac.hostEnvironment
        TestSafety.enforce(TestSafety.claudeFoldersViolation(env))
        let projects = MacPlace.claudeProjects(env)
        let holders = agentMoveHolders(id)
        // A conversation Dozable holds already is bound with `agent set`, not moved (owner, Q6).
        if let held = holders.lazy.compactMap({ h in self.mac.records().sessions.first { $0.value.pid == h.pid }?.key }).first {
            throw HostError(.conflict, "it is held already, as @mac/\(held) — doz agent new NAME --from \(vendor):ID binds an agent only to a conversation Dozable doesn't hold; doz agent set \(name) --session \(held)")
        }
        // Never two holders (AD7).
        if holders.count > 1 {
            let who = holders.map { h -> String in
                let f = agentMoveFacts(h.pid)
                return "pid \(h.pid) (" + [f?.ttyName ?? "no terminal", DisplayPath.tilde(h.cwd ?? f?.cwd ?? "?")].joined(separator: ", ") + ")"
            }
            throw HostError(.conflict, "two programs have conversation \(id) open: \(who.joined(separator: " and ")) — end one, then run this again")
        }
        // The fence (owner, Q3): it runs with No fence now, and a moved conversation stays where it lives.
        guard a.noFence == true else {
            let why = holders.isEmpty
                ? "it lives in your own Claude folder, which a fenced agent can't see — pass --no-fence (it acts as you, as it did)"
                : "it runs with No fence now; moving it into a fence would change what it can reach — pass --no-fence (it keeps acting as you, as it does now)"
            throw HostError(.unavailable, why)
        }
        var source: AgentMoveSource?
        var argv: [String]
        var folder: String
        var carried: [String: String] = [:]
        var dropped: [String] = []
        var lost: [String] = []
        var firstSteps: [String] = []
        var shown: (name: String, source: String?)?
        var idle = IdleVerdict.idle
        if let h = holders.first {
            if a.command?.isEmpty == false { throw HostError(.usage, "-- COMMAND is only for a conversation nothing runs now: pid \(h.pid) runs it") }
            guard let f = agentMoveFacts(h.pid) else {
                throw HostError(.unavailable, "pid \(h.pid) holds conversation \(id) but can't be read (another user's process?) — nothing was done")
            }
            guard let cmd = ClaudeResume.command(f.argv) else {
                throw HostError(.unavailable, "pid \(h.pid) holds conversation \(id) but does not look like Claude Code (\(f.argv.first ?? "?")) — nothing was done")
            }
            // macOS shows no environment for some programs (a system binary): moving one would change it — refused.
            guard !f.environment.isEmpty else {
                throw HostError(.unavailable, "pid \(h.pid)'s environment can't be read here — moving it would change its environment; nothing was done")
            }
            if let why = ClaudeResume.refusal(argv: cmd, environment: f.environment, kind: h.kind) { throw HostError(.unavailable, why) }
            argv = cmd
            folder = h.cwd ?? f.cwd ?? ""
            guard folder.hasPrefix("/") else { throw HostError(.unavailable, "pid \(h.pid)'s folder can't be read — nothing was done") }
            (carried, dropped) = CarriedEnvironment.split(f.environment)
            var s = AgentMoveSource(pid: h.pid, kind: "terminal", argv: f.argv, cwd: folder, environmentNames: f.environment.keys.sorted())
            s.tty = f.tty; s.startedAt = f.startedAt; s.name = h.name; s.nameSource = h.nameSource; s.status = h.status; s.remote = h.remote
            source = s
            if let n = h.name { shown = (n, h.nameSource) }
            idle = ClaudeResume.idle(h)
            let kids = ChildProgram.of(pid_t(h.pid))
            if !kids.isEmpty { lost.append("its child programs: " + ChildProgram.words(kids)) }
            firstSteps = AgentMoveWords.firstSteps(kids.map { k in
                let kf = k.ports.isEmpty ? nil : agentMoveFacts(Int(k.pid))
                return (k.name, k.ports, kf?.argv, kf?.cwd)
            }, folder: folder)
            lost.append("background Bash and Monitor tasks, and a self-paced /loop — make a loop a schedule first (\(CommandName.current) schedule add)")
            lost.append("text typed into its terminal and not yet sent (Dozable can't see it)")
        } else {
            guard let f = ClaudeResume.transcriptFolder(id, projects: projects) else {
                throw HostError(.notFound, "no conversation \(id) in Claude's conversations — \(CommandName.current) sessions find-conversation @mac SESSION or --folder DIR lists them")
            }
            folder = f
            let given = a.command?.isEmpty == false ? a.command! : ["claude"]
            guard let cmd = ClaudeResume.command(given) else { throw HostError(.usage, "-- COMMAND must run claude (\(given.first ?? "?"))") }
            if let why = ClaudeResume.refusal(argv: cmd, environment: [:], kind: nil) { throw HostError(.unavailable, why) }
            argv = cmd
            if let n = ClaudeResume.transcriptName(id, folder: folder, projects: projects) { shown = (n, "user") }
        }
        let command = ClaudeResume.resumeArgv(argv, id: id, shown: shown)
        let session = a.session ?? name
        try MacPlace.validateSessionName(session)
        if mac.records().sessions[session] != nil {
            throw HostError(.exists, "a session \(session) on this Mac exists already — pick another with --session NAME")
        }
        let file = try bots.read()
        var binds = false
        if let b = file.bot(name) {
            if b.retired { throw HostError(.exists, "\(name) is a retired agent's name: it stays with its old messages — pick another name") }
            guard b.agent == program else { throw HostError(.invalid, "\(name) is a \(b.agent) agent: it can't continue a \(program) conversation") }
            binds = true
        } else if (try? botDirectory())?.participants.contains(where: { $0.name == name }) == true {
            throw HostError(.exists, "\(name) is already in chat — doz agent adopt \(name) --program \(program) makes it an agent first")
        }
        var plan = AgentFromPlan(agent: name, vendor: vendor, program: program, conversation: id, session: session, folder: folder, command: command)
        plan.binds = binds
        plan.running = source != nil
        plan.source = source
        plan.displayName = MacPlace.displayName(command)
        plan.carried = carried.keys.sorted()
        plan.dropped = dropped
        let chatOn = ChatSettingsView.read().enabled
        plan.added = chatOn ? ["CHAT_URL", ManagerLaunch.tokenFileVariable] : []
        if !chatOn { plan.notes.append("\(name) takes part in chat once chat is on (\(CommandName.current) chat on)") }
        let wantsRC = command.contains { $0 == "--remote-control" || $0.hasPrefix("--remote-control=") }
        if let r = source?.remote {
            plan.remoteControl = "the same session and link after the move"
            plan.remoteSession = r
        } else if wantsRC {
            plan.remoteControl = "on; the link isn't readable before the move"
        } else {
            plan.remoteControl = "off"
        }
        if carried["ANTHROPIC_BASE_URL"] != nil || carried["CLAUDE_CODE_USE_BEDROCK"] != nil || carried["CLAUDE_CODE_USE_VERTEX"] != nil {
            plan.notes.append("it reaches its model through a gateway or a cloud provider: it has no Remote Control, before or after")
        }
        plan.restores = ["its conversation", "its model", "its permission mode" + (MacPlace.bypassesPermissions(command) ? " (its command's bypass flag is kept)" : ""),
                         "its scheduled tasks that have not expired"]
        plan.lost = lost
        plan.firstSteps = firstSteps
        // 805 (D-F20): kept by default — keeping is consenting, so only for a caller who may keep it as it runs (rule 2's
        // ceiling); below it the move still goes ahead, unkept, and says who may keep it. `--keep` below it is refused (accept).
        let kept = AgentFromPlan.keepDecision(asked: a.keep, who: who, agent: name, bypass: MacPlace.bypassesPermissions(command),
                                              agentsActAsYou: agentsActAsYou)
        plan.keep = kept.keep
        if a.keep == nil, let why = kept.refusal {
            plan.keepRefused = why
            plan.notes.append("it is moved but not kept running: \(why)")
        }
        plan.timeout = a.timeout ?? agentMoveDefaultTimeout
        plan.idle = source == nil ? "nothing runs it" : idle.words
        plan.idleNow = idle.isIdle
        plan.sha = plan.computedSHA()
        return AgentFromFacts(plan: plan, carried: carried, holder: holders.first)
    }

    // MARK: accept

    func agentFromAccept(_ r: HostRequest, _ a: AgentFromRequest) async throws -> AgentMoveAccepted {
        let who = acting(r)
        let facts = try agentFromFacts(a, who: who)
        let plan = facts.plan
        if let want = a.ifPlan, want != plan.sha {
            throw HostError(.planChanged, "what \(plan.agent)'s move would do changed since you looked — nothing was done; look again (--dry-run)")
        }
        let by: String = r.actor?.claudeSession == plan.conversation
            ? "itself (a Claude Code agent, session \(plan.conversation.prefix(8))) for you" : who.words
        // `--keep` asked by a caller who may not keep it: refused, nothing done (the default only falls back to unkept).
        if a.keep == true, !plan.keep {
            throw HostError(.notPermitted, ActingFor.keepRefusal(who, agent: plan.agent, fenced: false, bypass: MacPlace.bypassesPermissions(plan.command),
                                                                 agentsActAsYou: agentsActAsYou) ?? "\(plan.agent) may not be kept by \(who.words)")
        }
        if let role = a.role {
            guard RoleTable.isRole(role) else { throw HostError(.invalid, "--role \(role.prefix(40)): not a role (\(RoleTable.names.joined(separator: ", ")))") }
            if role == "superadmin", who != .you {
                throw HostError(.notPermitted, "making an agent superadmin is a person's decision — run \(CommandName.current) permissions grant bot:\(plan.agent) superadmin --everywhere in your terminal (\(who.words) asked)")
            }
        }
        if a.now == true, !plan.idleNow {
            throw HostError(.conflict, "\(plan.agent) isn't idle now (\(plan.idle)) — nothing was done; leave out --now to wait for its turn to end")
        }
        if let busy = agentMoves.all().first(where: { !$0.state.finished && ($0.conversation == plan.conversation || $0.agent == plan.agent) }) {
            throw HostError(.conflict, "a move of \(busy.agent) is under way already (\(busy.words())) — \(CommandName.current) agent show \(busy.agent)")
        }
        guard botChat != nil else { throw HostError(.unavailable, "making an agent needs the daemon's chat server") }
        try botCheckKeychain()
        let now = Date()
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        // The carried VALUES: one keychain item of the session (names only in the record).
        let fp = facts.carried.isEmpty ? nil : CarriedEnvironment.fingerprint(facts.carried)
        if !facts.carried.isEmpty {
            do { try CarriedEnvironment.write(services.keychain, store: store.root, session: plan.session, facts.carried) } catch {
                throw HostError(.unavailable, "its environment could not be kept in the login keychain (\(HostError.from(error).message)) — nothing was done")
            }
        }
        // The identity: made, or bound (its token, memory, grants and ceiling kept — AD13).
        let notes: [String]
        do { notes = try await agentFromIdentity(plan, by: by, at: now) } catch {
            if !facts.carried.isEmpty { CarriedEnvironment.remove(services.keychain, store: store.root, session: plan.session) }
            throw error
        }
        if let role = a.role {
            await workspaceGate.lock("workspaces")
            defer { workspaceGate.unlock("workspaces") }
            var p = PermissionsRequest(agent: "bot:" + plan.agent)
            p.everywhere = true
            p.words = [role]
            _ = try permissionsGrant(p)
        }
        var m = AgentMove(id: id, agent: plan.agent, vendor: plan.vendor, conversation: plan.conversation, session: plan.session,
                          command: plan.command, folder: plan.folder, planSHA: plan.sha, state: plan.running ? .waitingIdle : .starting,
                          timeout: plan.timeout, by: by, at: now)
        m.source = plan.source
        m.carriedNames = plan.carried.isEmpty ? nil : plan.carried
        m.carriedFingerprint = fp
        m.madeIdentity = plan.binds ? nil : true
        m.keep = plan.keep ? true : nil
        m.deadline = plan.running ? now.addingTimeInterval(plan.timeout) : nil
        m.lost = plan.lost.isEmpty ? nil : plan.lost
        m.step("accepted (asked by \(by))", at: now)
        try agentMoves.write(m)
        note(MacPlace.name, "\(plan.agent) is being made from a terminal session" + (plan.source.map { " (pid \($0.pid)" + ($0.tty.map { ", " + ($0 as NSString).lastPathComponent } ?? "") + ")" } ?? "") + " by \(by)")
        startAgentMove(id)
        var out = AgentMoveAccepted(move: m, idleNow: plan.idleNow)
        if plan.running, !plan.idleNow { out.warning = AgentMoveWords.notIdle(plan.agent, verdict: plan.idle, timeout: plan.timeout) }
        out.notes = notes.isEmpty ? nil : notes
        return out
    }

    /// 792 (AD-F4): remove an agent a move made, its move having ended before anything started: its chat participant, its
    /// token's keychain item, its record (not retired: the name is free again — nothing ever spoke as it), any grant made
    /// to it with the move (`--role`), and the session's carried-environment item. Only an agent whose record says this
    /// move made it (`continuedFrom` this conversation, origin `continued`); a bound one is never touched. Idempotent.
    func agentFromUnmake(_ m: AgentMove) async {
        await botGate.lock("bots")
        defer { botGate.unlock("bots") }
        guard var file = try? bots.read(), let i = file.index(m.agent) else { return }
        let rec = file.bots[i]
        guard rec.origin == "continued", rec.continuedFrom?.conversation == m.conversation, rec.retiredAt == nil else { return }
        if let chat = botChat, (try? chat.directory().participants.contains(where: { $0.name == m.agent })) == true {
            try? await chat.remove(m.agent)
        }
        try? services.keychain.delete(service: botService(m.agent), account: Keychain.user)
        file.bots.remove(at: i)
        try? bots.write(file)
        var g = grantStore.readOrEmpty()
        let subject = GrantSubject.bot(m.agent).stored
        if g.grants.contains(where: { $0.subject == subject }) {
            g.grants.removeAll { $0.subject == subject }
            try? grantStore.write(g)
        }
        CarriedEnvironment.remove(services.keychain, store: store.root, session: m.session)
        note(nil, "agent \(m.agent): removed again — its move \(m.state == .cancelled ? "was cancelled" : "failed") before it started (made for that move, never used)")
    }

    /// Make the agent, or bind the existing one, under the agents' gate.
    func agentFromIdentity(_ plan: AgentFromPlan, by: String, at: Date) async throws -> [String] {
        guard let chat = botChat else { throw HostError(.unavailable, "making an agent needs the daemon's chat server") }
        var notes: [String] = []
        if !plan.binds {
            await botGate.lock("bots")
            defer { botGate.unlock("bots") }
            var b = BotRequest(name: plan.agent)
            b.agent = plan.program; b.isolation = "unfenced"; b.deliver = "inbox"; b.session = plan.session
            let change = try await botNew(b, chat)
            notes += change.bot.notes ?? []
        }
        await botGate.lock("bots")
        defer { botGate.unlock("bots") }
        var file = try bots.read()
        guard let i = file.index(plan.agent) else { throw HostError(.notFound, "there is no agent \(plan.agent) you keep") }
        if plan.binds, file.bots[i].deliver == "inbox", file.bots[i].session != plan.session {
            try await chat.set(plan.agent, deliver: "inbox", entry: nil, session: plan.session)
            file.bots[i].session = plan.session
            notes.append("\(plan.agent)'s inbox now names the session \(plan.session)")
        }
        if !plan.binds { file.bots[i].origin = "continued" }
        file.bots[i].continuedFrom = BotContinuedFrom(vendor: plan.vendor, conversation: plan.conversation, at: at, by: by,
                                                      from: plan.running ? "terminal" : "conversation")
        try bots.write(file)
        return notes
    }

    // MARK: cancel

    func agentMoveCancel(_ a: AgentFromRequest) throws -> AgentMove {
        guard let key = a.move ?? a.name, var m = agentMoves.find(key) else {
            throw HostError(.notFound, "no move of \(a.move ?? a.name ?? "that agent") into Dozable")
        }
        guard m.state == .waitingIdle else {
            if m.state.finished { return m }
            throw HostError(.conflict, "\(m.agent)'s move can't be cancelled now (\(m.words())) — it is past waiting for its turn")
        }
        m.state = .cancelled
        var o = m.outcome ?? AgentMove.Outcome()
        o.why = "cancelled before anything was done"
        m.outcome = o
        m.step("cancelled", at: Date())
        try agentMoves.write(m)
        note(MacPlace.name, "\(m.agent)'s move was cancelled: nothing was done")
        // The runner sees the cancel at its next look and finishes it; with none running (a daemon restarted), here.
        if !agentMovesRunning.contains(m.id) { let done = m; Task { [weak self] in await self?.agentMoveFinished(done) } }
        return m
    }

    // MARK: running it

    /// 791n: at a daemon's start, every move not finished continues from its record (AD9d).
    public func resumeAgentMoves() async {
        guard !readOnly else { return }
        for m in agentMoves.all() where !m.state.finished { startAgentMove(m.id) }
    }

    func startAgentMove(_ id: String) {
        guard !agentMovesRunning.contains(id) else { return }
        agentMovesRunning.insert(id)
        Task { [weak self] in
            await self?.runAgentMove(id)
        }
    }

    func runAgentMove(_ id: String) async {
        defer { agentMovesRunning.remove(id) }
        guard let m = agentMoves.read(id), !m.state.finished else { return }
        let done = await AgentMoveRunner(system: agentMoveSystem()).run(m)
        await agentMoveFinished(done)
    }

    /// The real world: this store's records, one process's signal, the held start.
    func agentMoveSystem() -> AgentMoveSystem {
        let store = agentMoves
        let sessions = agentMoveSessionsFolder
        let keepMac = mac
        return AgentMoveSystem(
            holders: { [weak self] id in self?.agentMoveHolders(id) ?? [] },
            alive: { ProcessLook.alive($0) },
            signal: { [weak self] pid, sig in
                // Only ever the holder itself (never its group), only HUP or TERM, and in a test only the harness's.
                guard sig == SIGHUP || sig == SIGTERM, self?.agentMoveFacts(pid) != nil || !ProcessLook.alive(pid) else { return }
                kill(pid_t(pid), sig)
            },
            start: { [weak self] m in
                guard let self else { throw HostError(.unavailable, "the daemon is stopping") }
                return try await self.agentMoveStart(m)
            },
            heldRunning: { s in
                if case .info(let line) = await keepMac.state(s) { return SessionInfo.parseList(line).first?.pid }
                return nil
            },
            heldRecord: { pid in
                let dir = MacFencePaths.resolve(sessions) ?? sessions
                guard let d = try? MacFenceHostFS.readRegular(dir + "/\(pid).json", maximum: 64 << 10), var h = ClaudeResume.record(d) else { return nil }
                h.pid = pid
                return h
            },
            endHeld: { [weak self] s in _ = try? await self?.mac.end(s) },
            load: { store.read($0) },
            save: { try? store.write($0) },
            writeTTY: { tty, line in
                // One line to the old terminal's OUTPUT (owner, Q5) — never read, never typed into; a test writes none.
                guard !TestSafety.guarded(), tty.hasPrefix("/dev/tty") else { return }
                let fd = Darwin.open(tty, O_WRONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
                guard fd >= 0 else { return }
                defer { close(fd) }
                var st = stat()
                guard fstat(fd, &st) == 0, st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFCHR else { return }
                _ = line.utf8CString.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count - 1) }
            },
            sleep: { try? await Task.sleep(for: .milliseconds(Int($0 * 1000))) },
            now: { Date() })
    }

    /// Start the held copy (no fence: it acts as you, as it did): the source's command with the resume swap, its folder, its
    /// carried environment and the agent's chat token, under the session gate. A program that exits at once is an error with
    /// its own last lines; with `--keep` its record is kept by whoever asked (the keeper does not loop on a failed move).
    func agentMoveStart(_ m: AgentMove) async throws -> Int? {
        let located = MacDeckhold.locate()
        guard let holder = located.url else {
            throw HostError(.unavailable, "sessions on this Mac need deckhold-mac beside doz — \(located.why ?? "it is not there")")
        }
        var carried: [String: String]?
        if m.carriedNames?.isEmpty == false {
            guard let c = CarriedEnvironment.read(services.keychain, store: store.root, session: m.session, fingerprint: m.carriedFingerprint) else {
                throw HostError(.unavailable, "its environment could not be read back from the login keychain (is it unlocked?)")
            }
            carried = c
        }
        let extra = agentMacDelivery(m.session, agent: m.agent)
        await sessionGate.lock(MacPlace.name)
        defer { sessionGate.unlock(MacPlace.name) }
        let keep: MacSessions.KeepOnOpen = .set(m.keep == true ? MacKeep(since: Date()).startedNow() : nil)
        let o = try await mac.open(session: m.session, argv: m.command, workdir: m.folder, extra: extra, size: TermSize(cols: 80, rows: 24),
                                   holder: holder, recordedArgv: m.command, claudeSessionID: m.conversation, keep: keep, carried: carried)
        let at = Date()
        await mac.updateRecord(m.session) { r in
            r.agent = m.agent
            r.carriedEnvironment = m.carriedNames.map { CarriedEnvironmentRef(names: $0, fingerprint: m.carriedFingerprint ?? "") }
            r.origin = MacSessionOrigin(vendor: m.vendor, fromPid: m.source?.pid, fromTTY: m.source?.tty.map { ($0 as NSString).lastPathComponent },
                                        move: m.id, by: m.by, at: at)
            if m.keep == true { r.keep?.keptBy = m.by }
        }
        if o.created {
            note(MacPlace.name, "session \(m.session) opened on this Mac (no isolation) — \(m.agent), continuing conversation \(m.conversation)")
            macSessionRowOpened(m.session, argv: m.command)
        }
        await watchStatus(MacPlace.name, session: m.session)
        if o.created, let code = await macExitedAtOnce(m.session) {
            let last = await mac.keepFinalScreen(m.session) ?? mac.endedScreen(m.session)
            let lines = last.map { Self.lastLines($0.text) } ?? []
            throw HostError(.failed, "@mac/\(m.session) exited at once (\(code.map { "exit \($0)" } ?? "exit code unknown"))"
                            + (lines.isEmpty ? "" : " — its last lines:\n" + lines.map { "  " + $0 }.joined(separator: "\n")))
        }
        if o.created {
            if let p = mac.records().sessions[m.session]?.pid { keeperSeenPid[m.session] = p }
            macScheduleLearn(m.session, after: 3)
            if m.keep == true { syncLoginItemForKeepers() }
        }
        return o.pid ?? mac.records().sessions[m.session]?.pid
    }

    /// 791n: what a loose agent's session on this Mac gets at every (re)open, the keeper's included — `CHAT_URL` (chat on)
    /// and its chat token in a 0600 file named by `CHAT_TOKEN_FILE` (a 0700 temp folder, deleted when the record goes). The
    /// loose-agent twin of `adoptedMacDelivery`. Nothing when it holds no token here.
    nonisolated func agentMacDelivery(_ s: String, agent: String) -> [String: String] {
        var env: [String: String] = [:]
        let chat = ChatSettingsView.read()
        if chat.enabled { env["CHAT_URL"] = AgentLaunch.chatURL(isolation: .unfenced, pagePort: chat.pagePort) }
        guard let b = (try? bots.read())?.bot(agent), b.holdsToken,
              let v = services.keychain.read(service: BotTokens.service(store: store.root, name: agent), account: Keychain.user).value,
              BotTokens.fingerprint(v) == b.token.fingerprint else { return env }
        TestSafety.enforce(TestSafety.managerTokenViolation(store: store.root))
        if let files = try? agentTokenFolder(workerTokenFolder(s), token: v, who: agent) { env[ManagerLaunch.tokenFileVariable] = files }
        return env
    }

    /// The 0700 folder with the token (`chat-token`, 0600) — `writeAgentTokenFolder`'s, callable from anywhere.
    nonisolated func agentTokenFolder(_ dir: String, token v: String, who: String) throws -> String {
        do {
            try MacFenceHostFS.ensureDirectory(managerTokenRoot, mode: 0o700)
            try MacFenceHostFS.ensureDirectory(dir, mode: 0o700)
            try MacFenceHostFS.writeAtomically(Data(v.utf8), dir: dir, name: "chat-token", mode: 0o600)
        } catch {
            try? FileManager.default.removeItem(atPath: dir)
            throw HostError(.failed, "cannot write \(who)'s token file: \(error)")
        }
        return dir + "/chat-token"
    }

    /// The move's end: said in the log, in Done for you (an agent asked), in this Mac's Needs you when it failed.
    func agentMoveFinished(_ m: AgentMove) async {
        // 792 (AD-F4): a move that made its agent and was cancelled or failed before the start takes it away again — a
        // retry then makes it afresh instead of offering to bind a leftover in no room.
        if m.removesMadeIdentity { await agentFromUnmake(m) }
        switch m.state {
        case .done:
            note(MacPlace.name, "\(m.agent) was created from a terminal session"
                 + (m.source.map { " (pid \($0.pid)" + ($0.tty.map { ", " + ($0 as NSString).lastPathComponent } ?? "") + ")" } ?? "")
                 + " by \(m.by): @mac/\(m.session), remote control \(m.outcome?.remoteControl ?? "unknown")")
            await bindInboxes(session: m.session)
            if m.by != "you" {
                var e = DoneForYouEntry(id: m.id, at: Date(), by: m.by, act: "moved \(m.agent) into Dozable from a terminal session (No fence)",
                                        subject: "@mac/" + m.session)
                e.highImpact = true
                DoneForYou.append(store, e)
            }
        case .failed:
            note(MacPlace.name, "\(m.agent)'s move failed: \(m.outcome?.why ?? "no reason")")
            await keeperNeedsYou(m.session, kind: "agent.move-failed", title: "\(m.agent) was not moved into Dozable",
                                 text: (m.outcome?.why ?? "") + (m.outcome?.handCommand.map { " — to run it by hand: " + $0 } ?? ""))
        case .cancelled:
            note(MacPlace.name, "\(m.agent)'s move was cancelled: \(m.outcome?.why ?? "nothing was done")")
        default:
            break
        }
    }
}
