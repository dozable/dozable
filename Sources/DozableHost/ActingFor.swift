import Foundation

// 791m — who acts (principle 11, "a trusted agent acts as you"; changes/791 .03, the consent model). Trust is the thing a
// person decides; everything else follows from who acts:
//
//   · you — a request with no agent token (your terminal, this Mac's browser): everything;
//   · an agent that runs as you (No fence) — to Dozable it IS you (a request on your socket); recorded under its name when
//     known: a Dozable-held session whose Claude Code conversation matches the tool shell's `CLAUDE_CODE_SESSION_ID`, else
//     "a Claude Code agent (session …)". With `trust.agents_act_as_you` off it counts as any other agent for what a
//     person would otherwise be asked;
//   · a trusted agent — its token (the relay, `--as`) and the `superadmin` role: everything you can, recorded under its name;
//   · any other agent — its token: it keeps agents no more powerful than itself, never a No-fence or bypassed one;
//   · the keeper and the login item never decide; they carry out what was decided.
//
// The marker a CLI sends (`RequestActor`) is only RECORDED: it never widens anything (a request with no `actAs` is the
// owner's whatever it says), and Dozable cannot prove a person from a program — a terminal is not proof of one.

/// What the CLI knows of who runs it — Claude Code marks its tool shells (`CLAUDECODE=1`, its conversation's id in
/// `CLAUDE_CODE_SESSION_ID`). Additive on the wire.
public struct RequestActor: Codable, Equatable, Sendable {
    public var claudeCode: Bool?
    /// The Claude Code conversation whose tool shell sent it (a UUID), when it said one.
    public var claudeSession: String?
    /// `browser`: this Mac's dashboard sent it on a person's click.
    public var from: String?
    public init(claudeCode: Bool? = nil, claudeSession: String? = nil, from: String? = nil) {
        self.claudeCode = claudeCode; self.claudeSession = claudeSession; self.from = from
    }

    /// The marker in `env` (nil: none — a person, or a script).
    public static func fromEnvironment(_ env: [String: String]) -> RequestActor? {
        guard env["CLAUDECODE"] == "1" else { return nil }
        return RequestActor(claudeCode: true, claudeSession: MacPlace.claudeSessionID(env["CLAUDE_CODE_SESSION_ID"]))
    }
}

/// Who acts, as the daemon resolved it (pure words — `ActingForTests`).
public enum Acting: Equatable, Sendable {
    case you
    /// A Dozable-held agent that runs as you (No fence), found by its conversation: its session's or workspace agent's name.
    case runsAsYou(String)
    /// A Claude Code agent Dozable does not hold (a terminal session), by its conversation's id.
    case claudeCode(String?)
    /// An agent by its own token: its workspace and name, and whether it is trusted (`superadmin`).
    case agent(workspace: String, name: String, trusted: Bool)

    /// "you", "gm for you", "a Claude Code agent (session 1a2b3c4d) for you", "diag (trusted) for you", "ed of town".
    public var words: String {
        switch self {
        case .you: return "you"
        case .runsAsYou(let n): return "\(n) for you"
        case .claudeCode(let id): return "a Claude Code agent" + (id.map { " (session \($0.prefix(8)))" } ?? "") + " for you"
        case .agent(let w, let n, let trusted): return trusted ? "\(n) (trusted) for you" : "\(n) of \(w)"
        }
    }

    /// An agent acted (anything but you yourself) — what goes in Done for you.
    public var isAgent: Bool { self != .you }

    /// It counts as you for what a person would otherwise be asked (rule 2's ceiling): you, an agent that runs as you while
    /// `trust.agents_act_as_you` is on, a trusted agent.
    public func actsAsYou(agentsActAsYou: Bool) -> Bool {
        switch self {
        case .you: return true
        case .runsAsYou, .claudeCode: return agentsActAsYou
        case .agent(_, _, let trusted): return trusted
        }
    }
}

public enum ActingFor {
    /// The setting `trust.agents_act_as_you` (on by default — the owner's ruling).
    public static func agentsActAsYou(_ env: [String: String]) -> Bool {
        DozableSettings.load(environment: env).bool(SettingKey.agentsActAsYou)
    }

    /// Rule 2 (pure): why `who` may not keep an agent that runs as `fenced`/`bypass` (nil: it may). An agent that is not
    /// trusted keeps only a Fenced agent (a Sandbox's is refused elsewhere); a No-fence one — and one that bypasses its
    /// permissions — only someone who could start it so: you, an agent that runs as you, a trusted agent.
    public static func keepRefusal(_ who: Acting, agent: String, fenced: Bool, bypass: Bool, agentsActAsYou: Bool) -> String? {
        if fenced && !bypass { return nil }
        if who.actsAsYou(agentsActAsYou: agentsActAsYou) { return nil }
        let what = fenced ? "it bypasses its permissions" : (bypass ? "it runs with No fence and bypasses its permissions" : "it runs with No fence")
        let byWhom: String
        switch who {
        case .agent(_, let n, _): byWhom = n
        default: byWhom = "an agent acting as you (trust.agents_act_as_you is off)"
        }
        return "\(byWhom) may not keep \(agent): \(what) — only you, an agent that runs as you, or a trusted agent (superadmin) may keep it"
    }

