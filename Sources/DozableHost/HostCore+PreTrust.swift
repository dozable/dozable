import DozableKit
import Foundation

// 792 (owner, 2026-11-30, "Yes, all three"): folder trust for Claude Code agents on this Mac.
//   · pre-trust (`agent.pre_trust`, on by default): before a No-fence Claude Code agent starts, its folder is marked
//     trusted in the person's ~/.claude.json (`ClaudeFolderTrust`: that one key), when whoever starts it may start it so
//     (rule 2's ceiling: you, an agent that runs as you, a trusted agent). Fenced agents and sandboxes never need it (their
//     own first-run file, the image). Recorded in Done for you: "pre-trusted ~/work/x for Claude, for gm".
//   · the answer verb (`session-answer`): an explicit command by an allowed caller answers the trust, bypass or
//     security-notes screen that is SHOWING — the one exception to "Dozable never answers Claude's questions".
extension HostCore {
    /// Pre-trust `workdir` for an agent about to start (`argv`), for `who` — the generic part (853): the setting
    /// (`agent.pre_trust`, every vendor), rule 2's ceiling, the note and Done for you; HOW is the program's adapter's
    /// (`VendorAgent.preTrust`: Claude Code writes its one `~/.claude.json` key, No fence only; Antigravity carries the
    /// folder in that session's `--settings`, nothing written). `argv`: the argv to LAUNCH (the record keeps the person's);
    /// `note`: a line for the person, or nil. `restart`: an argv-only trust is in Done for you only at its first start.
    /// `workspaceAgent`: a workspace's manager or worker Dozable plans — its Remote Control at launch also needs
    /// `agent.workspace_remote_control`, and its space file's own `remote_control` wins (`LaunchRemoteControl.decide`).
    func macPreTrust(session s: String, workdir: String?, argv: [String]?, fenced: Bool = false, who: Acting,
                     restart: Bool = false, workspaceAgent: Bool = false) -> (argv: [String]?, note: String?) {
        let settings = DozableSettings.load(environment: mac.hostEnvironment)
        var r = macPreTrustOnly(session: s, workdir: workdir, argv: argv, fenced: fenced, who: who, restart: restart, settings: settings)
        // 857/928: the vendor's own launch settings (agy full screen; agy's and Claude Code's Remote Control, fenced too) —
        // applied at LAUNCH, with pre-trust on or off, at every start and restart; the record keeps the person's argv. What
        // could not be applied is said.
        if let a = r.argv, let adapter = VendorAgents.adapter(argv: a) {
            let rc = LaunchRemoteControl.decide(program: adapter.remoteControlSetting.map { settings.bool($0) } ?? false,
                                                workspaceAgent: workspaceAgent,
                                                workspace: settings.bool(SettingKey.agentWorkspaceRemoteControl),
                                                explicit: workspaceAgent ? workspaceRemoteControl(session: s) : nil)
            let fullScreen = settings.bool(SettingKey.agentAgyFullScreen)
            var l = adapter.launch(a, VendorLaunchOptions(fullScreen: fullScreen, remoteControl: rc))
            // A fenced Claude Code's login cannot have Remote Control: what the launch would have ADDED is not, and the start
            // says why (its own command's flag is its own — kept).
            var notes: [String] = []
            if rc, let why = LaunchRemoteControl.notInFence(adapter, fenced: fenced) {
                let without = adapter.launch(a, VendorLaunchOptions(fullScreen: fullScreen, remoteControl: false))
                if without.argv != l.argv { l = without; notes.append(why) }
            }
            r.argv = l.argv
            notes = l.notes + notes
            for n in notes { note(MacPlace.name, "\(s): \(n)") }
            if !notes.isEmpty { r.note = ([r.note].compactMap { $0 } + notes).joined(separator: "\n") }
        }
        return r
    }

    /// 928: the Remote Control a workspace's manager or worker in session `s` was ASKED for by its space file
    /// (`WorkspaceAgent.remoteControl`, recorded at its add); nil: none said — the settings decide.
    func workspaceRemoteControl(session s: String) -> Bool? {
        guard let a = workspaceAgentOfSession(s)?.agent, a.isManager || a.isWorker else { return nil }
        return a.remoteControl
    }

