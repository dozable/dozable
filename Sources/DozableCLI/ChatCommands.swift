import ArgumentParser
import Darwin
import DozableChat
import DozableHost
import Foundation

// `doz chat …` — the chat server run by the daemon on this Mac (docs/engineering/chat.md, "Under the daemon"). Listed in
// `doz --help` and the completions since the dashboard's Chat page can act (the manual's page: docs/manual/36-chat.md).
// (`doz chat serve` and `doz chat status --data-dir DIR` are the server's own, dispatched before anything else of doz runs
// and never listed: `ChatCommandLine.isServerCommand`.)
//
// Who does the work: writes (on, off, add, remove, token) go through the daemon, the store's one owner; rooms, room, send,
// read and who go straight to the owner's socket (`ChatOwnerClient`), where the server takes the caller as you — no token
// for you exists. Reading never starts the daemon. Exit codes: 0 ok · 1 failed · 2 no such participant or room · 4 already
// exists · 6 chat is off or not ready · 64 usage.

struct ChatCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "chat",
        abstract: "Chat on this Mac: rooms shared by you and your agents, in the dashboard and here.",
        discussion: """
            The doz daemon runs the chat server while chat is on (the setting chat.enabled). You take part through your \
            own socket in the store — no token for you exists. An agent takes part with its own token: it polls \
            GET /agent/receive and sends with POST /agent/send on the page port (Authorization: Bearer TOKEN). Nothing \
            on the network acts as you: the page port answers only /agent/ calls, and the line port always needs a token.

            An agent the server calls with each message for it (doz chat add NAME --webhook) has a webhook entry: its \
            address and the Authorization value it carries, kept in your login keychain (doz chat webhook set NAME). \
            The entry is never in a file, a log or --json, and only you, on this Mac, can set it.

            A Claude Code session on this Mac can be handed each message in its own inbox (doz chat add NAME --kind \
            claude-session --inbox), busy or idle, with nothing for it to keep running; it answers with dozchat and its \
            own token. The chat server then reads your ~/.claude/sessions to find it. This reaches Claude Code sessions \
            on this Mac, fenced or not: for a fenced session Dozable started, the daemon tells it where the inbox is.

            Exit codes: 0 ok · 1 failed · 2 no such participant or room · 4 already exists · 6 chat is off or not ready · 64 usage · 65 an invalid name or value.
            """,
        subcommands: [ChatOn.self, ChatOff.self, ChatStatusCommand.self, ChatAdd.self, ChatSet.self, ChatRemove.self, ChatWho.self, ChatTokenCommand.self,
                      ChatWebhookCommand.self, ChatImportCommand.self, ChatRooms.self, ChatRoom.self, ChatSend.self, ChatRead.self, ChatExportCommand.self,
                      ChatAskCommand.self, ChatDecideCommand.self, ChatWithdrawCommand.self, ChatAsksCommand.self])
}

// MARK: - status

/// What `doz chat status` says (its `--json`); read from the store, the settings and the server's own status — it starts
/// nothing. No token, ever.
struct ChatStatusReport: Encodable {
    var enabled: Bool
    /// off · starting · running · restarting · failing · stopped · waiting (no daemon, or it is stopping).
    var state: String
    var ready: Bool
    var pid: Int32?
    var bind: String
    var pagePort: Int
    var linePort: Int
    /// You, in chat (nil before chat was first turned on).
    var human: String?
    var participants: [String]
    var rooms: Int?
    /// Your socket: HTTP with the page's API, as you, no token. nil before chat was first turned on.
    var ownerSocket: String?
    var dataFolder: String
    var daemonRunning: Bool
    var restarts: Int
    /// Participant changes the running server took without a restart (nil: none since the daemon started).
    var reloads: Int?
    var lastExit: String?
    var problem: String?
    /// A default port another program had, and the one chat took instead (saved in the settings).
    var note: String?
    /// Standing problems that do not stop the server (a webhook entry not set or unreadable, …).
    var warnings: [String]?
    /// Agents on other machines: where it also listens, for whom, and what is missing (nil: not set).
    var remote: ChatRemoteState?
    /// Each address of chat.remote_listen: listening, starting or missing, in the words status and doctor both say.
    var remoteListener: [ChatRemoteAddressStatus]?
    /// While a changed port is not bound yet: the ports it moves to (pagePort and linePort are the ones it has now).
    var movingTo: ChatPortsMove?
    /// While a participant is delivered to by inbox: the Claude Code sessions folder the server reads (nil: none is).
    var claudeSessions: String?

    static func read(_ store: DozableStore) -> ChatStatusReport {
        let paths = ChatPaths(store: store)
        return make(paths: paths, view: ChatSettingsView.read(), sup: ChatServerState.load(paths),
                    server: ChatServer.status(dataDir: paths.data, release: DozableCommand.version),
                    dir: (try? ChatDirectory.load(paths)) ?? ChatDirectory(), daemon: store.hostIsRunning())
    }

    /// The report from what was read. A port or address is said to be listened on ONLY when the running server's own
    /// status file says so: just after `doz config set chat.line_port N` (or page_port, or remote_listen) the settings
    /// already name the new value while the old server still holds the old one, until the daemon's next look restarts
    /// it — then the server is "restarting", and its ports are the ones it has, with where it is moving.
    static func make(paths: ChatPaths, view: ChatSettingsView, sup: ChatServerState?, server: ChatStatus, dir: ChatDirectory,
                     daemon: Bool) -> ChatStatusReport {
        var r = ChatStatusReport(enabled: view.enabled, state: "off", ready: false, pid: nil, bind: ChatConfigFile.bind,
                                 pagePort: view.pagePort, linePort: view.linePort, human: dir.human, participants: dir.participants.map(\.name),
                                 rooms: server.running ? server.rooms : nil,
                                 ownerSocket: FileManager.default.fileExists(atPath: paths.directory) ? paths.socket : nil,
                                 dataFolder: paths.data, daemonRunning: daemon, restarts: sup?.restarts ?? 0, lastExit: sup?.lastExit, problem: nil)
        if server.running { r.pid = Int32(server.pid) }
        r.reloads = sup?.reloads
        if !view.enabled {
            r.state = server.running ? "stopping" : "off"
            return r
        }
        if !daemon {
            r.state = "waiting"
            r.problem = "the doz daemon is not running — doz chat on starts it"
            return r
        }
        r.state = sup?.state ?? "starting"
        r.problem = sup?.problem
        r.note = sup?.note
        r.warnings = sup?.warnings
        r.remote = sup?.remote
        r.claudeSessions = dir.hasInbox ? sup?.claudeSessions : nil
        r.ready = server.running && server.ready && (sup?.pid.map { Int($0) == server.pid } ?? true)
        if let p = server.ports, server.running, p.page > 0, p.line > 0, (p.page, p.line) != (view.pagePort, view.linePort) {
            // The running server still has its old ports (the new ones are not bound yet).
            r.pagePort = p.page
            r.linePort = p.line
            r.movingTo = ChatPortsMove(pagePort: view.pagePort, linePort: view.linePort)
            r.ready = false
            r.state = "restarting"
        } else if r.ready, let s = sup, s.ready == false || (s.pagePort, s.linePort) != (view.pagePort, view.linePort) {
            r.ready = false                                     // the daemon has not taken the new setting yet
            r.state = s.state == "running" ? "restarting" : s.state
        }
        if r.ready { r.state = "running" }
        r.setRemoteListener(view)
        return r
    }

    /// The standing line while a participant is delivered to by inbox: what the server reads outside its data folder.
    var inboxLine: String? {
        claudeSessions.map { "delivers into Claude Code sessions on this Mac: reads \(DisplayPath.tilde($0))" }
    }

    /// The remote listener's line for every address of the setting (nil when none is set).
    mutating func setRemoteListener(_ view: ChatSettingsView) {
        guard !view.remoteListen.isEmpty else { remoteListener = nil; return }
        remoteListener = ChatRemoteAddressStatus.of(wanted: view.remoteListen, seen: remote, serverReady: ready, pagePort: pagePort, linePort: linePort)
    }

    /// The supervisor's warnings, less the remote ones status says per address (a missing one is said there, once).
    var otherWarnings: [String] { (warnings ?? []).filter { !$0.hasPrefix("not listening on ") } }

    var headline: String {
        switch state {
        case "off": return "chat: off (doz chat on turns it on)"
        case "running": return "chat: on — running and ready"
        case "starting": return "chat: on — starting"
        case "restarting": return "chat: on — restarting"
        case "failing": return "chat: on — failing"
        case "stopped": return "chat: on — stopped"
        case "stopping": return "chat: off — stopping"
        default: return "chat: on — waiting"
        }
    }