    /// 803 — rule 2 (pure): why `who` may not turn ON a workspace's `workerBypass` (nil: it may) — its No-fence Claude Code
    /// workers would start with their permissions bypassed, acting as you with nothing asked. The same ceiling as keeping a
    /// No-fence or bypassed agent (`keepRefusal`): you, an agent that runs as you while `trust.agents_act_as_you` is on, a
    /// trusted agent. Turning it OFF narrows: anyone allowed to edit the workspace may (never asked here).
    public static func workerBypassRefusal(_ who: Acting, workspace: String, agentsActAsYou: Bool) -> String? {
        if who.actsAsYou(agentsActAsYou: agentsActAsYou) { return nil }
        let byWhom: String
        switch who {
        case .agent(_, let n, _): byWhom = n
        default: byWhom = "an agent acting as you (trust.agents_act_as_you is off)"
        }
        return "\(byWhom) may not make \(workspace)'s No-fence workers bypass their permissions: they act as you — only you, an agent that runs as you, or a trusted agent (superadmin) may"
    }

    /// 928 — rule 2 (pure): why `who` may not restart session `agent` with the built-in's own flags (`doz hold agy
    /// --restart-built-in`: its permissions bypassed from then on) — nil: it may. The same ceiling as keeping a bypassed agent
    /// (`keepRefusal` with the bypass): you, an agent that runs as you while `trust.agents_act_as_you` is on, a trusted agent.
    public static func builtInRefusal(_ who: Acting, agent: String, fenced: Bool, agentsActAsYou: Bool) -> String? {
        if who.actsAsYou(agentsActAsYou: agentsActAsYou) { return nil }
        let what = fenced ? "it would bypass its permissions" : "it runs with No fence and would bypass its permissions"
        let byWhom: String
        switch who {
        case .agent(_, let n, _): byWhom = n
        default: byWhom = "an agent acting as you (trust.agents_act_as_you is off)"
        }
        return "\(byWhom) may not restart \(agent) with the built-in's own flags: \(what) — only you, an agent that runs as you, or a trusted agent (superadmin) may"
    }

    /// 928 (rule 3): a kept session restarted with the built-in's own flags stays kept only when YOU did it — its keep is
    /// saved again for the new command before it ends; by anyone else (an agent, even one rule 2 allows) it became more
    /// powerful than it was kept for, so "kept" is cleared after the restart and said in Needs you.
    public static func builtInKeepsKeep(_ who: Acting) -> Bool { who == .you }

    /// What stays a person's (rule 5): making an agent trusted or untrusted, and the switch. nil: `who` may.
    public static func personOnlyRefusal(_ who: Acting, what: String) -> String? {
        guard who != .you else { return nil }
        return "only you, a person, may \(what) — never an agent (\(who.words)). Dozable can't tell a person from a program "
            + "on your own socket except by Claude Code's marker; run it yourself, outside an agent's shell"
    }

    /// Making an agent trusted (`superadmin`) or untrusted (pure). nil: `who` may. Rule 5 keeps it a person's — but a No-fence
    /// agent on your socket IS you to Dozable (791.03; the reconciled groups design, G8): "by you only" can't be enforced
    /// against one, so one Claude Code marks is allowed while `trust.agents_act_as_you` is on and recorded under its name
    /// ("gm for you"), never as plainly yours. An agent with a token of its own — trusted or not — never.
    public static func trustedRoleRefusal(_ who: Acting, agentsActAsYou: Bool) -> String? {
        switch who {
        case .you: return nil
        case .runsAsYou, .claudeCode:
            return agentsActAsYou ? nil : (personOnlyRefusal(who, what: "make an agent trusted (superadmin) or take it away") ?? "")
                + " (trust.agents_act_as_you is off)"
        case .agent:
            return personOnlyRefusal(who, what: "make an agent trusted (superadmin) or take it away")
        }
    }

    /// Rule 3 (pure): why a kept agent's command is MORE powerful than the one it was kept for (nil: it is not) — a looser
    /// fence, a bypass it did not have, another program, another folder. A model, a name, a resume or a flag that narrows it
    /// never voids it.
    public static func raised(from kept: StartConsent.Command, to now: StartConsent.Command) -> String? {
        var what: [String] = []
        if kept.fence == "fenced", now.fence != "fenced" { what.append("it now runs with No fence") }
        if kept.permissionMode != "bypassPermissions", now.permissionMode == "bypassPermissions" { what.append("it now bypasses its permissions") }
        if kept.program != now.program { what.append("it runs another program (\(now.program))") }
        if kept.folder != now.folder { what.append("it runs in another folder (\(DisplayPath.tilde(now.folder)))") }
        return what.isEmpty ? nil : what.joined(separator: ", ")
    }
}
