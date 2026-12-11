import Foundation

// 791m: an agent's health in one row — what a manager (or you) reads to look after a worker: its state, whether it is kept
// (or waits for consent), its restarts and last exit, the last line it left, what its last restart lost, its conversation
// (id and display name), what it waits for and why, and the fix — the exact command. `doz worker status W NAME`, `doz worker
// ls W --health` (problems first), `doz sessions status @mac NAME`; read-only (`agent-status`). Pure but for its inputs:
// `AgentStatusTests`.

public struct AgentStatus: Codable, Equatable, Sendable {
    /// The workspace's agent's name, or the session's for a loose agent.
    public var name: String
    public var workspace: String?
    public var role: String?
    /// `mac:SESSION` or `sandbox:NAME`.
    public var place: String
    /// `running`, `restarting`, `stopped-restarting`, `waiting`, `exited`, `ended-by-you`, `ended`, `gone`, `old-login`,
    /// `in-a-sandbox`.
    public var state: String
    /// A problem a manager should act on (or escalate): every state but `running` and `in-a-sandbox`.
    public var problem: Bool
    public var kept: Bool
    /// The keeper's words (`kept · restarted 2× (last 09:02, after exit 137)`).
    public var keep: String?
    public var restarts: Int?
    public var lastExit: Int32?
    public var lastExitAt: Date?
    public var lastLine: String?
    public var lost: String?
    /// The conversation its Claude Code holds (its id) and its display name (`--name` in its command).
    public var conversation: String?
    public var displayName: String?
    /// What it waits for (`consent`, `login`, `account`, `question`, `paused`) and why, in words.
    public var waiting: String?
    public var waitingWhy: String?
    /// Who must act: `manager` (it can: restart, resume) or `owner` (consent, a login, an account, Claude's own dialogs).
    public var who: String?
    /// The fix: one line with the exact command.
    public var fix: String?
    public var pid: Int?
    /// 859: what it needs from a person now (`SessionAttention`; nil: its program reports no status).
    public var attention: SessionAttention?
}

public struct AgentStatusList: Codable, Equatable, Sendable {
    public var agents: [AgentStatus]
    public init(agents: [AgentStatus]) { self.agents = agents }
}

/// `agent-status`'s question: a workspace's agents (one, or all), or one loose session on this Mac.
public struct AgentStatusQuery: Codable, Equatable, Sendable {
    public var workspace: String?
    public var agent: String?
    public var session: String?
    public init(workspace: String? = nil, agent: String? = nil, session: String? = nil) {
        self.workspace = workspace; self.agent = agent; self.session = session
    }
}

public enum AgentStatusRules {
    /// The display name in a recorded command (`--name X` or `--name=X`; nil: none).
    public static func displayName(_ argv: [String]) -> String? {
        for (i, a) in argv.enumerated() {
            if a == "--name", i + 1 < argv.count { return argv[i + 1] }
            if a.hasPrefix("--name=") { return String(a.dropFirst(7)) }
        }
        return nil
    }

    /// One agent on this Mac, from its row and its record (nil `row`: not running and not listed).
    public static func status(name: String, workspace: String?, role: String?, session: String, row: SessionRow?, record: MacSessionRecord?,
                              command: String) -> AgentStatus {
        let k = record?.keep
        var state: String
        if row?.oldLogin == true { state = "old-login" }
        else if let row, !row.ended, row.gone != true { state = "running" }
        else if let k { state = k.state == "kept" ? (row?.gone == true ? "gone" : "ended") : k.state }
        else { state = row?.gone == true || row == nil ? "gone" : "ended" }
        if state == "running", k?.state == "waiting" { state = "waiting" }
        var s = AgentStatus(name: name, workspace: workspace, role: role, place: "mac:" + session, state: state,
                            problem: state != "running", kept: k != nil)
        s.keep = k.map { MacKeepRow($0).words() }
        s.restarts = k?.total
        s.lastExit = k?.lastExit ?? row?.exitCode
        s.lastExitAt = k?.lastExitAt
        s.lastLine = k?.lastLine
        s.lost = k?.lost
        s.conversation = record?.claudeSessionID
        s.displayName = displayName(record?.argv ?? row?.argv ?? [])
        s.waiting = k?.waiting
        s.waitingWhy = k?.waitingWhy
        s.pid = state == "running" ? row?.pid : nil
        s.attention = row?.status?.attention
        let restart = "\(command) sessions restart @mac \(session)"
        switch state {
        case "running":
            break
        case "restarting":
            s.who = "manager"; s.fix = "nothing yet: the keeper restarts it" + (k?.nextAt.map { " at " + clock($0) } ?? "")
        case "stopped-restarting":
            s.who = "manager"; s.fix = "read why it keeps dying (\(command) sessions screen @mac \(session)), then restart it once: \(restart)"
        case "waiting":
            switch k?.waiting {
            case "consent":
                s.who = "owner"; s.fix = k?.waitingWhy ?? "it needs your consent: \(StartConsent.agreeCommand(MacPlace.name + "/" + session, command: command))"
            case "paused":
                s.who = "manager"; s.fix = "nothing: it is paused for a deploy"
            case "login":
                s.who = "owner"; s.fix = "a daemon from your login starts it: log in on this Mac (or \(command) daemon restart from your login)"
            default:
                s.who = "owner"; s.fix = "it waits for you (\(k?.waitingWhy ?? k?.waiting ?? "")) — \(command) sessions screen @mac \(session)"
            }
        case "old-login":
            s.who = "manager"; s.fix = "left in a login that ended: the daemon's login start resumes it; if it has not, \(restart)"
        case "ended-by-you":
            s.who = "manager"; s.fix = "ended on purpose — start it again if it should run: \(restart)"
        default:
            s.who = "manager"
            s.fix = (record?.claudeSessionID != nil ? "restart it (its conversation is resumed): " : "restart it: ") + restart
        }
        return s
    }