    var text: String {
        var s = headline + "\n"
        if enabled, let m = movingTo {
            s += "  \(bind), page port \(pagePort), line port \(linePort) — moving to page port \(m.pagePort), line port \(m.linePort) (not listening there yet)\n"
        } else if enabled { s += "  \(bind), page port \(pagePort), line port \(linePort)\n" }
        if enabled { for a in remoteListener ?? [] { s += "  \(a.text)\n" } }
        if enabled, let l = inboxLine { s += "  \(l)\n" }
        if let h = human {
            let n = participants.count
            s += "  you are \(h); \(n) participant\(n == 1 ? "" : "s")" + (rooms.map { ", \($0) room\($0 == 1 ? "" : "s")" } ?? "") + "\n"
            s += "  data folder: \(DisplayPath.tilde(dataFolder))\n"
        }
        if let n = reloads, n > 0 { s += "  took \(n) participant change\(n == 1 ? "" : "s") without a restart\n" }
        if restarts > 0 { s += "  restarted \(restarts) time\(restarts == 1 ? "" : "s")" + (lastExit.map { " (last: \($0))" } ?? "") + "\n" }
        if let n = note { s += "  note: \(n)\n" }
        if let p = problem { s += "  problem: \(p)\n" }
        for w in otherWarnings { s += "  warning: \(w)\n" }
        return s
    }
}

struct ChatStatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Whether chat is on and its server ready, its ports, you and the participants. (Starts nothing.)")
    @OptionGroup var g: GlobalOptions
    func run() async throws {
        let r = ChatStatusReport.read(g.dozableStore)
        if g.json { Out.json(r) } else { Out.stdout(r.text) }
    }
}

/// Where a chat server is moving while its old ports are still the ones bound.
struct ChatPortsMove: Encodable, Equatable {
    var pagePort: Int
    var linePort: Int
}

/// `doz doctor`'s chat row: ok when off or running and ready; warn while it restarts, fails or waits for a daemon; FAIL
/// when it stopped on a fault a restart cannot fix.
func chatDoctorCheck(_ store: DozableStore) -> DoctorCheck {
    let paths = ChatPaths(store: store)
    let r = ChatStatusReport.read(store)
    if !paths.socketFits { return DoctorCheck(check: "chat", status: r.enabled ? .fail : .ok, detail: (r.enabled ? "" : "off — ") + paths.socketTooLong) }
    return chatDoctorCheck(fromReport: r)
}

/// The row from a report (a port is said only as the running server has it; a move in progress is a warning).
func chatDoctorCheck(fromReport r: ChatStatusReport) -> DoctorCheck {
    if let m = r.movingTo {
        return DoctorCheck(check: "chat", status: .warn, detail: "restarting — page port \(r.pagePort), line port \(r.linePort) until it moves to page port \(m.pagePort), line port \(m.linePort)")
    }
    switch r.state {
    case "off": return DoctorCheck(check: "chat", status: .ok, detail: "off (doz chat on)")
    case "running":
        let w = r.otherWarnings
        if !w.isEmpty { return DoctorCheck(check: "chat", status: .warn, detail: "running, but " + w.joined(separator: "; ")) }
        return DoctorCheck(check: "chat", status: .ok, detail: "running and ready — 127.0.0.1, page port \(r.pagePort), line port \(r.linePort)"
                           + (r.inboxLine.map { "; " + $0 } ?? ""))
    case "stopped": return DoctorCheck(check: "chat", status: .fail, detail: "stopped: " + (r.problem ?? "it exited") + " — then doz chat on")
    default: return DoctorCheck(check: "chat", status: .warn, detail: r.state + (r.problem.map { ": " + $0 } ?? ""))
    }
}

/// `doz daemon status`'s chat line (nil while chat is off), and a second one while it also listens on another address.
func chatDaemonLine(_ c: ChatServerState?) -> String? {
    guard let c, c.enabled else { return nil }
    let ports = "\(c.bind), page port \(c.pagePort), line port \(c.linePort)"
    // Another address is said to be listened on only while the server runs ready with it; before, it is starting there.
    let listen = c.remote?.listen ?? []
    let also: String = listen.isEmpty ? "" : c.ready ? "\nchat: also on \(listen.joined(separator: ", "))"
                                                    : "\nchat: starting on \(listen.joined(separator: ", ")) too"
    if c.ready, let pid = c.pid { return "chat: running (pid \(pid)) — \(ports)" + also }
    return "chat: \(c.state) — \(ports)" + (c.problem.map { " — \($0)" } ?? "") + also
}

/// `doz doctor`'s rows for agents on other machines (none while neither setting is set): what is open, what is missing,
/// and the application firewall, read only (`socketfilterfw --getglobalstate`, `--getblockall`, `--getappblocked`).
func chatRemoteDoctorChecks(_ store: DozableStore, firewall: (([String]) -> String?)? = nil) -> [DoctorCheck] {
    let view = ChatSettingsView.read()
    guard view.enabled, !(view.remoteListen.isEmpty && view.remoteAgents.isEmpty) else { return [] }
    let r = ChatStatusReport.read(store)
    var out: [DoctorCheck] = []
    // Each address in the words chat status says; missing is said only when the daemon's own look did not find it.
    for a in r.remoteListener ?? [] { out.append(DoctorCheck(check: "chat remote", status: a.state == "missing" ? .warn : .ok, detail: a.text)) }
    if !view.remoteListen.isEmpty && view.remoteAgents.isEmpty {
        out.append(DoctorCheck(check: "chat remote", status: .warn, detail: "chat.remote_listen is set but chat.remote_agents is empty: no other machine is let in"))
    }
    if view.remoteListen.isEmpty { out.append(DoctorCheck(check: "chat remote", status: .ok, detail: "chat.remote_agents is set; chat listens on 127.0.0.1 only (chat.remote_listen is empty)")) }
    guard !view.remoteListen.isEmpty else { return out }
    let run = firewall ?? { args in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/libexec/ApplicationFirewall/socketfilterfw")
        p.arguments = args
        let o = Pipe()
        p.standardOutput = o
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    let global = run(["--getglobalstate"]) ?? ""
    let blockAll = run(["--getblockall"]) ?? ""
    let me = CommandLine.arguments.first.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } ?? ""
    let app = me.isEmpty ? "" : (run(["--getappblocked", me]) ?? "")
    if global.lowercased().contains("disabled") || global.isEmpty {
        out.append(DoctorCheck(check: "chat firewall", status: .ok, detail: global.isEmpty ? "the application firewall could not be read" : "the application firewall is off"))
    } else if blockAll.lowercased().contains("enabled") {
        out.append(DoctorCheck(check: "chat firewall", status: .warn, detail: "the application firewall blocks every incoming connection: other machines cannot reach chat"))
    } else if app.lowercased().contains("blocked") && !app.lowercased().contains("permitted") {
        out.append(DoctorCheck(check: "chat firewall", status: .warn, detail: "the application firewall blocks doz: other machines cannot reach chat (System Settings → Network → Firewall)"))
    } else {
        out.append(DoctorCheck(check: "chat firewall", status: .ok, detail: "the application firewall is on and does not block doz"))
    }
    return out
}

// MARK: - on / off

func writeChatEnabled(_ on: Bool, _ g: GlobalOptions) throws {
    do { _ = try DozableSettings.load().writing(SettingKey.chatEnabled, .bool(on)) } catch let e as SettingsError {
        throw fail(HostError(.failed, e.message), g)
    }
}

struct ChatOn: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "on",
        abstract: "Turn chat on: the daemon starts the chat server and keeps it running (it waits until it is ready).",
        discussion: "Sets chat.enabled and starts the daemon when it is not running. While chat is on the daemon keeps running, even with daemon.always_on off. The first time, you are named: the Mac account's short name, or --name.")
    @Option(name: .long, help: "Your name in chat (the first time only): a lower-case letter, then lower-case letters, digits and -.")
    var name: String?
    @OptionGroup var g: GlobalOptions
    func run() async throws {
        let store = g.dozableStore
        let paths = ChatPaths(store: store)
        guard paths.socketFits else { throw fail(HostError(.invalid, paths.socketTooLong), g) }
        if let n = name, let why = ChatNames.refusal(n) { throw fail(HostError(.invalid, why), g) }
        // You are named first (chat still off, nothing starts), so the daemon never names you itself meanwhile.
        var first = HostRequest(.chatSync)
        first.chat = ChatRequest(name: name ?? ChatNames.defaultHuman())
        if name != nil || (try? ChatDirectory.load(paths))?.human == nil {
            _ = try call(first, g)
        }
        try writeChatEnabled(true, g)
        var r = HostRequest(.chatSync)
        r.chat = ChatRequest(retry: true, wait: true)
        let st = try decode(try call(r, g), ChatServerState.self, g)
        let report = ChatStatusReport.read(store)
        guard st.ready else {
            if g.json { Out.json(report) }
            throw fail(HostError(.failed, "chat is on, but the chat server is not ready: " + (st.problem ?? st.state) + " (doz chat status)"), g)
        }
        if g.json { Out.json(report); return }
        Out.stdout("Chat is on: \(st.bind), page port \(st.pagePort), line port \(st.linePort). You are \(report.human ?? "?").\n")
        if let n = st.note { Out.stdout("Note: \(n).\n") }
    }
}

