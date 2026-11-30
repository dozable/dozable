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
    /// Pre-trust `workdir` for a No-fence Claude Code agent about to start (`argv`), for `who`. A line for the person, or nil.
    func macPreTrust(session s: String, workdir: String?, argv: [String]?, who: Acting) -> String? {
        // No folder named: never the home folder by default — Claude asks.
        guard let argv, MacPlace.isClaude(argv), let workdir else { return nil }
        let env = mac.hostEnvironment
        guard DozableSettings.load(environment: env).bool(SettingKey.agentPreTrust) else { return nil }
        guard who.actsAsYou(agentsActAsYou: agentsActAsYou) else {
            return "not pre-trusted for Claude: \(who.words) may not start an agent with No fence — Claude asks about the folder"
        }
        guard let file = ClaudeFolderTrust.configFile(env) else { return nil }
        let folder = WorkspaceStore.resolved(workdir)
        switch ClaudeFolderTrust.preTrust(folder: folder, file: file) {
        case .alreadyTrusted:
            return nil
        case .written:
            let act = "pre-trusted \(DisplayPath.tilde(folder)) for Claude, for \(who == .you ? "you" : who.words.replacingOccurrences(of: " for you", with: ""))"
            note(MacPlace.name, "\(s): \(act)")
            DoneForYou.append(store, DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                                     act: act, subject: "@mac/" + s))
            return act
        case .skipped(let why):
            note(MacPlace.name, "\(s): not pre-trusted for Claude — \(why)")
            return "not pre-trusted for Claude: \(why)"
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
        guard let live = await mac.liveScreen(s) else { throw await macNotRunning(s) }
        let before = ClaudeScreenSignals.read(live.text)
        let keys = try ClaudeAnswer.keys(answer, before)
        let question = ClaudeAnswer.showing(before) ?? answer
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
            if (try? ClaudeAnswer.keys(answer, ClaudeScreenSignals.read(l.text))) == nil { cleared = true; break }
        }
        let who = acting(r)
        let folder = mac.records().sessions[s].map { DisplayPath.tilde($0.workdir) }
        let act = "answered \(answer) to Claude in \(s)" + (answer == "trust" ? folder.map { " (trusted \($0) for Claude)" } ?? "" : "")
            + (who == .you ? "" : ", for \(who.words.replacingOccurrences(of: " for you", with: ""))")
        note(MacPlace.name, act + (cleared ? "" : " — its screen still shows the question"))
        DoneForYou.append(store, DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                                 act: act, subject: "@mac/" + s))
        return SessionAnswered(session: s, answer: answer, question: question, cleared: cleared)
    }
}