    private func macPreTrustOnly(session s: String, workdir: String?, argv: [String]?, fenced: Bool, who: Acting,
                                 restart: Bool, settings: DozableSettings) -> (argv: [String]?, note: String?) {
        // No folder named: never the home folder by default — the program asks.
        guard let argv, let adapter = VendorAgents.adapter(argv: argv), let workdir else { return (argv, nil) }
        let folder = WorkspaceStore.resolved(workdir)
        let plan = adapter.preTrust(argv: argv, folder: folder, fenced: fenced)
        if plan == .notNeeded { return (argv, nil) }
        let name = adapter.shortName
        let env = mac.hostEnvironment
        guard settings.bool(SettingKey.agentPreTrust) else { return (argv, nil) }
        guard who.actsAsYou(agentsActAsYou: agentsActAsYou) else {
            return (argv, "not pre-trusted for \(name): \(who.words) may not start an agent with No fence — \(name) asks about the folder")
        }
        let forWhom = who == .you ? "you" : who.words.replacingOccurrences(of: " for you", with: "")
        switch plan {
        case .notNeeded:
            return (argv, nil)
        case .skipped(let why):
            note(MacPlace.name, "\(s): not pre-trusted for \(name) — \(why)")
            return (argv, "not pre-trusted for \(name): \(why)")
        case .argv(let trusted):
            if trusted == argv { return (argv, nil) }
            let act = "pre-trusted \(DisplayPath.tilde(folder)) for \(name), for \(forWhom) — for this session only, nothing written"
            note(MacPlace.name, "\(s): \(act)")
            if !restart {
                DoneForYou.append(store, DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                                         act: act, subject: "@mac/" + s))
            }
            return (trusted, restart ? nil : act)
        case .file:
            guard let file = ClaudeFolderTrust.configFile(env) else { return (argv, nil) }
            switch ClaudeFolderTrust.preTrust(folder: folder, file: file) {
            case .alreadyTrusted:
                return (argv, nil)
            case .written:
                let act = "pre-trusted \(DisplayPath.tilde(folder)) for \(name), for \(forWhom)"
                note(MacPlace.name, "\(s): \(act)")
                DoneForYou.append(store, DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                                         act: act, subject: "@mac/" + s))
                return (argv, act)
            case .skipped(let why):
                note(MacPlace.name, "\(s): not pre-trusted for \(name) — \(why)")
                return (argv, "not pre-trusted for \(name): \(why)")
            }
        }
    }
}

/// 792: the answer verb's rule (pure) — only the answer the screen offers, for the question it SHOWS.
public enum ClaudeAnswer {
    public static let answers = ["trust", "bypass", "continue"]

    /// The question on screen, in words (nil: none of the three).
    public static func showing(_ r: ClaudeScreenSignals.Read) -> String? {
        if r.trustPrompt { return "Claude asks whether to trust the folder" }
        return r.question
    }

    /// The keys that give `answer` on a screen read `r` (each piece typed in turn), or why not.
    public static func keys(_ answer: String, _ r: ClaudeScreenSignals.Read) throws -> [Data] {
        guard answers.contains(answer) else { throw HostError(.invalid, "\(answer.prefix(40)): trust, bypass or continue") }
        let shows: Bool
        let keys: [Data]
        switch answer {
        case "trust": shows = r.trustPrompt; keys = [Data("\r".utf8)]                       // "Yes, proceed" is the default
        case "bypass": shows = r.bypassQuestion; keys = [Data("\u{1B}[B".utf8), Data("\r".utf8)]   // down to "Yes, I accept"
        default: shows = r.securityNotes; keys = [Data("\r".utf8)]                          // "Press Enter to continue"
        }
        guard shows else {
            let now = showing(r)
            throw HostError(.invalid, "its screen does not ask that — " + (now.map { "it shows: \($0) — nothing typed" } ?? "no question of Claude's is on its screen — nothing typed"))
        }
        return keys
    }
}

extension HostCore {
    /// `session-answer` (792): the answer to the question its screen shows, typed — only that one, never automatically.
    func macAnswer(_ r: HostRequest) async throws -> SessionAnswered {
        guard !readOnly else { throw HostError(.unavailable, "session-answer needs the daemon") }
        let s = try macSession(r, "doz sessions answer @mac SESSION trust|bypass|continue")
        let answer = r.answer ?? ""
        // 853: the program's adapter answers (Claude Code: trust, bypass, continue; Antigravity: trust); any other program
        // is answered by no one.
        let rec = mac.records().sessions[s]
        let adapter = rec.flatMap { VendorAgents.adapter(argv: $0.argv) } ?? ClaudeCodeAgent()
        guard let live = await mac.liveScreen(s) else { throw await macNotRunning(s) }
        let keys = try adapter.answerKeys(answer, screen: live.text, status: statuses[MacPlace.name]?[s])
        let question = adapter.showing(screen: live.text, status: statuses[MacPlace.name]?[s]) ?? answer
        let key = MacPlace.name + "/" + s
        await feedSessions.gate.lock(key)
        let receipt: SessionInput.Receipt
        do { receipt = try await DeckholdSocket.send(path: mac.socket(s), pieces: keys) } catch {
            feedSessions.gate.unlock(key)
            throw HostError.from(error)
        }
        feedSessions.gate.unlock(key)
        guard case .delivered = receipt else { throw await macNotRunning(s) }
        // A moment for Claude to take it, then a look: the question gone?
        var cleared = false
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(200))
            guard let l = await mac.liveScreen(s) else { break }
            if (try? adapter.answerKeys(answer, screen: l.text, status: statuses[MacPlace.name]?[s])) == nil { cleared = true; break }
        }
        let who = acting(r)
        let folder = mac.records().sessions[s].map { DisplayPath.tilde($0.workdir) }
        let who_ = adapter.shortName
        let act = "answered \(answer) to \(who_) in \(s)" + (answer == "trust" ? folder.map { " (trusted \($0) for \(who_))" } ?? "" : "")
            + (who == .you ? "" : ", for \(who.words.replacingOccurrences(of: " for you", with: ""))")
        note(MacPlace.name, act + (cleared ? "" : " — its screen still shows the question"))
        DoneForYou.append(store, DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                                 act: act, subject: "@mac/" + s))
        return SessionAnswered(session: s, answer: answer, question: question, cleared: cleared)
    }
}
