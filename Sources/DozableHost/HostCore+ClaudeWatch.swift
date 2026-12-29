import DozableChat
import DozableKit
import Foundation

/// 790c: one Claude Code agent's watch — what its screen said last, its marks, its nudges.
struct ClaudeWatchState: Sendable {
    /// The program run it is for (the record's `openedAt`: a restart is a new run).
    var openedAt: Date
    var nudges = RemoteControlNudge.History()
    var marks: [String] = []
    /// The account error its screen shows (nil: none), and the Mac login's state then.
    var account: String?
    var loginLabelAtTrouble: String?
    /// The question Claude asks on screen (F9: the bypass question) — nil: none.
    var question: String?
    var lastNudge: Date?
}

// 790c: Claude Code agents on this Mac, watched by their screens (docs/engineering/sessions.md, "Watching Claude Code").
//
//   · every few seconds, each running Claude Code agent of THIS store's records: its live screen's bottom rows read
//     (`ClaudeScreenSignals`, pure) — nothing typed, nothing answered;
//   · Remote Control: an agent started with `--remote-control` whose screen says it did not come back after a restart, or
//     dropped (the owner's `/login` elsewhere does that, with no restart), gets `/remote-control` typed — only when its
//     screen is idle (an empty prompt, no spinner; never time since output), only after the minutes a resumed
//     conversation needs, once per run for "did not come back", at most once in 10 minutes and 3 an hour for "dropped",
//     each said (`mac.remote_control`: reconnect | off);
//   · account trouble is ONLY an error on its screen (expired, spent, refused — never a switch): a kept agent then waits
//     for you (never retried), on this Mac's Needs you and the accounts feed; it clears when the error leaves its screen,
//     when the Mac's login turns good, or when you restart it;
//   · its footer's "bypass permissions on" is recorded (`bypassFrom`: its settings, else its screen) — the consent rule
//     then applies to it (F6);
//   · Claude's trust question is a mark, never answered; "login expires in N days" a mark.
extension HostCore {
    /// The watch's settle time after a (re)start, and its interval (guarded seams for the tests).
    nonisolated var claudeWatchGrace: TimeInterval {
        let env = mac.hostEnvironment
        if TestSafety.guarded(env), let v = env["DOZ_TEST_CLAUDE_WATCH_GRACE"].flatMap(Double.init) { return v }
        return 180
    }
    nonisolated var claudeWatchInterval: TimeInterval {
        let env = mac.hostEnvironment
        if TestSafety.guarded(env), let v = env["DOZ_TEST_CLAUDE_WATCH_INTERVAL"].flatMap(Double.init), v > 0 { return v }
        return 5
    }

    public nonisolated func runClaudeWatch() async {
        try? await Task.sleep(for: .seconds(3))
        while !Task.isCancelled {
            await claudeWatchOnce()
            try? await Task.sleep(for: .milliseconds(Int(claudeWatchInterval * 1000)))
        }
    }

    func claudeWatchOnce(now: Date = Date()) async {
        guard !readOnly, !handingOver else { return }
        let recs = mac.records().sessions
        for s in claudeWatch.keys where recs[s] == nil { claudeWatch[s] = nil }
        let mode = DozableSettings.load().string(SettingKey.macRemoteControl) ?? "reconnect"
        for (s, rec) in recs.sorted(by: { $0.key < $1.key }) where MacPlace.isClaude(rec.argv) {
            guard await mac.isRunning(s), let screen = await mac.liveScreen(s) else { continue }
            var st = claudeWatch[s] ?? ClaudeWatchState(openedAt: rec.openedAt)
            if st.openedAt != rec.openedAt { st = ClaudeWatchState(openedAt: rec.openedAt) }
            // 791 (S-F1): a suggestion in its prompt box (dim) is an empty box — read from the cells when it holds text.
            let r = ClaudeScreenSignals.read(screen.text, grid: await claudePromptGrid(MacPlace.name, s, text: screen.text))
            let settled = now.timeIntervalSince(rec.openedAt) >= claudeWatchGrace
            // F6: bypass seen on its screen, its command saying nothing of it.
            if r.bypassOn, rec.bypassFrom == nil, ClaudePermissionMode.commandMode(rec.argv) == nil {
                let eff = effectiveMode(rec)
                let from = eff.from == "settings" ? "settings" : "screen"
                await mac.updateRecord(s) { $0.bypassFrom = from }
                await writeHeldInboxes()   // 807: its inbox lines are attested from now
                note(MacPlace.name, "session \(s) on this Mac runs with its permissions bypassed (from its \(from)) — the consent rule applies to it")
            }
            // Account trouble: an error on its screen, after the minutes a resume needs.
            let label = watchers["mac"]?.state.label
            if settled, let t = r.accountTrouble, st.account == nil {
                st.account = t
                st.loginLabelAtTrouble = label
                await claudeAccountTrouble(s, rec, words: t)
            } else if st.account != nil, r.accountTrouble == nil || (label == "ok" && st.loginLabelAtTrouble != "ok") {
                st.account = nil
                await claudeAccountCleared(s, why: r.accountTrouble == nil ? "the error left its screen" : "this Mac's Claude login is good again")
            }
            // F9: a question Claude asks at its start (never answered): a kept agent waits for you.
            if let q = r.question, st.question == nil {
                st.question = q
                await claudeQuestion(s, rec, words: q)
            } else if st.question != nil, r.question == nil {
                st.question = nil
                if mac.records().sessions[s]?.keep?.waiting == "question" {
                    await mac.updateRecord(s) { $0.keep?.waiting = nil; $0.keep?.waitingWhy = nil }
                    note(MacPlace.name, "session \(s) on this Mac: its question was answered — kept running again")
                }
            }
            // Remote Control.
            // 928: asked by its command, or by `agent.claude_remote_control` at its start (what it was LAUNCHED with).
            let asked = AgentHousekeeping.asksRemoteControl(rec.argv) || rec.remoteControlAtStart == true
            switch RemoteControlNudge.decide(r, mode: mode, asked: asked, settled: settled, history: st.nudges, now: now) {
            case .send(let why):
                if await feedType(AgentPlace(mac: true, session: s), "/remote-control") {
                    st.nudges = RemoteControlNudge.sent(st.nudges, now: now)
                    st.lastNudge = now
                    await claudeNudged(s, rec, why: why)
                }
            case .wait, .none:
                break
            }
            st.marks = Self.claudeMarks(r, st, now: now, session: s)
            claudeWatch[s] = st
        }
    }

