import ArgumentParser
import Darwin
import Foundation
import DozableHost

// `doz agent new NAME --from VENDOR:ID` — the CLI only asks; the daemon runs every step (HostCore+AgentFrom). The plan is
// shown (and confirmed) first, the move is accepted against the plan the person saw (`ifPlan`), and then followed to its end
// on a terminal (`--wait`, a countdown while it waits for the agent's turn to end) or left to the daemon (`--no-wait`, the
// default with no terminal; and ALWAYS for an agent moving itself, `--wait` included: its own command is part of its turn,
// which must end first).

struct AgentFromCLI {
    let cmd: BotNew
    var g: GlobalOptions { cmd.g }

    func request() throws -> AgentFromRequest {
        var a = AgentFromRequest(name: cmd.name, from: try resolvedFrom())
        a.place = cmd.place
        a.noFence = cmd.noFence ? true : nil
        // Kept by default (nil): `--keep` insists (refused when you may not keep it), `--no-keep` opts out.
        a.keep = cmd.keep ? true : cmd.noKeep ? false : nil
        a.role = cmd.role
        a.session = cmd.session
        a.command = cmd.command.isEmpty ? nil : cmd.command
        a.now = cmd.now ? true : nil
        a.timeout = cmd.timeout.flatMap(AgentMoveWords.seconds)
        return a
    }

    /// 792 (AD-F3): this command runs in the tool shell of the very conversation it moves (`claude:self`, or its own id).
    static func movesItself(_ conversation: String, from: String?, env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if from?.lowercased() == "claude:self" { return true }
        return env["CLAUDECODE"] == "1" && MacPlace.claudeSessionID(env["CLAUDE_CODE_SESSION_ID"]) == conversation
    }

    /// `claude:self` is the conversation of the Claude Code whose tool shell runs this command.
    func resolvedFrom() throws -> String? {
        guard let f = cmd.from else { return nil }
        guard f.lowercased() == "claude:self" else { return f }
        let env = ProcessInfo.processInfo.environment
        guard env["CLAUDECODE"] == "1", let id = MacPlace.claudeSessionID(env["CLAUDE_CODE_SESSION_ID"]) else {
            throw fail(HostError(.usage, "claude:self names the conversation of the Claude Code that runs this command — this is not run from one (give claude:ID)"), g)
        }
        return "claude:" + id
    }

    func run() async throws {
        if cmd.cancel {
            var a = AgentFromRequest(name: cmd.name)
            a.move = cmd.name
            var r = HostRequest(.agentMoveCancel)
            r.agentFrom = a
            let m = try decode(try call(r, g), AgentMove.self, g)
            if g.json { Out.json(m); return }
            Out.stdout("\(m.words())\n")
            return
        }
        if let p = cmd.agent, !["claude-code", "claude"].contains(p.lowercased()) {
            throw fail(HostError(.usage, "--program \(p) contradicts --from: a claude: conversation runs claude-code"), g)
        }
        var a = try request()
        var pr = HostRequest(.agentFromPlan)
        pr.agentFrom = a
        let plan = try decode(try await query(pr, g), AgentFromPlan.self, g)
        if cmd.dryRun {
            if g.json { Out.json(plan) } else { Out.stdout(Self.words(plan)) }
            return
        }
        let terminal = isatty(STDIN_FILENO) == 1 && isatty(STDOUT_FILENO) == 1
        if !g.json { Out.stdout(Self.words(plan)) }
        try botConfirm("Move conversation \(plan.conversation) into Dozable as \(plan.agent) (No fence — it acts as you)?", yes: cmd.yes, g)
        a.ifPlan = plan.sha
        var r = HostRequest(.agentFrom)
        r.agentFrom = a
        let acc = try decode(try call(r, g), AgentMoveAccepted.self, g)
        if let w = acc.warning { Out.stderr(w + "\n") }
        // 792 (AD-F3): with no terminal it returns once accepted (a script, an agent's tool shell); `--wait` follows anyway —
        // except an agent moving ITSELF: its own command is part of its turn, which must end before the move goes on, so it
        // always returns at once (following would wait out the timeout on itself), and says so.
        let selfMove = Self.movesItself(plan.conversation, from: cmd.from)
        let follow = (cmd.wait ?? terminal) && !selfMove
        if selfMove, cmd.wait == true, !g.json {
            Out.stderr("--wait: an agent moving itself returns once the move is accepted — its turn must end first (\(CommandName.current) agent show \(plan.agent) follows it)\n")
        }
        guard follow else {
            if g.json { Out.json(acc); return }
            Out.stdout("Accepted: \(plan.agent) moves into Dozable " + (plan.running ? "when this turn ends" : "now")
                       + (plan.keep ? " and is kept running" : plan.keepRefused != nil ? ", not kept running (the note above says who may keep it)" : ", not kept running")
                       + " (\(CommandName.current) agent show \(plan.agent) follows it)\n")
            return
        }
        let end = try await followMove(acc.move.id)
        if g.json { Out.json(end) } else { Out.stdout(Self.outcome(end)) }
        switch end.state {
        case .done: return
        case .cancelled: throw ExitCode(ExitCodes.notPossibleNow)
        default: throw ExitCode(ExitCodes.failed)
        }
    }

