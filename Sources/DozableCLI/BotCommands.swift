import ArgumentParser
import Darwin
import Foundation
import DozableChat
import DozableKit
import DozableHost

// `doz bot …`: Agents / Bots — lasting identities, each a participant in chat with its agent program, where it runs and its
// own token. Looking (ls, show) answers from the store when no daemon runs and never starts one; changes go through the
// daemon (the one writer of the record, the chat server's participants and the bots' keychain items). A token is never an
// argument, never in --json, never printed into a pipe: a held bot's stays in the login keychain, a bot elsewhere's is shown
// once on a terminal or written to a new file (--to-file). Exit codes: 2 not found · 4 already exists, or a retired name ·
// 6 the daemon or the keychain unavailable · 64 usage (a missing --yes included).

// 791r: the command is `doz agent` (the identity noun); `doz bot` is its earlier name, an alias kept for good — never a
// warning on it (scripts call it). The types, the HostOps (`bot-*`), the JSON keys and the store's files keep "bot".
struct BotCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent",
        abstract: "Agents: lasting identities in chat — each with its program, where it runs, and its own token.",
        discussion: """
        An agent is a participant in chat that keeps its name: its program (--program), its model and account, \
        where it runs (--isolation: sandbox, fenced — the default —, unfenced, which acts as you, or elsewhere) and how the chat \
        server reaches it (--deliver: poll — the default —, inbox or webhook).

        Dozable keeps the token of an agent that runs on this Mac in your login keychain and never shows it. An agent elsewhere \
        gets its token once, on a terminal or in a new file (--to-file); Dozable never keeps it. Retiring an agent keeps its \
        name with its old messages: nobody can take it again. The programs an agent can run: doz agent available.

        doz bot is the earlier name of doz agent; it keeps working.
        """,
        subcommands: [BotNew.self, BotList.self, BotShow.self, BotSet.self, BotRetire.self, BotAdopt.self, BotTokenCommand.self, BotCeiling.self, BotConsent.self, AgentAvailable.self],
        defaultSubcommand: BotList.self,
        aliases: ["bot"])
}

/// `doz agent available [THING]` — the programs an agent can run: `doz search`'s listing, its options and exit codes.
struct AgentAvailable: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "available",
        abstract: "The programs an agent can run here (the same listing as doz search): supported, then coming.",
        discussion: """
        doz agent available · doz agent available grok · doz agent available claude-code --details. \
        Exit codes: 0 supported · 8 supported, but not with what you asked (a base it does not run on) · \
        6 known, but not in this Dozable (coming, or not possible) · 2 nothing by that name (did you mean …?) · 64 usage.
        """)
    @OptionGroup var g: GlobalOptions
    @OptionGroup var o: SearchOptions
    func validate() throws { try o.validate() }
    func run() async throws { try await o.run(g) }
}

// MARK: helpers

func botRequest(_ op: HostOp, _ b: BotRequest) -> HostRequest {
    var r = HostRequest(op)
    r.botRequest = b
    return r
}

/// The instructions from a file, or standard input with `-`: UTF-8, at most 256 KiB.
func botInstructions(_ file: String, _ g: GlobalOptions) throws -> String {
    let d: Data
    if file == "-" {
        d = FileHandle.standardInput.readDataToEndOfFile()
    } else {
        guard let x = FileManager.default.contents(atPath: workspaceAbsolute(file)) else { throw fail(HostError(.notFound, "cannot read \(file)"), g) }
        d = x
    }
    do { try BotFields.checkInstructions(d) } catch let e as HostError { throw fail(e, g) }
    return String(decoding: d, as: UTF8.self)
}

/// `a,b` → `[a, b]` (spaces trimmed, empties dropped).
func botSkills(_ s: String) -> [String] {
    s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// Ask before a change that cannot be undone: `--yes`, else a terminal. With `--json`, or with no terminal, `--yes` is
/// required (exit 5, not confirmed) — and nothing is changed.
func botConfirm(_ question: String, yes: Bool, _ g: GlobalOptions) throws {
    if yes { return }
    guard !g.json, isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
        throw fail(HostError(.needsConfirmation, "\(question) — pass --yes\(g.json ? " (required with --json)" : " (there is no terminal to ask)"); nothing was changed"), g)
    }
    try confirm(question, yes: false, g)
}