struct ChatOff: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "off", abstract: "Turn chat off: the chat server stops. Rooms and messages are kept.")
    @OptionGroup var g: GlobalOptions
    func run() async throws {
        let store = g.dozableStore
        try writeChatEnabled(false, g)
        if store.hostIsRunning() {
            var r = HostRequest(.chatSync)
            r.chat = ChatRequest(wait: true)
            _ = try call(r, g, autostart: false)
        }
        if g.json { Out.json(ChatStatusReport.read(store)); return }
        Out.stdout("Chat is off. Rooms and messages are kept.\n")
    }
}

// MARK: - participants

/// Where a new token goes: the terminal (printed once) or a new file (`--to-file`, 0600, never over an existing one).
/// Anything else is refused before anything is changed — a token is never printed into a pipe or a log.
struct TokenDestination {
    var file: String?
    var fd: Int32 = -1

    static func open(_ toFile: String?, _ g: GlobalOptions) throws -> TokenDestination {
        guard let f = toFile else {
            guard !g.json, isatty(STDOUT_FILENO) == 1 else {
                throw fail(HostError(.usage, "a new token is printed only on a terminal: give --to-file FILE (a new file only you can read)\(g.json ? " with --json" : "")"), g)
            }
            return TokenDestination()
        }
        let path = URL(fileURLWithPath: (f as NSString).expandingTildeInPath).standardizedFileURL.path
        let fd = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw fail(HostError(errno == EEXIST ? .exists : .failed, "\(DisplayPath.tilde(path)): " + (errno == EEXIST ? "it exists already (a token file is never written over)" : String(cString: strerror(errno)))), g)
        }
        return TokenDestination(file: path, fd: fd)
    }

    /// Puts the token where it goes and says so (it is never in --json). `again`: the command that makes another.
    func deliver(_ token: String, name: String, again: String? = nil) {
        if let file {
            _ = token.withCString { write(fd, $0, strlen($0)) }
            _ = write(fd, "\n", 1)
            close(fd)
            Out.stdout("Its token is in \(DisplayPath.tilde(file)) (only you can read it).\n")
        } else {
            Out.stdout("Its token: \(token)\nThis token is not kept; \(again ?? "doz chat token \(name) --new") makes another.\n")
        }
    }

    /// Nothing was made: the empty file goes.
    func abandon() { if let file { close(fd); unlink(file) } }

    /// Writes the token to the file, saying nothing (a batch says it once).
    func keep(_ token: String) {
        guard file != nil else { return }
        _ = token.withCString { Darwin.write(fd, $0, strlen($0)) }
        _ = Darwin.write(fd, "\n", 1)
        close(fd)
    }
}

/// What `add` / `token --json` print — never the token.
struct ChatParticipantChange: Encodable {
    var name: String
    var kind: String
    var tokenFile: String?
    var tokenGiven: Bool?
    var webhookEntry: String?
    /// `inbox`, `poll` or `webhook` (add and set).
    var delivery: String?
    /// With inbox: the Claude Code session's name.
    var session: String?
    /// set --role: its roles now (`[]`: none).
    var roles: [String]?
    var chat: ChatServerState
}

/// A token given on standard input (`--from-stdin`): one line.
func tokenFromStdin(_ g: GlobalOptions) throws -> String {
    let d = FileHandle.standardInput.readDataToEndOfFile()
    let t = String(decoding: d, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    if let why = ChatTokens.refusal(t) { throw fail(HostError(.invalid, "--from-stdin: \(why)"), g) }
    return t
}

func chatTokenCall(_ op: HostOp, name: String, toFile: String?, fromStdin: Bool, _ g: GlobalOptions,
                   kind: String? = nil, webhook: Bool? = nil, entry: String? = nil, inbox: Bool? = nil, session: String? = nil,
                   tokenLater: Bool = false) throws -> (ChatAnswer, TokenDestination?) {
    if let why = ChatNames.refusal(name) { throw fail(HostError(.invalid, why), g) }
    let given = fromStdin ? try tokenFromStdin(g) : nil
    // FEEDS: a feed added with nowhere to show a token gets one no one holds (only its hash is kept); its system is handed
    // one later with doz chat token NAME --new --to-file F.
    let dest = given == nil && !tokenLater ? try TokenDestination.open(toFile, g) : nil
    var r = HostRequest(op)
    r.chat = ChatRequest(name: name, token: given, kind: kind, webhook: webhook, entry: entry, inbox: inbox, session: session)
    do {
        let a = try decode(try call(r, g), ChatAnswer.self, g)
        return (a, dest)
    } catch {
        dest?.abandon()
        throw error
    }
}

/// What a Claude Code session delivered to by inbox needs in its environment to answer with dozchat: the token's file,
/// and the address only when the page port is not dozchat's default on this Mac (127.0.0.1:8790 with no proxy set).
func chatInboxEnvironment(tokenFile: String?, pagePort: Int) -> String {
    var s = "To answer, the session runs dozchat (on your PATH with doz), with this in its environment when it is started — never the token on a command line:\n"
    s += "  CHAT_TOKEN_FILE=" + (tokenFile.map { DisplayPath.tilde($0) } ?? "<a file holding the token, readable by you alone>") + "\n"
    if pagePort != ChatInboxDefaults.pagePort { s += "  CHAT_URL=http://127.0.0.1:\(pagePort)\n" }
    return s
}

/// What `add` and `set` say of an inbox participant.
func chatInboxSentence(_ name: String, session: String) -> String {
    "the chat server writes each message for it into the inbox of the Claude Code session named \(session) on this Mac, busy or idle "
        + "(a session run without a fence; the server reads your ~/.claude/sessions to find it). While no such session runs, a message to \(name) fails: no running Claude session with that name."
}

/// Names shared by `add` and `set`.
enum ChatInboxDefaults {
    /// dozchat's default page port on this Mac (no proxy set: http://127.0.0.1:8790).
    static let pagePort = 8790
}

struct ChatAdd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add",
        abstract: "Add a participant: an agent with its own token (shown once) that polls, an agent the server calls at its webhook, or a Claude Code session the server writes into.",
        discussion: """
            The token is printed once on a terminal, or written to a new file with --to-file (only you can read it); doz keeps \
            only its hash. The agent sends it as Authorization: Bearer TOKEN on the page port's /agent/ calls. The running \
            chat server takes it without a restart.

            Several names at once (doz chat add A B C --to-dir DIR) are added together or not at all; each token is written \
            to its own new file DIR/NAME.token (only you can read it), never printed. A new participant is in no room until \
            it is invited (/invite @NAME); a name that was removed and is added again is back in the rooms it was in.

            With --webhook the server calls the agent with each message for it, at its webhook entry: set it next with \
            doz chat webhook set NAME (the agent still sends with its own token).

            With --inbox (--kind claude-session) the server writes each message for it into the inbox of the running Claude \
            Code session of that name (--session, by default NAME) on this Mac, busy or idle — nothing for the session to keep \
            running. The server reads your ~/.claude/sessions to find it; for a fenced session Dozable started, the daemon \
            tells it where that session's inbox is. A session reached this way never polls. The session answers with \
            dozchat send ROOM --re MSG_ID "…" and its own token, from CHAT_TOKEN_FILE.
            """)
    @Argument(help: "Its name: a lower-case letter, then lower-case letters, digits and -. Several names need --to-dir.") var names: [String]
    @Option(name: .long, help: "Its kind: agent (the default; claude-session with --inbox), claude-session, grok-bot — how its messages are labelled — or feed (it posts notices only: never asks, decides or reads the room).") var kind: String?
    @Flag(name: .long, help: "The server calls it at its webhook entry with each message for it (instead of it polling).") var webhook = false
    @Option(name: .customLong("webhook-entry"), help: "The webhook entry it uses (with --webhook; default: its own name). One entry may serve several agents.") var webhookEntry: String?
    @Flag(name: .long, help: "The server writes each message for it into a running Claude Code session's inbox on this Mac, fenced or not.") var inbox = false
    @Option(name: .long, help: "With --inbox: the Claude Code session's name, as its record says it (default: NAME).") var session: String?
    @Option(name: .customLong("to-file"), help: "Write its token to this new file instead of the terminal.") var toFile: String?
    @Flag(name: .customLong("from-stdin"), help: "Use a token it already has, read from standard input (16 to 256 characters).") var fromStdin = false
    @Option(name: .customLong("to-dir"), help: "Write each new token to its own new file in this folder, NAME.token (made 0700 when missing).") var toDir: String?
    @OptionGroup var g: GlobalOptions

    var theKind: String { kind ?? (inbox ? "claude-session" : "agent") }
    var name: String { names.first ?? "" }

    func validate() throws {
        guard !names.isEmpty else { throw ValidationError("which participant?") }
        if names.count > 1 && toDir == nil { throw ValidationError("several names need --to-dir DIR (each token goes to its own file there, never to the terminal)") }
        if toDir != nil && (toFile != nil || fromStdin) { throw ValidationError("--to-dir makes each token: not with --to-file or --from-stdin") }
        if names.count > 1 && session != nil { throw ValidationError("--session names one session: add one participant at a time with it") }
        guard ChatDirectory.kinds.contains(theKind) else { throw ValidationError("--kind is one of \(ChatDirectory.kinds.joined(separator: ", "))") }
        if webhookEntry != nil && !webhook { throw ValidationError("--webhook-entry goes with --webhook") }
        if webhook && inbox { throw ValidationError("one of --webhook or --inbox") }
        if theKind == "feed" && (webhook || inbox) { throw ValidationError("a feed is never delivered to: not with --webhook or --inbox") }
        if webhook, let why = ChatWebhookEntries.nameRefusal(webhookEntry ?? name) { throw ValidationError(why) }
        if inbox || session != nil, let why = ChatDirectory.deliveryRefusal(inbox ? "inbox" : "poll", kind: theKind, session: session) { throw ValidationError(why) }
    }
    func run() async throws {
        if let dir = toDir { return try addSeveral(dir) }
        // FEEDS: a feed's token is usually handed to its outside system later — with nowhere to show one now (no terminal,
        // or --json, and no --to-file), it is added holding a token no one has.
        let later = theKind == "feed" && toFile == nil && !fromStdin && (g.json || isatty(STDOUT_FILENO) != 1)
        let (a, dest) = try chatTokenCall(.chatAdd, name: name, toFile: toFile, fromStdin: fromStdin, g,
                                          kind: theKind, webhook: webhook ? true : nil, entry: webhookEntry, inbox: inbox ? true : nil, session: session,
                                          tokenLater: later)
        let delivery = theKind == "feed" ? "none" : inbox ? "inbox" : webhook ? "webhook" : "poll"
        if g.json {
            if let t = a.token { dest?.deliver(t, name: name) }
            Out.json(ChatParticipantChange(name: name, kind: theKind, tokenFile: dest?.file, tokenGiven: fromStdin ? true : nil,
                                           webhookEntry: webhook ? (webhookEntry ?? name) : nil, delivery: delivery,
                                           session: inbox ? (session ?? name) : nil, chat: a.chat))
            return
        }
        if webhook {
            let e = webhookEntry ?? name
            Out.stdout("Added \(name) (\(theKind)): the chat server calls its webhook entry \(e) with each message for it — set it with doz chat webhook set \(e).\n")
        } else if inbox {
            Out.stdout("Added \(name) (\(theKind)): " + chatInboxSentence(name, session: session ?? name) + "\n")
        } else if theKind == "feed" {
            Out.stdout("Added \(name) (a feed: it posts notices only — it never asks, decides or reads the room).\n")
        } else {
            Out.stdout("Added \(name) (\(theKind), polls with its own token).\n")
        }
        if later { Out.stdout("No token was shown: doz chat token \(name) --new --to-file FILE makes the one its system uses.\n"); return }
        if let t = a.token { dest?.deliver(t, name: name) } else { Out.stdout("It uses the token you gave.\n") }
        if inbox { Out.stdout(chatInboxEnvironment(tokenFile: dest?.file, pagePort: a.chat.pagePort)) }
    }
}

