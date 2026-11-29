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