/// The bot as it is now (check, then ask).
func botLook(_ name: String, _ g: GlobalOptions) async throws -> BotDetail {
    if let why = ChatNames.refusal(name) { throw fail(HostError(.invalid, why), g) }
    return try decode(try await query(botRequest(.botShow, BotRequest(name: name)), g), BotDetail.self, g)
}

/// Its rooms, asked of the running chat server over your socket (nil: chat is off or not answering).
func botRooms(_ name: String, _ g: GlobalOptions) -> [String]? {
    guard ChatSettingsView.read().enabled else { return nil }
    let c = ChatOwnerClient(paths: ChatPaths(store: g.dozableStore))
    guard let a = try? c.request("GET", "/api/state"), a.status == 200, let v = try? ChatJSON.parse(a.body) else { return nil }
    let rooms = ChatStateView(v).rooms
    return rooms.keys.sorted().filter { rooms[$0]!.contains(name) }
}

func botTokenWords(_ t: BotTokenState) -> String {
    switch t.keeper {
    case "dozable": "held by Dozable · fp \(t.fingerprint ?? "?")"
    case "elsewhere": "held elsewhere · shown once (fp \(t.fingerprint ?? "?"))"
    default: "none (retired)"
    }
}

/// The bot as a person reads it.
func printBot(_ d: BotDetail) {
    let model = d.model.map { " · \($0)" } ?? ""
    var s = "\(d.name) — \(d.agent)\(model), \(BotIsolation.words(d.isolation.default)), \(d.deliver == "poll" ? "polls" : d.deliver)"
    if let at = d.retiredAt { s += " — retired \(BotName.day(at))" }
    s += "\n"
    var made = d.origin == "adopted" ? " (adopted from chat)" : ""
    if let c = d.continuedFrom {
        made = " (" + (c.from == "terminal" ? "created from a terminal session" : "continued from a conversation") + " by \(c.by), \(BotName.day(c.at)))"
    }
    s += "  kind          \(d.kind)\(made)\n"
    if let a = d.account { s += "  account       \(a)\n" }
    if let a = d.avatar { s += "  avatar        \(a)\n" }
    s += "  token         \(botTokenWords(d.token))\n"
    if d.retiredAt == nil {
        s += "  in chat       " + (d.inChat ? (d.rooms.map { $0.isEmpty ? "yes, in no room" : "yes, in " + $0.map { "#" + $0 }.joined(separator: ", ") } ?? "yes") : "no") + "\n"
    }
    if let e = d.webhookEntry { s += "  webhook entry \(e)\n" }
    if let x = d.session { s += "  session       \(x)\n" }
    if let m = d.move { s += "  move          \(m.words())\n" }
    s += "  skills        \(d.skills.isEmpty ? "none" : d.skills.joined(separator: ", "))\n"
    s += "  instructions  \(d.instructions.map { "\($0.bytes) bytes" } ?? "none")\n"
    s += "  workspaces    \(d.workspaces.isEmpty ? "none" : d.workspaces.joined(separator: ", "))"
        + (d.manages.isEmpty ? "" : " (manages \(d.manages.map { $0 == d.running ? $0 + ", running" : $0 }.joined(separator: "; ")))")
        + (d.worksIn.map { " (works in: \($0))" } ?? "") + "\n"
    for n in d.notes ?? [] { s += "note: \(n)\n" }
    Out.stdout(s)
}

/// What a change's `--json` prints — never the token (`tokenFile` names the file it went to).
struct BotChangeOutput: Encodable {
    var bot: BotDetail
    var tokenFile: String?
}