    /// Poll the move until it ends; a countdown line every 10 s while it waits (none with --quiet-wait or --json).
    func followMove(_ id: String) async throws -> AgentMove {
        var lastLine = Date.distantPast
        var lastState: AgentMove.State?
        while true {
            var a = AgentFromRequest(name: cmd.name)
            a.move = id
            var r = HostRequest(.agentMoveShow)
            r.agentFrom = a
            let m = try decode(try await query(r, g), AgentMove.self, g)
            if m.state.finished { return m }
            if !g.json, !g.quiet {
                if m.state == .waitingIdle {
                    if !cmd.quietWait, Date().timeIntervalSince(lastLine) >= 10 { Out.stderr(m.words() + "\n"); lastLine = Date() }
                } else if m.state != lastState {
                    Out.stderr(m.words() + "…\n")
                }
            }
            lastState = m.state
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    /// The plan as a person reads it.
    static func words(_ p: AgentFromPlan) -> String {
        var s = "\(p.binds ? "Bind the agent" : "Make the agent") \(p.agent) from \(p.vendor) conversation \(p.conversation)\n"
        if let src = p.source {
            s += "  it runs now    pid \(src.pid)" + (src.tty.map { " in " + ($0 as NSString).lastPathComponent } ?? "") + " — \(p.idle)\n"
        } else {
            s += "  it runs now    nothing — Dozable starts it, resuming the conversation\n"
        }
        s += "  as             @mac/\(p.session) · \(p.fence) · \(p.keep ? "kept running (restarted when it dies, resumed at login)" : "not kept running")\n"
        s += "  folder         \(DisplayPath.tilde(p.folder))\n"
        s += "  command        \(p.command.joined(separator: " "))\n"
        if let n = p.displayName { s += "  its name       \(n)\n" }
        s += "  Remote Control \(p.remoteControl)\n"
        if !p.carried.isEmpty { s += "  carried        \(p.carried.count) variables of its environment (\(p.carried.prefix(6).joined(separator: ", "))\(p.carried.count > 6 ? ", …" : ""))\n" }
        if !p.dropped.isEmpty { s += "  dropped        the terminal's own: \(p.dropped.joined(separator: ", "))\n" }
        if !p.added.isEmpty { s += "  added          \(p.added.joined(separator: ", "))\n" }
        s += "  it keeps       \(p.restores.joined(separator: ", "))\n"
        for l in p.lost { s += "  it loses       \(l)\n" }
        if !p.firstSteps.isEmpty {
            s += "Make these services and schedules first:\n"
            for l in p.firstSteps { s += "  \(l)\n" }
        }
        for n in p.notes { s += "note: \(n)\n" }
        return s
    }

    static func outcome(_ m: AgentMove) -> String {
        var s = m.words() + "\n"
        if let h = m.outcome?.handCommand { s += "To run it by hand: \(h)\n" }
        return s
    }
}