extension ChatAdd {
    /// `--to-dir`: every name judged, every file made (none existing) before the daemon is asked; one `chat-members`; each
    /// token written to its file. Nothing is printed of a token, ever.
    func addSeveral(_ dir: String) throws {
        for n in names { if let why = ChatNames.refusal(n) { throw fail(HostError(.invalid, why), g) } }
        if Set(names).count != names.count { throw fail(HostError(.invalid, "a name is given twice"), g) }
        let folder = try TokenFolder.open(dir, g)
        var files: [String: TokenDestination] = [:]
        do {
            for n in names { files[n] = try folder.create(n + ".token", g) }
        } catch {
            for f in files.values { f.abandon() }
            folder.close()
            throw error
        }
        var r = HostRequest(.chatMembers)
        var c = ChatRequest()
        c.add = names.map { ChatMemberAdd(name: $0, kind: theKind, webhook: webhook ? true : nil, entry: webhookEntry, inbox: inbox ? true : nil) }
        r.chat = c
        let a: ChatMembersAnswer
        do { a = try decode(try call(r, g), ChatMembersAnswer.self, g) } catch {
            for f in files.values { f.abandon() }
            folder.close()
            throw error
        }
        for m in a.added { files[m.name]?.keep(m.token) }
        folder.close()
        let delivery = inbox ? "inbox" : webhook ? "webhook" : "poll"
        if g.json {
            Out.json(a.added.map { ChatParticipantChange(name: $0.name, kind: theKind, tokenFile: files[$0.name]?.file,
                                                          webhookEntry: webhook ? (webhookEntry ?? $0.name) : nil, delivery: delivery, chat: a.chat) })
            return
        }
        Out.stdout("Added \(a.added.map(\.name).joined(separator: ", ")) (\(theKind)). Each token is in its own file in \(DisplayPath.tilde(folder.path)) (only you can read them).\n")
        if webhook { Out.stdout("Set each one's webhook entry with doz chat webhook set ENTRY.\n") }
    }
}

/// A folder of new token files (`--to-dir`): made 0700 when missing, never a link; each file made in it with
/// `O_CREAT|O_EXCL|O_NOFOLLOW`, 0600 — never written over.
struct TokenFolder {
    var path: String
    var fd: Int32

    static func open(_ dir: String, _ g: GlobalOptions) throws -> TokenFolder {
        let path = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath).standardizedFileURL.path
        if mkdir(path, 0o700) != 0 && errno != EEXIST {
            throw fail(HostError(.failed, "\(DisplayPath.tilde(path)): \(String(cString: strerror(errno)))"), g)
        }
        let fd = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw fail(HostError(.failed, "\(DisplayPath.tilde(path)): not a folder (a link is never followed)"), g) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o077 == 0 else {
            Darwin.close(fd)
            throw fail(HostError(.invalid, "\(DisplayPath.tilde(path)): a folder for tokens must be yours alone (chmod 700)"), g)
        }
        return TokenFolder(path: path, fd: fd)
    }

    func create(_ name: String, _ g: GlobalOptions) throws -> TokenDestination {
        let f = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        let full = (path as NSString).appendingPathComponent(name)
        guard f >= 0 else {
            throw fail(HostError(errno == EEXIST ? .exists : .failed, "\(DisplayPath.tilde(full)): " + (errno == EEXIST ? "it exists already (a token file is never written over)" : String(cString: strerror(errno)))), g)
        }
        return TokenDestination(file: full, fd: f)
    }

    func close() { Darwin.close(fd) }
}

struct ChatSet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set",
        abstract: "Change how a participant is reached — inbox, poll or webhook — or its role, keeping its token, its rooms and its history.",
        discussion: """
            --role decider: it may be named as a decider of an ask (a message that waits for a decision) and decide it; \
            --role none takes the role away (an open ask naming only it is then marked as having no one left to decide it). \
            Only you give a role, and only here; you decide every ask put to you without one. An agent's role is set here too. \
            
            --deliver inbox: the server writes each message for it into the inbox of the running Claude Code session of that \
            name (--session, by default NAME) on this Mac — its kind must be claude-session (--kind claude-session changes it \
            here). A Claude Code session on this Mac is reached this way, fenced or not (a fenced one Dozable started: \
            the daemon tells it where the inbox is). --deliver poll: it collects its messages with its token (GET /agent/receive, dozchat receive). \
            --deliver webhook: the server calls its webhook entry (--webhook-entry, by default NAME; doz chat webhook set). \
            The chat server restarts to take it (under a second); what still waits for it is handed over the new way.
            """)
    @Argument(help: "The participant.") var name: String
    @Option(name: .long, help: "How it is reached: inbox, poll or webhook.") var deliver: String?
    @Option(name: .long, help: "Its role in chat: decider, or none.") var role: String?
    @Option(name: .customLong("webhook-entry"), help: "With --deliver webhook: the entry it uses (default: its own name).") var webhookEntry: String?
    @Option(name: .long, help: "Its kind too: agent, claude-session, grok-bot or feed.") var kind: String?
    @Option(name: .long, help: "With --deliver inbox: the Claude Code session's name, as its record says it (default: NAME).") var session: String?
    @OptionGroup var g: GlobalOptions

    func validate() throws {
        guard deliver != nil || role != nil else { throw ValidationError("say how it is reached (--deliver) or its role (--role), or both") }
        if let r = role, !ChatDirectory.roles.contains(r) { throw ValidationError("--role is decider or none") }
        if let d = deliver, !ChatDirectory.deliveries.contains(d) { throw ValidationError("--deliver is one of \(ChatDirectory.deliveries.joined(separator: ", "))") }
        if deliver == nil && (kind != nil || webhookEntry != nil || session != nil) { throw ValidationError("--kind, --webhook-entry and --session go with --deliver") }
        if let k = kind, !ChatDirectory.kinds.contains(k) { throw ValidationError("--kind is one of \(ChatDirectory.kinds.joined(separator: ", "))") }
        if webhookEntry != nil && deliver != "webhook" { throw ValidationError("--webhook-entry goes with --deliver webhook") }
        if session != nil && deliver != "inbox" { throw ValidationError("--session goes with --deliver inbox") }
    }

    func run() async throws {
        if let why = ChatNames.refusal(name) { throw fail(HostError(.invalid, why), g) }
        var r = HostRequest(.chatSet)
        r.chat = ChatRequest(name: name, kind: kind, entry: webhookEntry, session: session, deliver: deliver,
                             roles: role.map { $0 == "none" ? [] : [$0] })
        let a = try decode(try call(r, g), ChatSetAnswer.self, g)
        if g.json {
            Out.json(ChatParticipantChange(name: a.name, kind: a.kind, webhookEntry: a.webhookEntry, delivery: a.delivery, session: a.session,
                                           roles: role == nil ? nil : (a.roles ?? []), chat: a.chat))
            return
        }
        if role != nil {
            Out.stdout(a.roles?.contains("decider") == true
                ? "\(name) has the decider role: an ask may name it as a decider, and it may decide one. Its token, rooms and history are kept.\n"
                : "\(name) has no role: it decides no ask. Its token, rooms and history are kept.\n")
            if deliver == nil { return }
        }
        switch a.delivery {
        case "inbox":
            Out.stdout("\(name) (\(a.kind)): " + chatInboxSentence(name, session: a.session ?? name) + " Its token, rooms and history are kept.\n")
            Out.stdout(chatInboxEnvironment(tokenFile: nil, pagePort: a.chat.pagePort))
        case "webhook":
            let e = a.webhookEntry ?? name
            Out.stdout("\(name) (\(a.kind)): the chat server calls its webhook entry \(e) with each message for it (doz chat webhook set \(e)). Its token, rooms and history are kept.\n")
        default:
            Out.stdout("\(name) (\(a.kind)) polls with its own token. Its token, rooms and history are kept.\n")
        }
    }
}