/// A change that may come back with a bot elsewhere's token: where it goes is opened first (a terminal, or a new file only
/// you can read) — refused before anything changes when there is neither. The token is written there and then dropped.
func botChangeCall(_ op: HostOp, _ b: BotRequest, tokenComes: Bool, toFile: String?, _ g: GlobalOptions) throws -> (BotChange, TokenDestination?) {
    if toFile != nil && !tokenComes {
        throw fail(HostError(.invalid, "--to-file is for an agent elsewhere: a held agent's token stays in your login keychain"), g)
    }
    let dest = tokenComes ? try TokenDestination.open(toFile, g) : nil
    do {
        let c = try decode(try call(botRequest(op, b), g), BotChange.self, g)
        if c.oneTimeToken == nil { dest?.abandon() }
        return (c, c.oneTimeToken == nil ? nil : dest)
    } catch {
        dest?.abandon()
        throw error
    }
}

/// Prints the change (or its --json), and the token, once, where it was asked to go.
func botFinish(_ c: BotChange, _ dest: TokenDestination?, _ g: GlobalOptions, said: String) {
    let name = c.bot.name
    if g.json {
        if let t = c.oneTimeToken { dest?.deliver(t, name: name, again: "doz agent token \(name) --new") }
        Out.json(BotChangeOutput(bot: c.bot, tokenFile: c.oneTimeToken == nil ? nil : dest?.file))
        return
    }
    Out.stdout(said + "\n")
    printBot(c.bot)
    if let t = c.oneTimeToken { dest?.deliver(t, name: name, again: "doz agent token \(name) --new") }
}

// MARK: commands