    /// Problems first (then by name).
    public static func ordered(_ list: [AgentStatus]) -> [AgentStatus] {
        list.sorted { a, b in a.problem != b.problem ? a.problem : (a.workspace ?? "", a.name) < (b.workspace ?? "", b.name) }
    }

    /// A row for a person: `ed  stopped-restarting  kept · …  last line: …  fix: …`.
    public static func line(_ s: AgentStatus) -> String {
        var t = "\(s.name)  \(s.state)"
        if let k = s.keep { t += "  \(k)" } else if !s.kept, s.place.hasPrefix("mac:") { t += "  not kept" }
        if let c = s.conversation { t += "  conversation \(c.prefix(8))" + (s.displayName.map { " (\($0))" } ?? "") }
        return t
    }

    /// Everything, one fact a line (`doz worker status`).
    public static func detail(_ s: AgentStatus) -> String {
        var out = ["\(s.name)\(s.workspace.map { " of \($0)" } ?? "") — \(s.state)", "  place: \(s.place)"]
        out.append("  kept: " + (s.keep ?? (s.kept ? "yes" : "no")))
        if let r = s.restarts, r > 0 { out.append("  restarts: \(r)") }
        if let e = s.lastExit { out.append("  last exit: \(e)" + (s.lastExitAt.map { " at " + clock($0) } ?? "")) }
        if let l = s.lastLine { out.append("  last line: \(l)") }
        if let l = s.lost { out.append("  lost: \(l)") }
        if let c = s.conversation { out.append("  conversation: \(c)" + (s.displayName.map { " (display name \($0))" } ?? "")) }
        if let w = s.waiting { out.append("  waiting for: \(w)" + (s.waitingWhy.map { " — \($0)" } ?? "")) }
        if let a = s.attention { out.append("  attention: " + attentionLine(a)) }
        if let f = s.fix { out.append("  fix (\(s.who ?? "manager")): \(f)") }
        return out.joined(separator: "\n")
    }

    /// 859: "waiting on you (question) for 2m", "your turn for 12s", "working", "idle".
    public static func attentionLine(_ a: SessionAttention, now: Date = Date()) -> String {
        let words: String
        switch a.state {
        case .waiting: words = "waiting on you" + (a.reason.map { " (\(SessionAttention.reasonWord($0)))" } ?? "")
        case .yourTurn: words = a.error == true ? "stopped with an error" : "your turn"
        case .working, .idle: return a.words
        }
        return words + " for " + span(now.timeIntervalSince(a.since))
    }

    /// A short span: 12s, 2m, 3h, 2d.
    public static func span(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }

    static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }
}

extension HostCore {
    /// `agent-status` (read-only; in-process with no daemon): a workspace's agents (problems first), one of them, or a
    /// loose session on this Mac.
    func agentStatus(_ q: AgentStatusQuery) async throws -> AgentStatusList {
        let rows = Dictionary(await macRows().map { ($0.name, $0) }) { a, _ in a }
        let recs = mac.records().sessions
        let cmd = CommandName.current
        if let w = q.workspace {
            let rec = try workspaceRecord(w)
            var out: [AgentStatus] = []
            for a in rec.agents where a.endedAt == nil && a.retiredAt == nil {
                if let only = q.agent, a.name != only { continue }
                if a.place.mac == true, let s = a.place.session {
                    out.append(AgentStatusRules.status(name: a.name, workspace: w, role: a.role, session: s, row: rows[s], record: recs[s], command: cmd))
                } else if let sb = a.place.sandbox {
                    out.append(AgentStatus(name: a.name, workspace: w, role: a.role, place: "sandbox:" + sb, state: "in-a-sandbox", problem: false, kept: false))
                }
            }
            if let only = q.agent, out.isEmpty { throw HostError(.notFound, "\(w) has no agent \(only) (\(cmd) worker ls \(w))") }
            return AgentStatusList(agents: AgentStatusRules.ordered(out))
        }
        guard let s = q.session else { throw HostError(.invalid, "whose status? --in W [NAME], or @mac SESSION") }
        try MacPlace.validateSessionName(s)
        guard rows[s] != nil || recs[s] != nil else { throw HostError(.notFound, "no session \(s) on this Mac (\(cmd) sessions @mac)") }
        let ws = workspaces.membership()["mac:" + s]
        let name = ws.flatMap { workspaceAgentName($0, session: s) } ?? s
        return AgentStatusList(agents: [AgentStatusRules.status(name: name, workspace: ws, role: nil, session: s, row: rows[s], record: recs[s], command: cmd)])
    }
}
