import ArgumentParser
import Foundation
import DozableKit
import DozableHost

/// 790a: a session on this Mac kept running (restarted when it dies), or no longer.
struct SessionsKeep: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "keep",
        abstract: "Keep a session on this Mac running: Dozable restarts its program when it exits or dies, never when it is quiet (\(CommandName.current) sessions keep @mac SESSION).",
        discussion: """
            Any exit restarts it — quitting the program included — after 2 s, then 10 s, 60 s and 300 s for quick deaths in a \
            row (a run of 10 minutes starts the count again). After 5 restarts without such a run it stops restarting and says \
            so; doz sessions restart @mac SESSION starts it again. doz sessions end ends it without a restart; doz sessions \
            unkeep stops keeping it. A kept session keeps the daemon running, and (with doz daemon login-item on) the daemon \
            starting at login. A workspace's agent is kept with doz workspace edit W --keep-agent NAME.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    func run() async throws { try SessionsKeep.send(name, session, keep: true, g) }

    static func send(_ name: String, _ session: String, keep: Bool, _ g: GlobalOptions) throws {
        guard MacPlace.isPlace(name) else {
            throw fail(HostError(.usage, "only a session on this Mac is kept running in this version — \(CommandName.current) sessions \(keep ? "keep" : "unkeep") @mac SESSION"), g)
        }
        if let v = try AgentHealthRelay.act(keep ? "keep" : "unkeep", session: session, g) {
            let got = try decode(v, SessionKept.self, g)
            if g.json { Out.json(got); return }
            Out.stdout("session \(session) on this Mac is \(got.kept ? "kept running" : "no longer kept running")\n")
            if let n = got.notice { Out.stdout("\(n)\n") }
            return
        }
        var r = HostRequest(.sessionKeep, name: name)
        r.session = session
        r.keep = keep
        r.v = HostProtocol.keepVersion          // an older daemon refuses it rather than not keeping it
        let got = try decode(try call(r, g), SessionKept.self, g)
        if g.json { Out.json(got); return }
        Out.stdout(keep ? "session \(session) on this Mac is kept running — restarted when it dies, never when it is quiet\n"
                        : "session \(session) on this Mac is no longer kept running\n")
        if let n = got.notice { Out.stdout("\(n)\n") }
    }
}

struct SessionsUnkeep: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "unkeep",
        abstract: "Stop keeping a session on this Mac running: its program goes on, and is not restarted when it ends (\(CommandName.current) sessions unkeep @mac SESSION).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    func run() async throws { try SessionsKeep.send(name, session, keep: false, g) }
}

/// `doz sessions status @mac NAME`: a loose agent's health (a workspace's agent: its workspace's too).
struct SessionsStatus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status",
        abstract: "A session on this Mac, as a manager looks after it: state, kept, restarts and last exit, its last line, what was lost, its conversation and the fix (\(CommandName.current) sessions status @mac SESSION).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    func run() async throws {
        guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "a session on this Mac: \(CommandName.current) sessions status @mac SESSION"), g) }
        let l = try agentStatusQuery(AgentStatusQuery(session: session), g)
        if g.json { Out.json(l.agents.first); return }
        for s in l.agents { Out.stdout(AgentStatusRules.detail(s) + "\n") }
    }
}

/// 792: answer the question a Claude Code agent's screen SHOWS — the folder trust question, bypass permissions, or its
/// first-run security notes. Only that answer, only when you (or an allowed agent) say so; Dozable never answers by itself.
struct SessionsAnswer: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "answer",
        abstract: "Answer the question an agent's screen shows: for Claude Code trust (its folder), bypass (accept bypass permissions) or continue (its security notes); for Antigravity trust (its folder) — \(CommandName.current) sessions answer @mac SESSION trust.",
        discussion: """
            Only the question that is showing is answered; any other is refused and nothing is typed. Dozable never answers \
            Claude by itself — this is your command (or a trusted agent's, or a manager's with agent.health over that agent). \
            Each answer is recorded in Done for you. A Fenced agent is never asked about its folder.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Argument(help: "trust, bypass or continue.") var answer: String

    func run() async throws {
        guard MacPlace.isPlace(name) else {
            throw fail(HostError(.usage, "only a Claude Code agent on this Mac is answered — \(CommandName.current) sessions answer @mac SESSION trust|bypass|continue"), g)
        }
        try SessionsAnswer.send(session: session, agent: nil, answer: answer, g)
    }

    static func send(session: String?, agent: (workspace: String, name: String)?, answer: String, _ g: GlobalOptions) throws {
        guard VendorAgents.answers.contains(answer) else { throw fail(HostError(.usage, "\(answer): trust, bypass or continue"), g) }
        var extra: [String: Any] = ["answer": answer]
        if let agent, session == nil { extra["agent"] = agent.name; extra["workspace"] = agent.workspace }
        let relayed: JSONValue?
        if let t = AgentHealthRelay.target() {
            var b: [String: Any] = ["action": "answer"]
            if let session { b["session"] = session }
            for (k, v) in extra { b[k] = v }
            relayed = try AgentHealthRelay.call(t, "POST", "/agent/health", b, g)
        } else { relayed = nil }
        let got: SessionAnswered
        if let relayed { got = try decode(relayed, SessionAnswered.self, g) } else {
            guard let s = session else { throw fail(HostError(.notFound, "no session"), g) }
            var r = HostRequest(.sessionAnswer, name: MacPlace.name)
            r.session = s
            r.answer = answer
            got = try decode(try call(r, g), SessionAnswered.self, g)
        }
        if g.json { Out.json(got); return }
        Out.stdout("answered \(got.answer) in \(got.session) (\(got.question))" + (got.cleared ? "" : " — its screen still shows it: look with \(CommandName.current) sessions screen @mac \(got.session)") + "\n")
    }
}
