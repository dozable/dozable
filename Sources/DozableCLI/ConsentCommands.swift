import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

/// 790b: standing consent — a kept agent with No fence whose command bypasses its permissions starts by itself (at login,
/// after a lost login) only with it. Given ONLY at a terminal on this Mac, with the agent's name typed (never with --yes,
/// never from an environment value or a space file); listed and revoked here or on the agent's page. A person's own start
/// still confirms every time.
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

    /// Give `c`'s subject its consent: what it is for is shown, then the name typed.
    static func give(_ c: ConsentRequest, typed name: String, _ g: GlobalOptions) throws {
        var preview = c
        preview.preview = true
        var r = HostRequest(.consentGive)
        r.consent = preview
        r.v = HostProtocol.keepVersion
        let p = try decode(try call(r, g), ConsentAnswer.self, g)
        guard let cmd = p.command, let sha = p.commandSHA256 else { throw fail(HostError(.failed, "the daemon did not say what the consent would be for"), g) }
        guard p.needed == true else {
            if g.json { Out.json(p) } else {
                Out.stdout("\(name) needs no consent: it is Fenced, or its command does not bypass its permissions — when kept, it starts at login without one\n")
            }
            return
        }
        if let why = notATerminalOnThisMac() {
            throw fail(HostError(.needsConfirmation, "a standing consent is given only at a terminal on this Mac (\(why)) — or with the Start at login switch in this Mac's own browser"), g)
        }
        FileHandle.standardError.write(Data((StartConsent.question(name, cmd) + "\nType \(name) to agree: ").utf8))
        let answer = (readLine(strippingNewline: true) ?? "").trimmingCharacters(in: .whitespaces)
        guard answer == name else { throw fail(HostError(.needsConfirmation, "not given (the name typed was not \(name))"), g) }
        var give = c
        give.from = "terminal"
        give.ifCommand = sha
        var gr = HostRequest(.consentGive)
        gr.consent = give
        gr.v = HostProtocol.keepVersion
        let a = try decode(try call(gr, g), ConsentAnswer.self, g)
        if g.json { Out.json(a); return }
        Out.stdout("\(name) starts at login with your standing consent — for: \(cmd.words)\n"
                   + "a change to its program, permission mode, model, folder or fence voids it\n")
        if let n = a.notice { Out.stdout(n + "\n") }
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
        Out.stdout(a.revoked == true ? "\(name): standing consent revoked — it no longer starts by itself at login\n" : (a.notice ?? "nothing to revoke") + "\n")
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
        abstract: "Standing consent for a kept agent on this Mac with No fence that bypasses its permissions to start by itself at login.",
        subcommands: [SessionsConsentGive.self, SessionsConsentList.self, SessionsConsentRevoke.self],
        defaultSubcommand: SessionsConsentGive.self)
}

struct SessionsConsentGive: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "give",
        abstract: "Give it (\(CommandName.current) sessions consent @mac SESSION --start-at-login): only at a terminal on this Mac, its name typed.",
        discussion: """
            It covers only Dozable's own starts — at login, and after a lost login. Your own start still asks. It is for the \
            command's program, permission mode, model, folder and fence: a change to any voids it. Its conversation id, a \
            resume and its display name are not part of it.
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
        abstract: "Standing consent for a workspace's kept agent on this Mac with No fence that bypasses its permissions to start by itself at login.",
        subcommands: [BotConsentGive.self, BotConsentList.self, BotConsentRevoke.self],
        defaultSubcommand: BotConsentGive.self)
}

struct BotConsentGive: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "give",
        abstract: "Give it (\(CommandName.current) bot consent WORKSPACE/AGENT --start-at-login): only at a terminal on this Mac, its name typed.")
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
    static let configuration = CommandConfiguration(commandName: "revoke", abstract: "Take a standing consent away (\(CommandName.current) bot consent revoke WORKSPACE/AGENT).")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "WORKSPACE/AGENT") var agent: String
    func run() async throws {
        let (w, a) = try ConsentCLI.workspaceAgent(agent, g)
        try ConsentCLI.revoke(ConsentRequest(workspace: w, agent: a), agent, g)
    }
}