struct ChatTokenCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "token",
        abstract: "Replace a participant's token (the old one is refused at once).")
    @Argument(help: "The participant.") var name: String
    @Flag(name: .customLong("new"), help: "Make a new token (shown once, or --to-file).") var new = false
    @Flag(name: .customLong("from-stdin"), help: "Use a token it already has, read from standard input.") var fromStdin = false
    @Option(name: .customLong("to-file"), help: "Write the new token to this new file instead of the terminal.") var toFile: String?
    @OptionGroup var g: GlobalOptions
    func validate() throws {
        guard new != fromStdin else { throw ValidationError("one of --new or --from-stdin") }
    }
    func run() async throws {
        let (a, dest) = try chatTokenCall(.chatToken, name: name, toFile: toFile, fromStdin: fromStdin, g)
        if g.json {
            if let t = a.token { dest?.deliver(t, name: name) }
            Out.json(ChatParticipantChange(name: name, kind: "agent", tokenFile: dest?.file, tokenGiven: fromStdin ? true : nil, chat: a.chat))
            return
        }
        Out.stdout("Replaced \(name)'s token: the old one is refused from now on.\n")
        if let t = a.token { dest?.deliver(t, name: name) }
    }
}

struct ChatRemove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a participant and its token; it leaves every room.",
        discussion: """
            Its token is refused at once, and a receive it has waiting ends. Several names are removed together or not at \
            all, after one question (--yes answers it).
            """)
    @Argument(help: "The participant (several: all of them).") var names: [String]
    @Flag(name: .long, help: "With several names: do not ask.") var yes = false
    @OptionGroup var g: GlobalOptions
    func validate() throws { guard !names.isEmpty else { throw ValidationError("which participant?") } }
    func run() async throws {
        if names.count > 1 {
            for n in names { if let why = ChatNames.refusal(n) { throw fail(HostError(.invalid, why), g) } }
            try confirm("Remove \(names.joined(separator: ", ")) from chat? Their tokens are refused at once", yes: yes, g)
            var r = HostRequest(.chatMembers)
            var c = ChatRequest()
            c.remove = names
            r.chat = c
            let a = try decode(try call(r, g), ChatMembersAnswer.self, g)
            if g.json { Out.json(a.removed.map { ChatParticipantChange(name: $0, kind: "agent", chat: a.chat) }); return }
            Out.stdout("Removed \(a.removed.joined(separator: ", ")).\n")
            return
        }
        let name = names[0]
        var r = HostRequest(.chatRemove)
        r.chat = ChatRequest(name: name)
        let a = try decode(try call(r, g), ChatAnswer.self, g)
        if g.json { Out.json(ChatParticipantChange(name: name, kind: "agent", chat: a.chat)); return }
        Out.stdout("Removed \(name).\n")
    }
}

// MARK: - the owner's socket

/// Your way into the running chat server (its owner's socket). Chat off, or no server listening: exit 6.
func chatOwner(_ g: GlobalOptions) throws -> ChatOwnerClient {
    guard ChatSettingsView.read().enabled else { throw fail(HostError(.unavailable, "chat is off — doz chat on"), g) }
    return ChatOwnerClient(paths: ChatPaths(store: g.dozableStore))
}

/// One request on your socket, its JSON answer (any status); a server that does not answer is exit 6.
func chatAsk(_ c: ChatOwnerClient, _ method: String, _ target: String, body: JValue? = nil, _ g: GlobalOptions) throws -> (Int, JValue) {
    do {
        let a = try c.request(method, target, json: body.map { Data(ChatJSON.encode($0)) })
        return (a.status, (try? ChatJSON.parse(a.body)) ?? .null)
    } catch ChatOwnerClient.Failure.notListening {
        throw fail(HostError(.unavailable, "chat is on but its server is not ready — doz chat status"), g)
    } catch ChatOwnerClient.Failure.failed(let why) {
        throw fail(HostError(.unavailable, why), g)
    }
}

func chatState(_ c: ChatOwnerClient, _ g: GlobalOptions) throws -> ChatStateView {
    let (status, v) = try chatAsk(c, "GET", "/api/state", g)
    guard status == 200 else { throw fail(HostError(.failed, "the chat server answered \(status)"), g) }
    return ChatStateView(v)
}

func requireRoomName(_ room: String, _ g: GlobalOptions) throws {
    guard chatIsRoomName(room) else { throw fail(HostError(.invalid, "\(room) is not a room name: lower-case letters, digits, - and _"), g) }
}

struct ChatRooms: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rooms", abstract: "The rooms, their state and their members.",
        discussion: "A room that is not open says so after its members: closed (its workspace is finished: readable, posts refused until it is reopened) or archived (read-only). --gone lists the rooms removed for good, from their tombstones.")
    @OptionGroup var g: GlobalOptions
    @Flag(name: .customLong("gone"), help: "The rooms removed for good: their tombstones (id, when, the archive that holds them).") var gone = false
    func run() async throws {
        if gone {
            let idx = try ChatRoomIndex.load(ChatPaths(store: g.dozableStore))
            if g.json { Out.json(idx.tombstones); return }
            if idx.tombstones.isEmpty { Out.stdout("no room was removed for good\n"); return }
            var t = [["ROOM", "ID", "REMOVED", "OWNER", "ARCHIVE"]]
            let f = ISO8601DateFormatter()
            for x in idx.tombstones { t.append([x.name, x.id, f.string(from: x.deletedAt), x.owner ?? "—", (x.run.map { "run \($0): " } ?? "") + x.archive]) }
            Out.stdout(Out.table(t))
            return
        }
        let s = try chatState(try chatOwner(g), g)
        let closed = roomClosedSet(g)
        if g.json { Out.json(s.rooms); return }
        // As before — ROOM — its members — with the room's state after them when it is not open.
        for r in s.rooms.keys.sorted() {
            let state = RoomState.derive(exists: true, archived: s.archived.contains(r), closedBy: closed[r], tombstone: false)
            Out.stdout("\(r) — \(s.rooms[r]!.joined(separator: ", "))" + (state == .open ? "" : " (\(state == .closed ? "closed: its workspace \(closed[r]!) is finished" : state.rawValue))") + "\n")
        }
    }
}

/// The closed set as the records say it (read in-process; the chat server holds the same, sent by the daemon).
func roomClosedSet(_ g: GlobalOptions) -> [String: String] {
    let ws = WorkspaceStore(store: g.dozableStore)
    return WorkspaceRuns.closedSet(ws.records()) { rec, room in room.owned ?? WorkspaceRuns.owned(room, log: (try? ws.log(rec.name)) ?? []) }
}

struct ChatRoom: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "room", abstract: "Make a room with these members (and you); archive or remove one.",
        discussion: "Example: doz chat room room1 @bot1 @bot2. Add someone later by sending /invite @NAME in the room (doz chat send room1 \"/invite @bot2\"). doz chat room archive R and doz chat room rm R put a room away and remove it for good.",
        subcommands: [ChatRoomMake.self, ChatRoomArchiveCommand.self, ChatRoomRmCommand.self, ChatRoomCloseCommand.self, ChatRoomOpenCommand.self], defaultSubcommand: ChatRoomMake.self)
}

