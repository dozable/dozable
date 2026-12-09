import Foundation

/// 798 (D-F13): a workspace's agent on this Mac started again is planned again from what it is NOW — never by replaying the
/// argv and START of its first launch. Every restart of a session goes through `macReopen` (`doz sessions restart`, the
/// keeper, a login's restart, a workspace's start or wake); for a session that is a workspace's MANAGER or WORKER there:
///   · its allow-list is this build's (`AgentLaunch.replannedArgv`: every tool when fenced, the Read rules for START and the
///     skill files at their stable paths), its name, model, permission mode, first prompt and its own rules kept, and its
///     conversation resumed as before (`MacPlace.restartArgv`);
///   · 803: a No-fence worker's permission mode follows its workspace's `workerBypass` as it is now
///     (`WorkerBypass.relaunchArgv`); its own `--permissions bypass` is kept;
///   · its START is written again — a fenced session's `etc/` is emptied at every open (`MacFenceSessionFolder.seed`), so a
///     restart that did not write it left the agent told to read a file that was gone; an unfenced one's in its token folder.
/// A session a PERSON started (`doz run @mac … -- claude …`, an adopted agent, a moved conversation) is not a workspace's
/// manager or worker: nil, and its argv is kept exactly.
extension HostCore {
    struct AgentRelaunch {
        var argv: [String]
        /// START's text (nil: it could not be made — its record or its agent is gone; the restart goes on without it).
        var start: Data?
        /// `manager` or `worker` (the folder under a fenced session's `etc/`).
        var startFolder: String
        var fenced: Bool
        var startFile: String
    }

    /// The workspace agent session `s` is (a manager or a worker, not ended, on this Mac in that very session), and its record.
    func workspaceAgentOfSession(_ s: String) -> (record: WorkspaceRecord, agent: WorkspaceAgent)? {
        for r in workspaces.records() {
            if let a = r.agents.last(where: { $0.endedAt == nil && $0.place.sandbox == nil && $0.place.session == s && ($0.isManager || $0.role == "worker") }) {
                return (r, a)
            }
        }
        return nil
    }

    /// The relaunch of session `s` (record `rec`) when it is a workspace's agent; nil otherwise.
    func dozableAgentRelaunch(_ s: String, rec: MacSessionRecord) async -> AgentRelaunch? {
        // 805: a moved conversation, and any session a workspace's manager seat is bound to (its agent's own), is still the
        // person's program: its argv kept exactly, no START written.
        if rec.origin != nil || rec.agent != nil { return nil }
        guard let (w, a) = workspaceAgentOfSession(s), !isBoundSeat(a, workspace: w.name) else { return nil }
        let fenced = rec.fence != nil
        let iso: ManagerIsolation = fenced ? .fenced : .unfenced
        let manager = a.isManager
        let folder = manager ? "manager" : "worker"
        let startFile = fenced ? (rec.fence?.sessionFolder ?? "") + "/etc/" + folder + "/start.md" : managerTokenFolder(s) + "/start.md"
        let skills = manager ? AgentSkillFiles.manager : AgentSkillFiles.worker
        var argv = AgentLaunch.replannedArgv(rec.argv, fenced: fenced, startFile: startFile,
                                             readFiles: AgentSkillFiles.readFiles(skills, isolation: iso))
        // 803: a No-fence worker follows its workspace's bypass setting as it is NOW (never a manager, never a fenced one).
        if !manager, !fenced, a.isWorker {
            argv = WorkerBypass.relaunchArgv(argv, asked: a.permissionMode, workspaceBypass: w.defaults.workerBypass == true)
        }
        let bot = a.bot.flatMap { try? bots.read().bot($0) }
        let room = w.mainRoom?.chatRoom ?? w.name
        var text: String?
        if manager {
            if let b = bot {
                text = ManagerKickoff.startText(bot: b.name, workspace: w.name, room: room, isolation: iso, skills: b.skills,
                                                instructions: bots.readInstructions(b.name),
                                                brief: WorkDescription.goal(brief: workspaceBriefText(w) ?? "", addenda: w.addenda),
                                                refs: w.brief.refs, inbox: HeldInbox.willBeReachedByInbox(isolation: iso, agent: b.agent, deliver: b.deliver, stub: TestSafety.stubAgent()), skillFiles: AgentSkillFiles.paths(skills, isolation: iso))
            }
        } else {
            var director: String?
            if let m = w.manager, let mb = m.bot, await managerRunning(m) { director = mb }
            let agent = bot?.agent ?? (MacPlace.program(rec.argv) == "codex" ? "codex" : "claude-code")
            text = WorkerKickoff.startText(name: a.name, workspace: w.name, room: room, task: a.task ?? "", director: director,
                                           place: fenced ? .fenced : .unfenced, skills: bot?.skills ?? [],
                                           instructions: bot.flatMap { bots.readInstructions($0.name) },
                                           inbox: HeldInbox.willBeReachedByInbox(isolation: iso, agent: agent, deliver: bot?.deliver, stub: TestSafety.stubAgent()),
                                           skillFiles: AgentSkillFiles.paths(skills, isolation: iso))
        }
        return AgentRelaunch(argv: argv, start: text.map { Data($0.utf8) }, startFolder: folder, fenced: fenced, startFile: startFile)
    }