struct BotNew: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "new", abstract: "Make an agent: a new participant in chat with its own token — or one that continues a conversation you already run.",
        discussion: """
        Its token is made by the daemon. For an agent that runs on this Mac (--isolation sandbox, fenced or unfenced) it is kept in \
        your login keychain and never shown; for an agent elsewhere it is shown once on a terminal, or written to a new file \
        with --to-file. Example: doz agent new mira --program claude-code --deliver inbox

        --from claude:ID continues a Claude Code conversation you started yourself, in a terminal: when it is idle, Dozable \
        ends the terminal's copy (a hang-up, as closing the window does) and runs it on this Mac as NAME — the same \
        conversation, Remote Control link, name, folder, flags and environment. It needs --no-fence (it acts as you, as it \
        does now). It is kept running — restarted when it dies and resumed at login as itself — unless --no-keep; when you \
        may not keep it (an agent that does not act as you), it is moved unkept and the plan says who may keep it. A \
        workspace or group that names it as its manager binds to this session rather than starting another. It waits up \
        to --timeout for its turn to end (60 s by default, agent.move_timeout) and is cancelled with \
        nothing done when the time runs out; --dry-run shows what would happen. claude:self is the conversation of the \
        Claude Code that runs this command. Exit codes: 0 done or accepted · 2 no such conversation · 3 not possible now \
        (two programs hold it, not idle with --now, the plan changed) · 4 the name is taken or retired · 5 not confirmed · \
        6 not possible here (the vendor, the place, the fence) · 64 usage.
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "Its name in chat: a lower-case letter, then lower-case letters, digits and -.") var name: String
    @Option(name: [.customLong("program"), .customLong("agent")], help: ArgumentHelp("Its program: claude-code, codex, … (doz agent available). With --from: the vendor's.", valueName: "program")) var agent: String?
    @Option(name: .long, help: "Its model.") var model: String?
    @Option(name: .long, help: "Where it runs: sandbox, fenced (the default), unfenced (acts as you — only when named) or elsewhere (vm is the same as sandbox).") var isolation: String?
    @Option(name: .long, help: "How the chat server reaches it: poll (the default), inbox (a Claude Code agent) or webhook.") var deliver: String?
    @Option(name: .customLong("webhook-entry"), help: "With --deliver webhook: the entry it uses (default: its own name).") var webhookEntry: String?
    @Option(name: .long, help: "With --deliver inbox: the Claude Code session's name (default: its own name). With --from: the session it runs as on this Mac.") var session: String?
    @Option(name: .long, help: "Its skills, comma-separated (chat-manager,…).") var skills: String?
    @Option(name: .customLong("instructions-file"), help: "Its instructions: a file (at most 256 KiB), or - for standard input; copied into the store.") var instructionsFile: String?
    @Option(name: .long, help: "Its account: one of doz account ls, or mac.") var account: String?
    @Option(name: .long, help: "Its avatar (a short text or an emoji).") var avatar: String?
    @Option(name: .customLong("to-file"), help: "An agent elsewhere: write its token to this new file instead of the terminal.") var toFile: String?
    @Option(name: .long, help: "VENDOR:ID — continue this conversation (claude:ID, or claude:self from inside Claude Code).") var from: String?
    @Option(name: .customLong("where"), help: "With --from: where it runs — mac (the default, and the only one for now).") var place: String?
    @Flag(name: .customLong("no-fence"), help: "With --from: run it with No fence — it acts as you, as it does now (required).") var noFence = false
    @Flag(name: .long, help: "With --from: keep it running, which is the default — and insist: refused when the caller may not keep it (only you, an agent that runs as you, or a trusted agent may).") var keep = false
    @Flag(name: .customLong("no-keep"), help: "With --from: do not keep it running (by default it is kept: restarted when it dies and at login, resuming the same conversation).") var noKeep = false
    @Option(name: .long, help: "With --from: a role to grant it everywhere (superadmin only from a person).") var role: String?
    @Flag(name: .customLong("dry-run"), help: "With --from: show what would happen; change nothing.") var dryRun = false
    @Flag(name: .long, help: "With --from: only if it is idle now — never wait.") var now = false
    @Flag(name: .long, help: "Confirm without asking (required with --json or with no terminal).") var yes = false
    @Flag(inversion: .prefixedNo, help: "With --from: follow the move to its end (the default on a terminal), or return once it is accepted (the default with no terminal). An agent moving itself (claude:self) always returns once accepted, --wait included: its turn must end first.") var wait: Bool?
    @Option(name: .long, help: "With --from: how long to wait for its turn to end — 60 s, 5m, 1h (default: agent.move_timeout).") var timeout: String?
    @Flag(name: .customLong("quiet-wait"), help: "With --from: wait without the countdown lines.") var quietWait = false
    @Flag(name: .long, help: "With --from: cancel a move still waiting for its turn to end.") var cancel = false
    @Argument(parsing: .postTerminator, help: "With --from, when nothing runs the conversation: the command to resume it with (claude …).") var command: [String] = []

    func validate() throws {
        if from == nil && !cancel {
            let fromOnly: [(Bool, String)] = [(place != nil, "--where"), (noFence, "--no-fence"), (keep, "--keep"), (noKeep, "--no-keep"), (role != nil, "--role"),
                                              (dryRun, "--dry-run"), (now, "--now"), (wait != nil, "--wait"), (timeout != nil, "--timeout"),
                                              (quietWait, "--quiet-wait"), (!command.isEmpty, "-- COMMAND")]
            if let f = fromOnly.first(where: { $0.0 }) { throw ValidationError("\(f.1) goes with --from VENDOR:ID") }
            if agent == nil { throw ValidationError("which program? --program claude-code, codex, … (doz agent available)") }
        }
        if from != nil || cancel {
            let notWith: [(Bool, String)] = [(model != nil, "--model"), (isolation != nil, "--isolation"), (deliver != nil, "--deliver"),
                                             (webhookEntry != nil, "--webhook-entry"), (toFile != nil, "--to-file"), (skills != nil, "--skills"),
                                             (instructionsFile != nil, "--instructions-file"), (account != nil, "--account"), (avatar != nil, "--avatar")]
            if let f = notWith.first(where: { $0.0 }) { throw ValidationError("\(f.1) is not for --from: the agent runs the conversation's own program, with No fence, reached by its inbox") }
        }
        if keep && noKeep { throw ValidationError("--keep and --no-keep contradict each other") }
        if let t = timeout, AgentMoveWords.seconds(t) == nil { throw ValidationError("--timeout \(t): a time like 60s, 5m or 1h (1 s to 24 h)") }
    }

    func run() async throws {
        if let why = ChatNames.refusal(name) { throw fail(HostError(.invalid, why), g) }
        if from != nil || cancel { try await AgentFromCLI(cmd: self).run(); return }
        var b = BotRequest(name: name)
        b.agent = agent; b.model = model; b.isolation = IsolationWord.stored(isolation); b.deliver = deliver; b.webhookEntry = webhookEntry; b.session = session
        b.skills = skills.map(botSkills); b.account = account; b.avatar = avatar
        if let f = instructionsFile { b.instructions = try botInstructions(f, g) }
        let (c, dest) = try botChangeCall(.botNew, b, tokenComes: isolation == "elsewhere", toFile: toFile, g)
        botFinish(c, dest, g, said: "Made the agent \(name).")
    }
}

struct BotList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls", abstract: "The agents you keep: program and model, where each runs, how it is reached, what it manages.")
    @OptionGroup var g: GlobalOptions
    @Flag(name: .long, help: "The retired agents instead (their names stay with their old messages).") var retired = false
    func run() async throws {
        var b = BotRequest()
        b.retired = retired ? true : nil
        let l = try decode(try await query(botRequest(.botList, b), g), BotListing.self, g)
        if g.json { Out.json(l); return }
        if l.bots.isEmpty {
            Out.stdout(retired ? "No retired agents.\n" : "Agents: none yet — doz agent new NAME --program PROGRAM\n")
            return
        }
        var t = [["NAME", "AGENT · MODEL", "ISOLATION", "REACHED", "MANAGES"] + (retired ? ["RETIRED"] : [])]
        for r in l.bots {
            t.append([r.name, r.agent + (r.model.map { " · \($0)" } ?? ""), BotIsolation.words(r.isolation),
                      (r.deliver == "poll" ? "polls" : r.deliver) + (r.inChat || retired ? "" : " (not in chat)"),
                      botWhere(r)] + (retired ? [r.retiredAt.map(BotName.day) ?? "?"] : []))
        }
        Out.stdout(Out.table(t))
    }
}

/// `bot ls`'s MANAGES column: what it manages ("demo (running)"), and where it works now as a worker ("works in: wk").
func botWhere(_ r: BotRow) -> String {
    let parts = r.manages.map { $0 == r.running ? $0 + " (running)" : $0 } + (r.worksIn.map { ["works in: " + $0] } ?? [])
    return parts.isEmpty ? "—" : parts.joined(separator: ", ")
}

/// `doz agent show NAME`'s answer. 791r: `doz agent show claude-code` once showed the PROGRAM (search's hidden alias); with
/// no agent of that name and a program that matches, the refusal points to the program's listing (exit 2, not found).
func agentShowAnswer(_ b: BotRequest, _ g: GlobalOptions) async throws -> BotDetail {
    let m = try await queryMessage(botRequest(.botShow, b), g)
    if m.ok == true { return try decode(m.result ?? .null, BotDetail.self, g) }
    let e = m.error ?? HostError(.failed, "no reason")
    if e.code == .notFound, let name = b.name, let hint = agentShowProgramHint(name) { throw fail(HostError(.notFound, hint), g) }
    throw fail(e, g)
}

/// The words when NAME is no agent you keep but is a program (nil: it is not one either).
func agentShowProgramHint(_ name: String) -> String? {
    guard let r = AgentRecipes.matching(name) else { return nil }
    return "no agent called \(name) — the program: \(CommandName.current) agent available \(r.id) --details"
}

struct BotShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "An agent you keep: its program, isolation, delivery, where its token is, its rooms.")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The agent.") var name: String
    @Flag(name: .long, help: "Print its instructions' text (with --json: the instructionsText field).") var instructions = false
    func run() async throws {
        if let why = ChatNames.refusal(name) { throw fail(HostError(.invalid, why), g) }
        if instructions {
            var b = BotRequest(name: name)
            b.withInstructions = true
            let d = try await agentShowAnswer(b, g)
            if g.json { Out.json(d); return }
            guard let text = d.instructionsText else { Out.stdout("\(name) has no instructions.\n"); return }
            Out.stdout(text.hasSuffix("\n") || text.isEmpty ? text : text + "\n")
            return
        }
        var d = try await agentShowAnswer(BotRequest(name: name), g)
        if d.retiredAt == nil, d.inChat { d.rooms = botRooms(name, g) }
        if g.json { Out.json(d); return }
        printBot(d)
    }
}

struct BotSet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set", abstract: "Change an agent: model, account, avatar, skills, instructions, isolation or delivery.",
        discussion: """
        --deliver changes how the chat server reaches it, keeping its token, rooms and history. Moving it to or from \
        elsewhere replaces its token: to elsewhere, the new one is shown once (or --to-file); to this Mac, it is kept in your \
        login keychain.
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The agent.") var name: String
    @Option(name: .long, help: "Its model.") var model: String?
    @Option(name: .long, help: "Its account: one of doz account ls, or mac.") var account: String?
    @Option(name: .long, help: "Its avatar.") var avatar: String?
    @Option(name: .long, help: "Its skills, comma-separated (replaces the list).") var skills: String?
    @Option(name: .customLong("instructions-file"), help: "New instructions: a file, or - for standard input.") var instructionsFile: String?
    @Option(name: .long, help: "Where it runs: sandbox, fenced, unfenced (acts as you) or elsewhere.") var isolation: String?
    @Option(name: .long, help: "How the chat server reaches it: poll, inbox or webhook.") var deliver: String?
    @Option(name: .customLong("webhook-entry"), help: "With --deliver webhook: the entry it uses (default: its own name).") var webhookEntry: String?
    @Option(name: .long, help: "With --deliver inbox: the Claude Code session's name (default: its own name).") var session: String?
    @Option(name: .customLong("to-file"), help: "Moving it elsewhere: write its new token to this new file instead of the terminal.") var toFile: String?

    func run() async throws {
        let now = try await botLook(name, g)
        var b = BotRequest(name: name)
        b.model = model; b.account = account; b.avatar = avatar; b.skills = skills.map(botSkills); b.isolation = IsolationWord.stored(isolation)
        b.deliver = deliver; b.webhookEntry = webhookEntry; b.session = session
        if let f = instructionsFile { b.instructions = try botInstructions(f, g) }
        let toElsewhere = isolation == "elsewhere" && now.isolation.default != "elsewhere" && now.retiredAt == nil
        let (c, dest) = try botChangeCall(.botSet, b, tokenComes: toElsewhere, toFile: toFile, g)
        botFinish(c, dest, g, said: "Changed \(name).")
    }
}