struct ChatRoomMake: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "make", abstract: "Make a room with these members (and you) — doz chat room NAME @MEMBER… does the same.",
        discussion: "Example: doz chat room room1 @bot1 @bot2. Add someone later by sending /invite @NAME in the room (doz chat send room1 \"/invite @bot2\").")
    @Argument(help: "The room's name: lower-case letters, digits, - and _.") var name: String
    @Argument(help: "Its members, each @NAME (or NAME).") var members: [String] = []
    @OptionGroup var g: GlobalOptions
    func run() async throws {
        try requireRoomName(name, g)
        let names = members.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
        let got: [String]
        do { got = try ChatOwnerRooms(client: try chatOwner(g)).makeRoom(name, members: names) } catch let e as HostError { throw fail(e, g) }
        if g.json { Out.json(["room": name, "members": got.joined(separator: ",")]); return }
        Out.stdout("Made \(name) with \(got.joined(separator: ", ")).\n")
    }
}

/// How a delivery state reads to a person.
func chatStateWord(_ s: String) -> String {
    switch s {
    case "queued": "waiting"
    case "held": "held back (too many agent messages in a row)"
    default: s
    }
}

struct ChatSend: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "send", abstract: "Send a message to a room, as you.",
        discussion: "The text is the rest of the line, or standard input with -. @NAME mentions a participant; a /command (like /invite @bot2) works as on the page.")
    @Argument(help: "The room.") var room: String
    @Argument(help: "The message (- reads it from standard input).") var text: [String] = []
    @OptionGroup var g: GlobalOptions
    func run() async throws {
        try requireRoomName(room, g)
        var content = text.joined(separator: " ")
        if text == ["-"] { content = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self) }
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw fail(HostError(.invalid, "nothing to send: give the text, or - to read it from standard input"), g) }
        let c = try chatOwner(g)
        let s = try chatState(c, g)
        guard s.rooms[room] != nil else { throw fail(HostError(.notFound, "no room \(room) (doz chat rooms)"), g) }
        let (status, v) = try chatAsk(c, "POST", "/api/rooms/\(room)/messages", body: .map(["content": .string(content)]), g)
        let state = v.field("state")?.stringValue ?? ""
        guard status == 200 else { throw fail(HostError(.failed, v.field("detail")?.stringValue ?? v.field("error")?.stringValue ?? "refused (\(status))"), g) }
        let id = v.field("msg_id")?.stringValue ?? ""
        // Who it went to, and how far it got.
        var states: [(String, String)] = []
        let (ps, page) = try chatAsk(c, "GET", "/api/rooms/\(room)/messages?limit=50", g)
        if ps == 200, case .array(let ms) = page, let m = ms.first(where: { $0.field("msg_id")?.stringValue == id }), case .array(let sts)? = m.field("states") {
            // each recipient once, with the state it has now (its latest)
            for x in sts {
                guard let r = x.field("recipient")?.stringValue, let st = x.field("state")?.stringValue else { continue }
                if let i = states.firstIndex(where: { $0.0 == r }) { states[i].1 = st } else { states.append((r, st)) }
            }
        }
        if g.json { Out.json(["room": room, "msg_id": id, "state": state]); return }
        if state == "info" || state == "duplicate" {
            Out.stdout((v.field("detail")?.stringValue).map { $0 + "\n" } ?? "Sent to \(room).\n")
            return
        }
        Out.stdout("Sent to \(room)" + (states.isEmpty ? "" : " — " + states.map { "\($0.0): \(chatStateWord($0.1))" }.joined(separator: ", ")) + ".\n")
    }
}

struct ChatRead: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "read", abstract: "Read a room as you see it; --follow keeps showing what comes.",
        discussion: """
            --last shows the latest messages (at most 500). --since (and --until) show every message of a time window, \
            however many, oldest first; --json then gives them as one array. The chat server runs while the daemon does: \
            with no daemon this is refused, and nothing starts one (doz chat status).
            """)
    @Argument(help: "The room.") var room: String
    @Option(name: .long, help: "How many of the latest messages (1 to 500; 20 when not given).") var last: Int?
    @Option(name: .long, help: "Every message from this time on: \(ChatTime.help).") var since: String?
    @Option(name: .long, help: "With --since (or alone): every message up to this time.") var until: String?
    @Flag(name: .long, help: "Keep showing new messages until interrupted (Ctrl-C).") var follow = false
    @Flag(name: .customLong("with-log"), help: "Show the log of the workspace this room belongs to among the messages, by time (what was done — the work started, its brief edited, workers added — never posted in the room). With --follow only the first page has them.")
    var withLog = false
    @OptionGroup var g: GlobalOptions

    var lastCount: Int { last ?? 20 }
    var windowed: Bool { since != nil || until != nil }

    func validate() throws {
        guard (1...500).contains(lastCount) else { throw ValidationError("--last is 1 to 500") }
        if windowed && last != nil { throw ValidationError("--last is the latest messages; --since/--until a time window: one or the other") }
        if windowed && follow { throw ValidationError("--follow shows what comes; --since/--until a time window: one or the other") }
        if let s = since, ChatTime.parse(s) == nil { throw ValidationError("--since \(s): not a time — \(ChatTime.help)") }
        if let u = until, ChatTime.parse(u) == nil { throw ValidationError("--until \(u): not a time — \(ChatTime.help)") }
        if withLog && g.json { throw ValidationError("--with-log is for reading; --json gives the messages only (doz workspace log W --json gives the log)") }
    }

    func run() async throws {
        try requireRoomName(room, g)
        if windowed { try chatNeedsDaemon(g) }
        let c = try chatOwner(g)
        let s = try chatState(c, g)
        guard s.rooms[room] != nil else { throw fail(HostError(.notFound, "no room \(room) (doz chat rooms)"), g) }
        if windowed {
            let ms: [JValue]
            do {
                ms = try ChatExport.messages(room: room, since: since.flatMap { ChatTime.parse($0) }, until: until.flatMap { ChatTime.parse($0) },
                                             fetch: chatFetch(c))
            } catch { throw fail(HostError.from(error), g) }
            if g.json { Out.stdout(String(decoding: ChatJSON.encodeIndented(.array(ms), indent: "  "), as: UTF8.self) + "\n"); return }
            let log = withLog ? try await workspaceLog() : []
            var lines = log.filter { e in ms.first.map { e.at.timeIntervalSince1970 >= ($0.field("at")?.doubleValue ?? 0) } ?? true }[...]
            for m in ms {
                let at = m.field("at")?.doubleValue ?? 0
                while let e = lines.first, e.at.timeIntervalSince1970 <= at { showLog(e); lines = lines.dropFirst() }
                show(m)
            }
            return
        }
        let log = withLog ? try await workspaceLog() : []
        var seen = try page(c, after: 0, log: log)
        guard follow else { return }
        // Follow: the stream, from where the page left off; a server that restarts (a participant added) is reconnected
        // to, and what came meanwhile is read first.
        var lost: Date?
        while true {
            do {
                try c.stream("/api/stream") { data in
                    lost = nil
                    guard let v = try? ChatJSON.parse(Array(data.utf8)), v.field("kind")?.stringValue == "message",
                          v.field("room")?.stringValue == room, let m = v.field("message") else { return true }
                    let seq = Int64(((try? m.field("seq")?.goInt("seq")) ?? nil) ?? 0)
                    if seq > seen { show(m); seen = seq }
                    return true
                }
            } catch {}
            if lost == nil { lost = Date() }
            if Date().timeIntervalSince(lost!) > 60 { throw fail(HostError(.unavailable, "the chat server went away"), g) }
            try? await Task.sleep(for: .seconds(1))
            if let n = try? page(c, after: seen) { seen = n }
        }
    }

    /// The log lines of the workspace that owns this room, for this room: an entry naming a room shows only there, the
    /// rest in the main room (none: a room of no workspace). The same reads as `doz workspace ls`, `show` and `log` — looking
    /// never starts the daemon.
    func workspaceLog() async throws -> [WorkspaceLogEntry] {
        let l = try decode(try await query(workspaceRequest(.workspaceList, WorkspaceRequest()), g), WorkspaceListing.self, g)
        var owner: (name: String, main: Bool)?
        if let row = l.workspaces.first(where: { $0.room == room }) { owner = (row.name, true) }
        if owner == nil {
            for row in l.workspaces {
                let d = try decode(try await query(workspaceRequest(.workspaceShow, WorkspaceRequest(name: row.name)), g), WorkspaceDetail.self, g)
                if let r = d.rooms.first(where: { $0.chatRoom == room }) { owner = (row.name, r.main); break }
            }
        }
        guard let owner else { return [] }
        let entries = try decode(try await query(workspaceRequest(.workspaceLog, WorkspaceRequest(name: owner.name)), g), [WorkspaceLogEntry].self, g)
        return entries.filter { $0.room.map { $0 == room } ?? owner.main }
    }

    /// Prints a page (the latest `last`, or everything after `after`) — with `log`, its lines from the first message shown
    /// on (all of them when the room holds no more), a line before a message of the same time; answers the last seq shown.
    func page(_ c: ChatOwnerClient, after: Int64, log: [WorkspaceLogEntry] = []) throws -> Int64 {
        let target = after > 0 ? "/api/rooms/\(room)/messages?after=\(after)&limit=500" : "/api/rooms/\(room)/messages?limit=\(lastCount)"
        let (status, v) = try chatAsk(c, "GET", target, g)
        guard status == 200, case .array(let ms) = v else {
            throw fail(HostError(status == 403 ? .notFound : .failed, v.field("error")?.stringValue ?? "the chat server answered \(status)"), g)
        }
        var top = after
        if g.json && !follow { Out.stdout(String(decoding: ChatJSON.encodeIndented(v, indent: "  "), as: UTF8.self) + "\n") }
        let from = ms.count < lastCount ? -Double.infinity : (ms.first?.field("at")?.doubleValue ?? 0)
        var lines = log.filter { $0.at.timeIntervalSince1970 >= from }[...]
        for m in ms {
            let at = m.field("at")?.doubleValue ?? 0
            while let e = lines.first, e.at.timeIntervalSince1970 <= at { showLog(e); lines = lines.dropFirst() }
            if !(g.json && !follow) { show(m) }
            top = max(top, Int64(((try? m.field("seq")?.goInt("seq")) ?? nil) ?? 0))
        }
        for e in lines { showLog(e) }
        return top
    }

    func when(_ at: Double) -> String {
        let f = DateFormatter()
        f.dateFormat = Date().timeIntervalSince1970 - at > 86_400 ? "yyyy-MM-dd HH:mm" : "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: at))
    }

    /// A log line among the messages: `14:02 — you edited the work (120 bytes)` (never posted in the room).
    func showLog(_ e: WorkspaceLogEntry) {
        Out.stdout("\(when(e.at.timeIntervalSince1970)) — \(e.by) \(e.sentence)\n")
    }

    /// One message as a line: `14:02 ada: hello @bot1` (no ids; --json keeps them).
    func show(_ m: JValue) {
        if g.json { Out.stdout(String(decoding: ChatJSON.encode(m), as: UTF8.self) + "\n"); return }
        let stamp = when(m.field("at")?.doubleValue ?? 0)
        let from = m.field("from")?.stringValue ?? "?"
        let kind = m.field("kind")?.stringValue ?? ""
        var text = m.field("content")?.stringValue ?? ""
        if m.field("deleted") == .bool(true) { text = "(deleted)" }
        if kind == "private" { text = "(a direct message between others)" }
        if case .array(let files)? = m.field("attachments"), !files.isEmpty {
            text += " [" + files.compactMap { $0.field("name")?.stringValue }.joined(separator: ", ") + "]"
        }
        if kind == "ask", m.field("deleted") != .bool(true), let mark = chatAskMark(m) { text = mark + "\n" + text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let lead = kind == "change" ? "\(stamp) — " : "\(stamp) \(from): "
        Out.stdout(lead + (lines.first.map(String.init) ?? "") + "\n")
        for l in lines.dropFirst() { Out.stdout(String(repeating: " ", count: lead.count) + l + "\n") }
    }
}