    /// #668 (Bug 3): the chat token file a No-fence workspace manager or worker of session `s` gets again at its restart — its
    /// start gave it `CHAT_TOKEN_FILE`, and a restart that did not left it with `CHAT_URL` alone, unable to reach its room.
    /// An agent's token is written again from its login keychain item (the daemon's start sweeps the folder); a worker's
    /// daemon-made token only exists in the file its start wrote. `note`: why it runs without one.
    func unfencedAgentTokenFile(_ s: String) -> (file: String?, note: String?) {
        guard let (w, a) = workspaceAgentOfSession(s) else { return (nil, nil) }
        let dir = managerTokenFolder(s), file = dir + "/chat-token"
        if let name = a.bot, let b = try? bots.read().bot(name) {
            TestSafety.enforce(TestSafety.managerTokenViolation(store: store.root))
            let read = services.keychain.read(service: botService(b.name), account: Keychain.user)
            guard let v = read.value, BotTokens.fingerprint(v) == b.token.fingerprint else {
                let fix = "\(CommandName.current) agent token \(b.name) --new, then restart it"
                let why: String
                switch read {
                case .locked: why = "cannot be read: the login keychain is locked — it runs without it (unlock the keychain, then restart it)"
                case .absent: why = "is no longer held (its keychain item is gone) — it runs without it: \(fix)"
                case .found: why = "in the login keychain is not the one Dozable made (replaced underneath) — it runs without it: \(fix)"
                case .failed: why = "could not be read from the login keychain — it runs without it (unlock the keychain, or \(fix))"
                }
                note(MacPlace.name, "session \(s): \(b.name)'s chat token \(why)")
                return (nil, "\(b.name)'s chat token \(why)")
            }
            do {
                try MacFenceHostFS.ensureDirectory(managerTokenRoot, mode: 0o700)
                try MacFenceHostFS.ensureDirectory(dir, mode: 0o700)
                try MacFenceHostFS.writeAtomically(Data(v.utf8), dir: dir, name: "chat-token", mode: 0o600)
            } catch {
                return (nil, "\(b.name)'s chat token file could not be written (\(error)) — it runs without it")
            }
            return (file, nil)
        }
        if MacFenceHostFS.kind(file) == S_IFREG { return (file, nil) }
        return (nil, "\(a.name)'s chat token is no longer held — it runs without it: \(CommandName.current) worker end \(w.name) \(a.name), then add it again")
    }

    /// An unfenced agent's START written again in its token folder (only when that folder is there: the token beside it is
    /// written only by a start that holds it). A failure is a note.
    func rewriteUnfencedStart(_ s: String, _ start: Data) -> String? {
        let dir = managerTokenFolder(s)
        guard MacFenceHostFS.kind(dir) == S_IFDIR else { return nil }
        do { try MacFenceHostFS.writeAtomically(start, dir: dir, name: "start.md", mode: 0o600) } catch {
            return "its START could not be written again (\(error))"
        }
        return nil
    }
}