struct BotRetire: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "retire", abstract: "Retire an agent: it leaves chat, its token is refused, its name stays with its old messages.",
        discussion: "A retired name is never taken again — not by doz agent new, doz agent adopt or doz chat add. An agent in a workspace is released from it first.")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The agent.") var name: String
    @Flag(name: .long, help: "Do not ask (required with --json, or with no terminal).") var yes = false
    func run() async throws {
        let d = try await botLook(name, g)
        if let at = d.retiredAt { throw fail(HostError(.exists, "\(name) was retired \(BotName.day(at)) already"), g) }
        try botConfirm("Retire \(name)? It leaves chat and its token is refused; its name stays with its old messages and is never used again", yes: yes, g)
        let c = try decode(try call(botRequest(.botRetire, BotRequest(name: name)), g), BotChange.self, g)
        if g.json { Out.json(BotChangeOutput(bot: c.bot)); return }
        Out.stdout("Retired \(name): it left chat and its token is refused. Its old messages keep its name.\n")
    }
}

struct BotAdopt: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "adopt", abstract: "Make an existing participant in chat an agent (its token is replaced).",
        discussion: """
        Its kind, rooms and history are kept. Its token is replaced: Dozable never had the old one. An agent still using the \
        old token stops working the moment this runs (the chat server refuses it).
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The participant (doz chat who).") var name: String
    @Option(name: [.customLong("program"), .customLong("agent")], help: ArgumentHelp("Its program: claude-code, codex, … (doz agent available).", valueName: "program")) var agent: String
    @Option(name: .long, help: "Its model.") var model: String?
    @Option(name: .long, help: "Where it runs: sandbox, fenced (the default), unfenced (acts as you) or elsewhere.") var isolation: String?
    @Option(name: .long, help: "How the chat server reaches it from now on: poll, inbox or webhook (default: as it is).") var deliver: String?
    @Option(name: .customLong("webhook-entry"), help: "With --deliver webhook: the entry it uses (default: its own name).") var webhookEntry: String?
    @Option(name: .long, help: "With --deliver inbox: the Claude Code session's name (default: its own name).") var session: String?
    @Option(name: .long, help: "Its skills, comma-separated.") var skills: String?
    @Option(name: .customLong("instructions-file"), help: "Its instructions: a file, or - for standard input.") var instructionsFile: String?
    @Option(name: .long, help: "Its account: one of doz account ls, or mac.") var account: String?
    @Option(name: .long, help: "Its avatar.") var avatar: String?
    @Option(name: .customLong("to-file"), help: "An agent elsewhere: write its new token to this new file instead of the terminal.") var toFile: String?
    @Flag(name: .long, help: "Do not ask (required with --json, or with no terminal).") var yes = false

    func run() async throws {
        if let why = ChatNames.refusal(name) { throw fail(HostError(.invalid, why), g) }
        var b = BotRequest(name: name)
        b.agent = agent; b.model = model; b.isolation = IsolationWord.stored(isolation); b.deliver = deliver; b.webhookEntry = webhookEntry; b.session = session
        b.skills = skills.map(botSkills); b.account = account; b.avatar = avatar
        if let f = instructionsFile { b.instructions = try botInstructions(f, g) }
        if !g.json {
            Out.stdout("\(name) becomes an agent. Its token is replaced: Dozable never had the old one. An agent still using the old token stops working the moment this runs (the chat server refuses it).\n")
        }
        try botConfirm("Make \(name) an agent and replace its token?", yes: yes, g)
        let (c, dest) = try botChangeCall(.botAdopt, b, tokenComes: isolation == "elsewhere", toFile: toFile, g)
        botFinish(c, dest, g, said: "\(name) is an agent now; its token is replaced.")
    }
}

struct BotTokenCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "token", abstract: "Where an agent's token is; --new replaces it (the old one is refused at once).",
        discussion: """
        A held agent's new token goes into your login keychain and is never shown (only its fingerprint). An agent elsewhere's is \
        shown once on a terminal, or written to a new file with --to-file.
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The agent.") var name: String
    @Flag(name: .customLong("new"), help: "Replace its token.") var new = false
    @Option(name: .customLong("to-file"), help: "An agent elsewhere: write its new token to this new file instead of the terminal.") var toFile: String?

    func run() async throws {
        let d = try await botLook(name, g)
        guard new else {
            if toFile != nil { throw fail(HostError(.invalid, "--to-file goes with --new"), g) }
            if g.json { Out.json(d.token); return }
            Out.stdout("\(name): \(botTokenWords(d.token))\n")
            return
        }
        if let at = d.retiredAt { throw fail(BotName.retiredRefusal(name, at), g) }
        let (c, dest) = try botChangeCall(.botToken, BotRequest(name: name), tokenComes: d.isolation.default == "elsewhere", toFile: toFile, g)
        let held = c.bot.token.keeper == "dozable"
        botFinish(c, dest, g, said: held ? "Replaced \(name)'s token (fp \(c.bot.token.fingerprint ?? "?")), kept in your login keychain: the old one is refused from now on; a running \(name) stops working until it is started again."
                                        : "Replaced \(name)'s token: the old one is refused from now on.")
    }
}
