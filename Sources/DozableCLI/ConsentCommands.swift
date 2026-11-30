import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

/// 790b's standing consent, kept one release as an alias (791m: keeping is consenting): `give` keeps the agent, `revoke`
/// stops keeping it, `ls` lists 790b's consents as they were folded into "kept, by you".
///
///   doz sessions consent @mac S --start-at-login      doz bot consent W/NAME --start-at-login
///   doz sessions consent ls                           doz bot consent ls
///   doz sessions consent revoke @mac S                doz bot consent revoke W/NAME
enum ConsentCLI {
    /// Why this is not a terminal on this Mac (nil: it is): stdin and stdout a terminal, and not over ssh.
    static func notATerminalOnThisMac(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if isatty(STDIN_FILENO) == 0 || isatty(STDOUT_FILENO) == 0 { return "this is not a terminal" }
        if !(env["SSH_CONNECTION"] ?? "").isEmpty || !(env["SSH_TTY"] ?? "").isEmpty { return "this terminal is an ssh session, not this Mac's own" }
        if !TestSafety.guarded(env), HostSessionKind.current(environment: env).isRemote { return "this terminal is a remote session, not this Mac's own" }
        return nil
    }

    /// 791m: keeping is consenting — "give" keeps the agent (an alias for one release), by whoever runs it (rule 2 decides).
    /// No terminal or typed name: a terminal was never proof of a person.
    static func give(_ c: ConsentRequest, typed name: String, _ g: GlobalOptions) throws {
        var give = c
        give.from = "terminal"
        var gr = HostRequest(.consentGive)
        gr.consent = give
        gr.v = HostProtocol.keepVersion
        let a = try decode(try call(gr, g), ConsentAnswer.self, g)
        if g.json { Out.json(a); return }
        Out.stdout((a.notice ?? "\(name) is kept running") + "\n")
    }

    static func list(_ g: GlobalOptions, onlyWorkspaces: Bool?) throws {
        var r = HostRequest(.consentList)
        r.v = HostProtocol.keepVersion
        let a = try decode(try call(r, g, autostart: false), ConsentAnswer.self, g)
        let rows = (a.consents ?? []).filter { c in
            guard let w = onlyWorkspaces else { return true }
            return c.subject.hasPrefix(MacPlace.name + "/") != w
        }
        if g.json { Out.json(rows); return }
        if rows.isEmpty { Out.stdout("no standing consents\n"); return }
        let f = DateFormatter()
        f.dateFormat = "d MMM yyyy HH:mm"
        for c in rows { Out.stdout("\(c.subject)  start at login · given \(f.string(from: c.at)) (\(c.by)) · \(c.command.words)\n") }
    }

    static func revoke(_ c: ConsentRequest, _ name: String, _ g: GlobalOptions) throws {
        var r = HostRequest(.consentRevoke)
        r.consent = c
        r.v = HostProtocol.keepVersion
        let a = try decode(try call(r, g), ConsentAnswer.self, g)
        if g.json { Out.json(a); return }
        Out.stdout((a.notice ?? "\(name) is no longer kept running") + "\n")
    }

    /// `W/NAME` → (W, NAME).
    static func workspaceAgent(_ s: String, _ g: GlobalOptions) throws -> (String, String) {
        let p = s.split(separator: "/", maxSplits: 1).map(String.init)
        guard p.count == 2, !p[0].isEmpty, !p[1].isEmpty else { throw fail(HostError(.usage, "WORKSPACE/AGENT, e.g. team/manager"), g) }
        return (p[0], p[1])
    }
}

struct SessionsConsent: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "consent",
        abstract: "The old name of keeping an agent on this Mac running (keeping is consenting): give keeps it, revoke stops keeping it.",
        subcommands: [SessionsConsentGive.self, SessionsConsentList.self, SessionsConsentRevoke.self],
        defaultSubcommand: SessionsConsentGive.self)
}

struct SessionsConsentGive: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "give",
        abstract: "Keep it running — keeping is consenting now (\(CommandName.current) sessions keep @mac SESSION does the same; this alias goes in a later release).",
        discussion: """
            A kept agent is restarted when it dies and started at login, with no second step. Who may keep an agent with No \
            fence or bypassed permissions: you, an agent that runs as you, or a trusted agent (superadmin). A change that \
            makes it more powerful (a looser fence, a bypass, another program or folder) clears "kept".
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    @Flag(name: .customLong("start-at-login"), help: "What the consent is for: starting at login (the only kind).") var startAtLogin = false
    func run() async throws {
        guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "a consent is for an agent on this Mac — \(CommandName.current) sessions consent @mac SESSION --start-at-login"), g) }
        guard startAtLogin else { throw fail(HostError(.usage, "say what it is for: --start-at-login"), g) }
        try ConsentCLI.give(ConsentRequest(session: session), typed: session, g)
    }
}

struct SessionsConsentList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls", abstract: "The standing consents of this Mac's agents.")
    @OptionGroup var g: GlobalOptions
    func run() async throws { try ConsentCLI.list(g, onlyWorkspaces: nil) }
}

struct SessionsConsentRevoke: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "revoke", abstract: "Take a standing consent away (\(CommandName.current) sessions consent revoke @mac SESSION).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument var session: String
    func run() async throws {
        guard MacPlace.isPlace(name) else { throw fail(HostError(.usage, "\(CommandName.current) sessions consent revoke @mac SESSION"), g) }
        try ConsentCLI.revoke(ConsentRequest(session: session), session, g)
    }
}

struct BotConsent: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "consent",
        abstract: "The old name of keeping a workspace's agent on this Mac running (keeping is consenting): give keeps it, revoke stops keeping it.",
        subcommands: [BotConsentGive.self, BotConsentList.self, BotConsentRevoke.self],
        defaultSubcommand: BotConsentGive.self)
}

struct BotConsentGive: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "give",
        abstract: "Keep it running — keeping is consenting now (\(CommandName.current) workspace edit W --keep-agent NAME does the same).")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "WORKSPACE/AGENT") var agent: String
    @Flag(name: .customLong("start-at-login"), help: "What the consent is for: starting at login (the only kind).") var startAtLogin = false
    func run() async throws {
        guard startAtLogin else { throw fail(HostError(.usage, "say what it is for: --start-at-login"), g) }
        let (w, a) = try ConsentCLI.workspaceAgent(agent, g)
        try ConsentCLI.give(ConsentRequest(workspace: w, agent: a), typed: a, g)
    }
}

struct BotConsentList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls", abstract: "The standing consents of workspaces' agents.")
    @OptionGroup var g: GlobalOptions
    func run() async throws { try ConsentCLI.list(g, onlyWorkspaces: true) }
}

struct BotConsentRevoke: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "revoke", abstract: "Take a standing consent away (\(CommandName.current) agent consent revoke WORKSPACE/AGENT).")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "WORKSPACE/AGENT") var agent: String
    func run() async throws {
        let (w, a) = try ConsentCLI.workspaceAgent(agent, g)
        try ConsentCLI.revoke(ConsentRequest(workspace: w, agent: a), agent, g)
    }
}