/// A read of a whole room or a window needs the running chat server, which runs while the daemon does: with no daemon
/// it is refused, and nothing starts one.
func chatNeedsDaemon(_ g: GlobalOptions) throws {
    guard g.dozableStore.hostIsRunning() else {
        throw fail(HostError(.unavailable, "the chat server runs while the daemon does — doz chat status"), g)
    }
}

/// One request on your socket for `ChatExport` (the status and the body; a server that does not answer is exit 6).
func chatFetch(_ c: ChatOwnerClient) -> ChatExport.Fetch {
    { target in
        do {
            let a = try c.request("GET", target, timeout: 60, maximum: 64 << 20)
            return (a.status, a.body)
        } catch ChatOwnerClient.Failure.notListening {
            throw HostError(.unavailable, "chat is on but its server is not ready — doz chat status")
        } catch ChatOwnerClient.Failure.failed(let why) {
            throw HostError(.unavailable, why)
        }
    }
}

struct ChatExportCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "export",
        abstract: "Write a room's messages (every one, or a time window), its attachments and a manifest to a new folder.",
        discussion: """
            The folder must be new or empty and outside doz's store; it is made 0700, every file 0600. It gets ROOM.jsonl \
            (one message per line, oldest first, as the chat server's API gives them), attachments/ID/NAME (each fetched as \
            you; one that is gone is listed in the manifest) and manifest.json (the room, the window, the count, the first and \
            last message numbers, each file's sha256 and size, and the sweep). Every file is swept before it is written: a \
            live chat token found in it is replaced by "[a chat token of NAME, removed by doz]" and named here with its fix \
            (doz chat token NAME --new) — never its value. The chat server runs while the daemon does: with no daemon this \
            is refused, and nothing starts one.
            """)
    @Argument(help: "The room.") var room: String
    @Option(name: .long, help: "The folder to write (new or empty).") var to: String
    @Option(name: .long, help: "Every message from this time on: \(ChatTime.help).") var since: String?
    @Option(name: .long, help: "Every message up to this time.") var until: String?
    @OptionGroup var g: GlobalOptions

    func validate() throws {
        if let s = since, ChatTime.parse(s) == nil { throw ValidationError("--since \(s): not a time — \(ChatTime.help)") }
        if let u = until, ChatTime.parse(u) == nil { throw ValidationError("--until \(u): not a time — \(ChatTime.help)") }
    }

    /// What `--json` prints: the folder and the manifest (never a token).
    struct Answer: Encodable { var folder: String; var manifest: ChatExportManifest }

    func run() async throws {
        try requireRoomName(room, g)
        try chatNeedsDaemon(g)
        let c = try chatOwner(g)
        let s = try chatState(c, g)
        guard s.rooms[room] != nil else { throw fail(HostError(.notFound, "no room \(room) (doz chat rooms)"), g) }
        let m: ChatExportManifest
        let folder: ExportFolder
        do {
            folder = try ExportFolder(to, store: g.dozableStore)
            m = try ChatExport.write(room: room, since: since.flatMap { ChatTime.parse($0) }, until: until.flatMap { ChatTime.parse($0) },
                                     into: folder, sweep: ExportSweep.forStore(g.dozableStore), fetch: chatFetch(c))
        } catch { throw fail(HostError.from(error), g) }
        if g.json { Out.json(Answer(folder: folder.path, manifest: m)); return }
        let atts = m.files.count - 1
        Out.stdout("Exported \(m.count) message\(m.count == 1 ? "" : "s") of \(room)" + (atts > 0 ? " and \(atts) attachment\(atts == 1 ? "" : "s")" : "")
                   + " to \(DisplayPath.tilde(folder.path)) (manifest.json lists every file and its sha256).\n")
        for x in m.missing ?? [] { Out.stdout("  not exported: \(x.name) — \(x.why)\n") }
        if m.sweep.findings.isEmpty {
            Out.stdout("The sweep found no token or secret.\n")
        } else {
            for f in m.sweep.findings { Out.stdout("  " + f.sentence + "\n") }
        }
    }
}


struct ChatWho: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "who", abstract: "Who is in chat: name, kind, token, how it is reached, rooms, and presence as the server says it (here, away, quiet, …).")
    @OptionGroup var g: GlobalOptions

    /// `delivery`: `polls`, `inbox` (or `inbox (session S)` for another session name), or `webhook (set)`, `webhook (not
    /// set)`, `webhook (unreadable)` — never the entry's value.
    /// `presence`: the server's own word (`/api/presence`: here, away, present, quiet, woken, working, idle, not running);
    /// `here`: true only for one with a page open or heard from lately — never for one not heard from.
    /// `bot`: true for an Agent / Bot (`doz bot`); nil for anyone else.
    /// `roles`: the roles the owner gave it (`decider`); nil for none.
    struct Row: Encodable { var name: String; var kind: String; var token: Bool; var delivery: String?; var webhookEntry: String?; var rooms: [String]; var here: Bool?; var presence: String?; var bot: Bool?; var roles: [String]? }

    /// Whether a presence word means the participant is here now (a page open, or heard from lately).
    static func isHere(_ state: String) -> Bool { ["here", "present", "working", "idle"].contains(state) }

    func run() async throws {
        let paths = ChatPaths(store: g.dozableStore)
        let dir = (try? ChatDirectory.load(paths)) ?? ChatDirectory()
        let hashes = (try? ChatTokenHashes.load(paths)) ?? ChatTokenHashes()
        var rooms: [String: [String]] = [:]
        var presence: [String: String] = [:]
        var running = false
        if ChatSettingsView.read().enabled {
            let c = ChatOwnerClient(paths: paths)
            if let a = try? c.request("GET", "/api/state"), a.status == 200, let v = try? ChatJSON.parse(a.body) {
                running = true
                rooms = ChatStateView(v).rooms
                if let p = try? c.request("GET", "/api/presence"), p.status == 200, case .array(let ps)? = try? ChatJSON.parse(p.body) {
                    for x in ps {
                        if let n = x.field("name")?.stringValue { presence[n] = x.field("state")?.stringValue ?? "" }
                    }
                }
            }
        }
        func roomsOf(_ n: String) -> [String] { rooms.keys.sorted().filter { rooms[$0]!.contains(n) } }
        var rows: [Row] = []
        // Whether each webhook entry is set: as the daemon last saw it (supervisor.json says set / not set / unreadable only).
        let entryStates = ChatServerState.load(paths)?.webhooks ?? [:]
        let bots = Set(BotStore(store: g.dozableStore).readOrEmpty().active.map(\.name))
        func row(_ n: String, kind: String, token: Bool, delivery: String?, entry: String?, roles: [String]? = nil) -> Row {
            let word = running ? (presence[n] ?? "") : ""
            return Row(name: n, kind: kind, token: token, delivery: delivery, webhookEntry: entry, rooms: roomsOf(n),
                       here: running ? Self.isHere(word) : nil, presence: running && !word.isEmpty ? word : nil, bot: bots.contains(n) ? true : nil,
                       roles: roles?.isEmpty == false ? roles : nil)
        }
        if let h = dir.human { rows.append(row(h, kind: "you", token: false, delivery: nil, entry: nil)) }
        for p in dir.participants {
            let delivery = p.webhookEntry.map { "webhook (\(entryStates[$0] ?? "not set"))" }
                ?? p.inboxSession.map { $0 == p.name ? "inbox" : "inbox (session \($0))" } ?? "polls"
            rows.append(row(p.name, kind: p.kind, token: hashes.sha256[p.name] != nil, delivery: delivery, entry: p.webhookEntry, roles: p.roles))
        }
        if g.json { Out.json(rows); return }
        if rows.isEmpty { Out.stdout("nobody yet — doz chat on, then doz chat add NAME\n"); return }
        var t = [["NAME", "KIND", "TOKEN", "DELIVERY", "ROOMS", "PRESENCE"]]
        for r in rows {
            t.append([r.name, r.kind + (r.bot == true ? " · kept" : "") + (r.roles?.contains("decider") == true ? " · decider" : ""), r.kind == "you" ? "—" : (r.token ? "yes" : "no"), r.delivery ?? "—", r.rooms.isEmpty ? "—" : r.rooms.joined(separator: ","),
                      r.presence ?? r.here.map { $0 ? "here" : "away" } ?? "—"])
        }
        Out.stdout(Out.table(t))
    }
}

