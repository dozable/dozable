import Foundation

/// 795 (D-F7): which chat participants a Claude Code session Dozable holds on this Mac is the agent of, and which of them
/// must be moved to inbox delivery bound to it — pure (`HeldInboxTests`). Why: a Claude Code session never polls by itself
/// (it acts on what it is handed; a "collect with dozchat receive" in its START is read once), so a worker or manager left on
/// `poll` never reads its rooms. 794 moved only a workspace's or a group's MANAGER at its start; this is every agent, at
/// every (re)open of its session (`HostCore.holdClaudeInboxes`).
public enum HeldInbox {
    /// The participants whose chat token this daemon delivers into session `s` on this Mac, in order, once each: the agent
    /// its record names (791n), the bots of its recorded launch secrets (a fenced session), every agent of a workspace whose
    /// place is `mac:s` (its participant, else its bot, else its name — an anonymous worker is its own participant), and a
    /// group manager whose session is `s`. Ended workers are not.
    public static func participants(session s: String, agent: String?, secrets: [LaunchSecret], workspaces: [WorkspaceRecord],
                                    groups: [GroupRecord]) -> [String] {
        var out: [String] = [], seen = Set<String>()
        func add(_ n: String?) { if let n, !n.isEmpty, seen.insert(n).inserted { out.append(n) } }
        add(agent)
        for x in secrets { add(x.bot) }
        let key = AgentPlace.macSession(s).key
        for w in workspaces {
            for a in w.agents where a.place.key == key && a.endedAt == nil { add(a.participant ?? a.bot ?? a.name) }
        }
        for g in groups where g.manager?.session == s { add(g.manager?.bot) }
        return out
    }

    /// 807: the inbox participants (name, the session it names) whose own session on this Mac runs No-fence with its
    /// permissions bypassed — by its command (`bypassed`) or as seen since (`bypassFrom`: its Claude settings, its screen)
    /// — sorted, once each. A fenced session is never one (it runs `dontAsk`, Claude Code's "prompting" class), nor one with
    /// no record in this store. The chat server attests "bypass" only into these (`ChatServerCore.attestedMode`).
    public static func bypassed(participants: [(name: String, session: String)], records: [String: MacSessionRecord]) -> [String] {
        Array(Set(participants.compactMap { p -> String? in
            guard let r = records[p.session], r.fence == nil, MacPlace.isClaude(r.argv), r.bypassed == true || r.bypassFrom != nil else { return nil }
            return p.name
        })).sorted()
    }

    /// One participant to move: its name and how it was reached (`poll`, or `inbox` naming another session).
    public struct Move: Equatable, Sendable {
        public var name: String
        public var was: String
        public init(name: String, was: String) { self.name = name; self.was = was }
    }

    /// Which of `candidates` move to inbox naming `s`: a `claude-session` participant (never you, never a webhook bot, never
    /// another kind) that polls, or is on inbox naming another session. One on inbox naming `s` already stays.
    public static func moves(session s: String, candidates: [String], directory d: ChatDirectory) -> [Move] {
        candidates.compactMap { n -> Move? in
            guard n != d.human, let p = d.participants.first(where: { $0.name == n }), p.kind == "claude-session" else { return nil }
            switch p.delivery {
            case "poll": return Move(name: n, was: "poll")
            case "inbox": return p.inboxSession == s ? nil : Move(name: n, was: "inbox")
            default: return nil
            }
        }
    }

    /// Whether a worker or manager Dozable is about to start will be reached by inbox once its session opens — what its
    /// START says: a Claude Code program on this Mac (never in a Sandbox), not a webhook bot, not the tests' stub agent.
    public static func willBeReachedByInbox(isolation: ManagerIsolation, agent: String, deliver: String?, stub: Bool) -> Bool {
        isolation != .vm && !stub && deliver != "webhook" && BotKinds.kind(forAgent: agent) == "claude-session"
    }

    /// What is said and logged for a move.
    public static func why(_ m: Move, session s: String) -> String {
        m.was == "poll" ? "a Claude Code session never polls: it is now reached by inbox in its session \(s)"
                        : "its inbox now names the session \(s)"
    }
}