    /// Its marks, in words.
    /// 792: each question names its two answers — in the agent, or the answer verb (an explicit command; never automatic).
    static func claudeMarks(_ r: ClaudeScreenSignals.Read, _ st: ClaudeWatchState, now: Date, session s: String = "S") -> [String] {
        var m: [String] = []
        let answer = { (w: String) in "\(CommandName.current) sessions answer @mac \(s) \(w)" }
        if let t = st.account { m.append("waiting for you: " + t) }
        if let d = r.loginExpiresInDays { m.append("Claude's login expires in \(d) day\(d == 1 ? "" : "s") — sign in again on the Mac before then") }
        if r.trustPrompt { m.append("asks whether to trust its folder — answer it in the agent, or \(answer("trust"))") }
        if r.bypassQuestion { m.append("waiting for you: Claude asks you to accept bypass permissions — answer it in the agent, or \(answer("bypass"))") }
        if r.securityNotes { m.append("waiting for you: Claude shows its first-run security notes — press Enter in the agent, or \(answer("continue"))") }
        if r.rcPolicyOff { m.append("Remote Control turned off by its organisation") }
        else if r.rcDropped { m.append("Remote Control disconnected") }
        else if r.rcUnavailable { m.append("Remote Control did not come back") }
        if let at = st.lastNudge {
            m.append("Remote Control turned back on \(SharedDateFormats.string(at, format: "HH:mm"))")
        }
        return m
    }

    /// F9: Claude asks a question at its start: a kept agent waits for you (Dozable never answers); you are told.
    func claudeQuestion(_ s: String, _ rec: MacSessionRecord, words: String) async {
        let why = "waiting for you: " + words + " — answer it in the agent"
        if rec.keep?.active == true {
            await mac.updateRecord(s) { $0.keep?.waiting = "question"; $0.keep?.waitingWhy = why }
        }
        note(MacPlace.name, "session \(s) on this Mac: \(words) — Dozable never answers it")
        await keeperNeedsYou(s, kind: "claude.question", title: "\(s) needs you: \(words)",
                             text: "Answer it in the agent (\(CommandName.current) attach @mac \(s)); Dozable never answers it."
                                 + (rec.fence != nil ? " A Fenced agent's home is fresh at each start, so Claude asks again each time." : ""))
    }

    /// An account error on its screen: a kept agent waits for you (never retried); you are told.
    func claudeAccountTrouble(_ s: String, _ rec: MacSessionRecord, words: String) async {
        if rec.keep?.active == true {
            await mac.updateRecord(s) { $0.keep?.waiting = "account"; $0.keep?.waitingWhy = "waiting for you: " + words }
        }
        note(MacPlace.name, "session \(s) on this Mac shows account trouble: \(words) — it is not restarted for it")
        await keeperNeedsYou(s, kind: "account.trouble", title: "\(s) needs you: its account", text: words + " — it is not restarted for this; restart it once it is fixed")
        if let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) {
            let notice = ChatNotice(kind: "account.trouble", severity: "critical", subject: ChatNoticeSubject(type: "identity", name: name),
                                    source: ChatNoticeSource(name: "this Mac", log: "accounts"),
                                    text: "Its screen says \(words). It waits for you; Dozable does not restart it for this.",
                                    action: ChatNoticeAction(label: "Check", command: "doz", args: ["account", "ls"]),
                                    dedupe: "account.trouble:\(name)", title: "\(name) needs you: its account")
            _ = try? await postFeedNotice(w, feed: "accounts", notice: notice)
        }
    }

    func claudeAccountCleared(_ s: String, why: String) async {
        guard mac.records().sessions[s]?.keep?.waiting == "account" else { return }
        await mac.updateRecord(s) { $0.keep?.waiting = nil; $0.keep?.waitingWhy = nil }
        note(MacPlace.name, "session \(s) on this Mac: its account trouble is over (\(why)) — kept running again")
    }

    /// `/remote-control` was typed: said.
    func claudeNudged(_ s: String, _ rec: MacSessionRecord, why: String) async {
        note(MacPlace.name, "session \(s) on this Mac: \(why) — /remote-control typed (it was idle)")
        if let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) {
            let notice = ChatNotice(kind: "health.remote-control", severity: "info", subject: ChatNoticeSubject(type: "identity", name: name),
                                    source: ChatNoticeSource(name: "this Mac", log: "health"),
                                    text: "\(why): Dozable typed /remote-control into it while it was idle, so your phone can reach it again.",
                                    action: ChatNoticeAction(label: "See", command: "doz", args: ["workspace", "state", w]),
                                    dedupe: "health.remote-control:\(name):" + chatNewID(), title: "Remote Control turned back on for \(name)")
            _ = try? await postFeedNotice(w, feed: "health", notice: notice)
        } else {
            await keeperNeedsYou(s, kind: "remote-control.nudged", title: "Remote Control turned back on for \(s)", text: why + ": /remote-control was typed while it was idle")
        }
    }
}