// MARK: - webhook entries

struct ChatWebhookCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "webhook",
        abstract: "A webhook agent's entry: the address the chat server calls and the Authorization value it sends.",
        discussion: """
            The entry is kept in your login keychain and handed to the chat server when it starts — never in a file, a log \
            or --json. Only you, on this Mac, can set it (the daemon's socket); the dashboard and other devices cannot.

            An address is https://… (its certificate checked), or http:// only to this Mac or a Tailscale address \
            (100.64.0.0/10): plain http elsewhere would carry the Authorization value in the clear.
            """,
        subcommands: [ChatWebhookSet.self, ChatWebhookStatus.self, ChatWebhookRemove.self])
}

struct ChatWebhookSet: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set",
        abstract: "Set an entry from two lines on standard input (or --from-file): the address, then the Authorization value.",
        discussion: """
            The second line is sent verbatim as Authorization: VALUE (an empty line: no header). Standard input must be a \
            pipe or a file, never the terminal, so nothing is echoed: printf '%s\\n%s\\n' "$URL" "$AUTH" | doz chat webhook set bot1, \
            or --from-file F (a file only you can read, not a link). The chat server restarts to take it. Messages still \
            waiting for this agent go to the new address.
            """)
    @Argument(help: "The entry: a webhook agent's name (or the --webhook-entry it was added with).") var entry: String
    @Option(name: .customLong("from-file"), help: "Read the two lines from this file (yours, readable by you alone, not a link) instead of standard input.") var fromFile: String?
    @OptionGroup var g: GlobalOptions
    func validate() throws { if let why = ChatWebhookEntries.nameRefusal(entry) { throw ValidationError(why) } }

    func run() async throws {
        let data: Data
        if let f = fromFile {
            data = try Self.readOwnFile(f, g)
        } else {
            guard isatty(STDIN_FILENO) != 1 else {
                throw fail(HostError(.invalid, "standard input is the terminal: pipe the two lines in, or use --from-file F (nothing is echoed that way)"), g)
            }
            data = FileHandle.standardInput.readData(ofLength: 4097)
        }
        let input: (url: String, authorization: String)
        do { input = try ChatWebhookEntries.parseInput(data) } catch let e as HostError { throw fail(e, g) }
        if let why = ChatWebhookAddress.refusal(url: input.url, header: input.authorization) { throw fail(HostError(.invalid, why), g) }
        var r = HostRequest(.chatWebhookSet)
        r.chat = ChatRequest(entry: entry, url: input.url, authorization: input.authorization)
        let infos = try decode(try call(r, g), [ChatWebhookInfo].self, g)
        if g.json { Out.json(infos); return }
        for i in infos { Out.stdout("Set the webhook entry \(i.entry): " + ChatWebhookStatus.describe(i) + ".\n") }
    }

    /// A regular file of this user that nobody else may read or write, never a link; at most 4 KiB.
    static func readOwnFile(_ f: String, _ g: GlobalOptions) throws -> Data {
        let path = URL(fileURLWithPath: (f as NSString).expandingTildeInPath).standardizedFileURL.path
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw fail(HostError(.invalid, "\(DisplayPath.tilde(path)): " + (errno == ELOOP ? "a link is refused" : String(cString: strerror(errno)))), g) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw fail(HostError(.invalid, "\(DisplayPath.tilde(path)) is not a regular file"), g) }
        guard st.st_uid == getuid() else { throw fail(HostError(.invalid, "\(DisplayPath.tilde(path)) belongs to another user"), g) }
        guard st.st_mode & 0o077 == 0 else {
            throw fail(HostError(.invalid, "\(DisplayPath.tilde(path)) can be read by others: make it yours alone first (chmod go= FILE)"), g)
        }
        var out = Data(), buf = [UInt8](repeating: 0, count: 4097)
        while out.count <= 4096 {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return out
    }
}

struct ChatWebhookStatus: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status",
        abstract: "Each webhook entry in use: set or not, its scheme, host and port, a fingerprint, when it was set (never its path or header).")
    @Argument(help: "One entry (default: every one in use).") var entry: String?
    @OptionGroup var g: GlobalOptions
    func validate() throws { if let e = entry, let why = ChatWebhookEntries.nameRefusal(e) { throw ValidationError(why) } }

    /// An ISO 8601 time as the rest of the group prints times: local, `yyyy-MM-dd HH:mm` (`--json` keeps ISO).
    static func localTime(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter().date(from: iso) else { return iso }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    static func describe(_ i: ChatWebhookInfo) -> String {
        switch i.state {
        case "set":
            var s = "set — \(i.scheme ?? "?")://\(i.host.map { $0.contains(":") ? "[\($0)]" : $0 } ?? "?")"
            if let p = i.port { s += ":\(p)" }
            s += ", fingerprint \(i.fingerprint ?? "?")"
            if let at = i.setAt { s += ", set \(localTime(at))" }
            return s
        case "unreadable": return "cannot be read" + (i.problem.map { ": \($0)" } ?? "")
        default: return "not set"
        }
    }

    func run() async throws {
        let paths = ChatPaths(store: g.dozableStore)
        let infos: [ChatWebhookInfo]
        if g.dozableStore.hostIsRunning() {
            var r = HostRequest(.chatWebhookStatus)
            r.chat = ChatRequest(entry: entry)
            infos = try decode(try call(r, g, autostart: false), [ChatWebhookInfo].self, g)
        } else {
            // No daemon (looking never starts one): what it last saw, without the host.
            let used = ((try? ChatDirectory.load(paths)) ?? ChatDirectory()).webhookEntries
            let states = ChatServerState.load(paths)?.webhooks ?? [:]
            let names: [String] = self.entry.map { [$0] } ?? used.keys.sorted()
            infos = names.map { ChatWebhookInfo(entry: $0, state: states[$0] ?? "not set", usedBy: used[$0] ?? []) }
        }
        if g.json { Out.json(infos); return }
        if infos.isEmpty { Out.stdout("no webhook entries in use — doz chat add NAME --webhook\n"); return }
        for i in infos {
            Out.stdout("\(i.entry): " + Self.describe(i) + (i.usedBy.isEmpty ? " (no participant uses it)" : " (for \(i.usedBy.joined(separator: ", ")))") + "\n")
        }
    }
}

struct ChatWebhookRemove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove",
        abstract: "Delete an entry from the login keychain; the agents that use it are not called until it is set again.")
    @Argument(help: "The entry.") var entry: String
    @OptionGroup var g: GlobalOptions
    func validate() throws { if let why = ChatWebhookEntries.nameRefusal(entry) { throw ValidationError(why) } }
    func run() async throws {
        var r = HostRequest(.chatWebhookRemove)
        r.chat = ChatRequest(entry: entry)
        let infos = try decode(try call(r, g), [ChatWebhookInfo].self, g)
        if g.json { Out.json(infos); return }
        for i in infos {
            Out.stdout("Removed the webhook entry \(i.entry)." + (i.usedBy.isEmpty ? "" : " Messages for \(i.usedBy.joined(separator: ", ")) fail at once (no webhook entry) until doz chat webhook set \(i.entry).") + "\n")
        }
    }
}
