import Darwin
import DozableChat
import Foundation
import DozableKit

// The daemon runs the chat server as its child, on this Mac only (docs/engineering/chat.md, "Under the daemon").
//
// Wanted: `chat.enabled`, while the daemon is not stopping and its program has not been replaced (an update's restart in
// place brings a server up from the new build). The daemon's loop calls `tick` every second; a `doz chat …` change calls
// it at once. Each tick: the generated files are brought up to date; a server started with other bytes is restarted; a
// server that exited is judged by `ChatRestartPolicy`; one not ready within 15 s is stopped and counted as a failure.
//
// The child: the daemon's own program (`doz chat serve … --supervised`), started with posix_spawn (never a shell), an
// environment allowlist, stdin /dev/null, stdout and stderr to server.log, no other descriptor, its own process group.
// `--supervised` makes it exit the moment the daemon is gone, even after a SIGKILL. A stop is SIGTERM, 5 s, then SIGKILL,
// and it always happens before the daemon lets go of the store's lock (shutdown, restart in place, hand-over).
//
// Every piece of work runs on ONE serial queue, so the state is never touched twice at once and a stop may block.

/// The supervisor's state, as `doz daemon status --json`, `doz chat status` and `doz doctor` read it (and
/// `supervisor.json`). No token, ever.
public struct ChatServerState: Codable, Equatable, Sendable {
    /// `chat.enabled`.
    public var enabled = false
    /// off · starting · running · restarting · failing · stopped (a fault a restart cannot fix) · waiting (the daemon is
    /// stopping or restarting).
    public var state = "off"
    public var pid: Int32?
    public var ready = false
    public var bind = ChatConfigFile.bind
    public var pagePort = 8790
    public var linePort = 8791
    /// Restarts after the server exited by itself (or was killed) — not the ones for a change of its files.
    public var restarts = 0
    /// Participant changes the running server took without a restart (over its control channel), since the daemon started.
    public var reloads: Int?
    /// Participant changes that fell back to a restart (no channel, no answer in time, or refused), since the daemon started.
    public var reloadFallbacks: Int?
    /// How the last server ended: `exit N` or `signal N`.
    public var lastExit: String?
    /// What is wrong, in a person's words (a stopped server's last line, the port to change).
    public var problem: String?
    /// A default port another program had, and the free one chat took instead (saved in the settings): said by `doz chat on`
    /// and `doz chat status` while this daemon runs.
    public var note: String?
    public var startedAt: Date?
    public var updatedAt: Date?
    /// Each webhook entry in use: `set`, `not set` or `unreadable` — never its address or header. nil: none in use.
    public var webhooks: [String: String]?
    /// Standing problems that do not stop the server (an entry that cannot be read, …), in a person's words.
    public var warnings: [String]?
    /// The remote listener: where it listens besides loopback, for whom, and what is missing. nil: none set.
    public var remote: ChatRemoteState?
    /// While any participant is delivered to by inbox: the Claude Code sessions folder the server reads (the person's
    /// `~/.claude/sessions`). nil: none is — the server then reads nothing outside its data folder.
    public var claudeSessions: String?

    public init() {}

    public static func load(_ paths: ChatPaths) -> ChatServerState? {
        guard let d = FileManager.default.contents(atPath: paths.supervisor) else { return nil }
        return try? Self.decoder.decode(ChatServerState.self, from: d)
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601; return e
    }()
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

/// How a child ended.
public struct ChatChildExit: Equatable, Sendable {
    public var code: Int32?
    public var signal: Int32?
    public init(code: Int32? = nil, signal: Int32? = nil) { self.code = code; self.signal = signal }
    public var text: String { code.map { "exit \($0)" } ?? signal.map { "signal \($0)" } ?? "ended" }
}

/// What the supervisor asks of the system — a seam: the tests hand it a fake.
public protocol ChatProcesses: Sendable {
    /// `input`: bytes the child reads on descriptor 3 (a pipe, written whole and closed before it starts); nil: no fd 3.
    func spawn(executable: String, arguments: [String], environment: [String: String], log: String, input: Data?) throws -> pid_t
    /// nil: still running.
    func reap(_ pid: pid_t) -> ChatChildExit?
    func signal(_ pid: pid_t, _ sig: Int32)
    /// The server on a data folder: who holds its lock, and whether it says it is ready.
    func server(dataDir: String) -> (pid: Int32?, ready: Bool)
    func arguments(of pid: pid_t) -> [String]?
    /// Whether a TCP port on 127.0.0.1 is taken by someone (to say which setting to change).
    func portInUse(_ port: Int) -> Bool
    /// Whether `spawnSupervised` hands the child a control channel (descriptor 4). A fake without one: every change restarts.
    var offersControl: Bool { get }
    /// A TCP port on 127.0.0.1 nothing holds now, as the system gives one (nil: none).
    func freePort() -> Int?
    /// `spawn`, plus — when `offersControl` — one end of a socketpair as the child's descriptor 4; answers the other end.
    func spawnSupervised(executable: String, arguments: [String], environment: [String: String], log: String, input: Data?) throws -> (pid: pid_t, control: Int32?)
}

extension ChatProcesses {
    public var offersControl: Bool { false }
    public func freePort() -> Int? { ChatPortChoice.systemFreePort() }
    public func spawnSupervised(executable: String, arguments: [String], environment: [String: String], log: String, input: Data?) throws -> (pid: pid_t, control: Int32?) {
        (try spawn(executable: executable, arguments: arguments, environment: environment, log: log, input: input), nil)
    }
}

/// The settings the supervisor follows.
public struct ChatSettingsView: Equatable, Sendable {
    public var enabled: Bool
    public var pagePort: Int
    public var linePort: Int
    /// The dashboards' ports, which chat must never take (`ui.port`, `serve.port`).
    public var dashboards: [String: Int]
    /// Whether the person chose each port (any value but the default — a value in the settings file, a flag). A port left
    /// at its default that another program holds is moved to a free one (`ChatPortChoice`); a chosen one never is.
    public var pageChosen = true
    public var lineChosen = true
    /// `chat.remote_listen` and `chat.remote_agents` (`ChatRemoteSettings`).
    public var remoteListen: [String]
    public var remoteAgents: [String]
    /// `chat.asks` and the asks limits: written into the generated config, so a change restarts the server.
    public var asks: ChatAskSettings

    public init(enabled: Bool, pagePort: Int = 8790, linePort: Int = 8791, dashboards: [String: Int] = [:], remoteListen: [String] = [],
                remoteAgents: [String] = [], asks: ChatAskSettings = ChatAskSettings()) {
        self.enabled = enabled; self.pagePort = pagePort; self.linePort = linePort; self.dashboards = dashboards
        self.remoteListen = remoteListen; self.remoteAgents = remoteAgents; self.asks = asks
    }

    public static func read(_ s: DozableSettings = .load(), environment: [String: String] = ProcessInfo.processInfo.environment) -> ChatSettingsView {
        // A value the schema refuses never reaches here (the default, "", applies): nothing listens on it.
        func addresses(_ k: String) -> [String] {
            let v = s.string(k) ?? ""
            return ChatRemoteSettings.problem(v) == nil ? ChatRemoteSettings.list(v) : []
        }
        // A port left at its default; in a guarded run the default itself may be the test's (`DOZ_TEST_CHAT_DEFAULT_PAGE_PORT`,
        // `…_LINE_PORT`): a test never holds a fixed port.
        func port(_ key: String, seam: String) -> (Int, Bool) {
            let chosen = s.resolve(key).source != .default
            if !chosen, TestSafety.guarded(environment), let v = environment[seam].flatMap(Int.init), (1024...65_535).contains(v) { return (v, false) }
            return (s.int(key), chosen)
        }
        let page = port(SettingKey.chatPagePort, seam: "DOZ_TEST_CHAT_DEFAULT_PAGE_PORT")
        let line = port(SettingKey.chatLinePort, seam: "DOZ_TEST_CHAT_DEFAULT_LINE_PORT")
        var v = ChatSettingsView(enabled: s.bool(SettingKey.chatEnabled), pagePort: page.0, linePort: line.0,
                                dashboards: [SettingKey.uiPort: s.int(SettingKey.uiPort), SettingKey.servePort: s.int(SettingKey.servePort)],
                                remoteListen: addresses(SettingKey.chatRemoteListen), remoteAgents: addresses(SettingKey.chatRemoteAgents),
                                asks: ChatAskSettings(enabled: s.bool(SettingKey.chatAsks), maxOpen: s.int(SettingKey.chatAskMaxOpen),
                                                      expirySeconds: s.int(SettingKey.chatAskExpiry), cooldownSeconds: s.int(SettingKey.chatAskCooldown)))
        v.pageChosen = page.1
        v.lineChosen = line.1
        return v
    }
}

public final class ChatSupervisor: @unchecked Sendable {
    public let paths: ChatPaths
    let executable: String
    let processes: ChatProcesses
    let readSettings: @Sendable () -> ChatSettingsView
    /// Writes ports chat moved to into this Mac's settings file (a test hands its own).
    let savePorts: @Sendable ([String: Int]) throws -> Void
    let release: String
    /// The guarded test environment the child keeps (DOZ_TEST_*), when this daemon runs guarded.
    let testEnvironment: [String: String]
    /// Where the webhook entries live: the daemon's keychain seam (the memory one in every test).
    let keychain: KeychainAccess
    /// Why the login keychain is locked here (nil: it is not) — a webhook entry is then never set.
    let keychainLocked: @Sendable () -> String?
    /// This Mac's interfaces (a test hands its own): a remote address is listened on only while it is on an up `utun*`.
    let interfaces: @Sendable () -> [ChatInterface]
    /// Where Claude Code's session records are read when a participant is delivered to by inbox (`ChatClaudeSessions`;
    /// a test hands a scratch folder). Asked only while one is.
    let claudeSessions: @Sendable () -> String
    /// The environment the child's HOME, LANG and TMPDIR come from (the daemon's own; a test hands a scratch one).
    let environment: [String: String]

    /// 771: the daemon's own socket, handed to the chat server for the agent relay (nil: none — a test's supervisor).
    let daemonSocket: String?

    /// Seconds before an entry that could not be read is tried again (a minute; a test passes less).
    let unreadableRetrySeconds: Double

    /// Seconds a new server has to say it is ready.
    static let readySeconds: Double = 15
    /// Seconds between SIGTERM and SIGKILL.
    static let stopSeconds: Double = 5
    /// server.log is kept to one older copy at this size.
    static let logLimit = 2 << 20

    private let q = DispatchQueue(label: "doz.chat.supervisor")
    // Everything below is touched on `q` only.
    private var st = ChatServerState()
    private var child: Child?
    private var policy = ChatRestartPolicy()
    private var nextTry: Double?
    /// The files a stopped or failing state was reached with: tried again only when they change (or `doz chat on`).
    private var heldFor: Files?
    private var exiting = false
    private var settings: ChatSettingsView
    private var settingsAt: Double = 0
    /// The addresses of `chat.remote_listen` on this Mac's Tailscale interface, as last looked (with the settings, every 5 s).
    private var remoteHere: [String] = []
    private var lastWritten: Data?
    /// The webhook entries as last read from the keychain (or set or removed here): read once, not at every look.
    private var entries: [String: EntryRead] = [:]
    /// The closed set (room → workspace) and whether refusals carry their reason: handed to every server right after it
    /// starts and on every change (`ChatRoomControl`); kept here only — the records are the truth.
    private var closedSet: [String: String] = [:]
    private var closedReasons = false
    private var controlID = 0

    enum EntryRead { case set(ChatWebhookEntry), missing, unreadable(String, at: Double) }

    typealias Files = ChatServerFiles
    /// `control`: the supervisor's end of the child's control channel (nil: none — a fake's, or a server from before).
    struct Child { var pid: pid_t; var started: Double; var files: Files; var ready: Bool; var control: Int32? = nil }

    /// Seconds the running server has to answer a reload before it is restarted instead.
    static let reloadSeconds: Double = 2

    public init(paths: ChatPaths, executable: String, release: String, processes: ChatProcesses = ChatSystemProcesses(),
                environment: [String: String] = ProcessInfo.processInfo.environment,
                keychain: KeychainAccess = MemoryKeychain(), keychainLocked: @escaping @Sendable () -> String? = { nil },
                unreadableRetrySeconds: Double = 60, interfaces: @escaping @Sendable () -> [ChatInterface] = { ChatInterface.current() },
                claudeSessions: (@Sendable () -> String)? = nil,
                readSettings: @escaping @Sendable () -> ChatSettingsView = { ChatSettingsView.read() },
                savePorts: @escaping @Sendable ([String: Int]) throws -> Void = { try ChatPortChoice.save($0) },
                daemonSocket: String? = nil) {
        self.daemonSocket = daemonSocket
        self.keychain = keychain
        self.savePorts = savePorts
        self.environment = environment
        self.claudeSessions = claudeSessions ?? { ChatClaudeSessions.folder(environment: environment) }
        self.interfaces = interfaces
        self.unreadableRetrySeconds = unreadableRetrySeconds
        self.keychainLocked = keychainLocked
        self.paths = paths
        self.executable = executable
        self.release = release
        self.processes = processes
        self.readSettings = readSettings
        settings = ChatSettingsView(enabled: false)
        testEnvironment = TestSafety.guarded(environment) ? environment.filter { $0.key.hasPrefix("DOZ_TEST_") } : [:]
    }

    static func now() -> Double { Date().timeIntervalSince1970 }

    // MARK: the daemon's calls

    /// One look (the daemon's loop, every second). `blocked`: the daemon is stopping, or its program was replaced.
    public func tick(blocked: Bool) async { await run { self.look(blocked: blocked, force: false) } }

    /// Whether chat is on (the setting as last read) — it keeps the daemon running, like a session.
    public var enabledSetting: Bool { q.sync { settings.enabled } }

    /// The state now.
    public func status() async -> ChatServerState { await run { self.current() } }

    /// 934: the state as the last call on the queue left it — never waits on the queue (a look, a reload or a server's start
    /// can hold it for seconds; a ping answers from this). Before any call: the state with chat off.
    public func statusSnapshot() -> ChatServerState { snapshotLock.withLock { snapshot } }

    private let snapshotLock = NSLock()
    private var snapshot = ChatServerState()

    /// Called on `q` after every call: what `statusSnapshot` answers.
    private func publish() {
        let s = current()
        snapshotLock.withLock { snapshot = s }
    }

    /// 771: the pid of the chat server this supervisor spawned and has not reaped (nil: none) — the one process whose
    /// `agent-relay` the daemon accepts.
    public func childPID() async -> pid_t? { await run { self.child?.pid } }

    /// Before the daemon lets go of the store's lock: the server is stopped and none is started again.
    public func stopForExit() async {
        await run {
            self.exiting = true
            self.stopChild(counted: false)
            self.st.state = "waiting"
            self.st.problem = nil
            self.save()
        }
    }

    /// `doz chat on` / `off` (`chat-sync`): the human named (once — `name` only before there is one), the settings read
    /// now, and with `retry` a stopped or failing server tried again. Answers the state after this look; `waitReady`
    /// waits (up to 15 s) until it is ready, stopped or failing — or, with chat off, until no server runs.
    public func sync(human name: String?, retry: Bool, waitReady: Bool, blocked: Bool) async throws -> ChatServerState {
        try await runThrowing {
            if let name { try self.nameHuman(name) }
            if retry { self.policy.reset(); self.heldFor = nil; self.nextTry = nil }
            self.look(blocked: blocked, force: true)
        }
        let until = Self.now() + Self.readySeconds + 1
        while waitReady {
            let s = await status()
            let settled = s.enabled ? (s.ready || ["stopped", "failing", "waiting"].contains(s.state)) : s.pid == nil
            if settled || Self.now() > until { return s }
            try? await Task.sleep(for: .milliseconds(200))
            await tick(blocked: blocked)
        }
        return await status()
    }

    /// `doz chat add`: a new participant — an agent that polls with its own token, or (`webhook`) a bot the server calls
    /// at its webhook entry (`entry`, by default its own name; set with `doz chat webhook set`). Answers its token — the
    /// one given (`--from-stdin`) or a new one — which is kept nowhere but as its hash.
    public func add(_ name: String, token given: String?, kind: String = "agent", webhook: Bool = false, entry: String? = nil,
                    inbox: Bool = false, session: String? = nil) async throws -> String {
        try await runThrowing {
            if let why = ChatNames.refusal(name) { throw HostError(.invalid, why) }
            guard ChatDirectory.kinds.contains(kind) else { throw HostError(.invalid, "\(kind) is not a kind: \(ChatDirectory.kinds.joined(separator: ", "))") }
            if entry != nil && !webhook { throw HostError(.invalid, "--webhook-entry goes with --webhook") }
            if webhook && inbox { throw HostError(.invalid, "one of --webhook or --inbox") }
            if kind == "feed" && (webhook || inbox) { throw HostError(.invalid, "a feed is never delivered to: it posts notices and reads nothing") }
            if webhook, let why = ChatWebhookEntries.nameRefusal(entry ?? name) { throw HostError(.invalid, why) }
            if inbox || session != nil, let why = ChatDirectory.deliveryRefusal(inbox ? "inbox" : "poll", kind: kind, session: session) {
                throw HostError(.invalid, why)
            }
            try self.paths.ensureFolder()
            var d = try ChatDirectory.load(self.paths)
            if d.has(name) { throw HostError(.exists, "\(name) is already in chat") }
            let token = try self.tokenToUse(given)
            var h = try ChatTokenHashes.load(self.paths)
            d.participants.append(.init(name: name, kind: kind, added: Self.timestamp(), deliver: webhook ? "webhook" : inbox ? "inbox" : nil,
                                        webhook: webhook && entry != nil && entry != name ? entry : nil,
                                        session: inbox && session != nil && session != name ? session : nil))
            h.sha256[name] = ChatSecrets.hash(token)
            try self.paths.write("tokens.json", h.bytes())
            try self.paths.write("directory.json", d.bytes())
            self.look(blocked: false, force: true)
            return token
        }
    }

    /// `doz chat set NAME --deliver inbox|poll|webhook`: how an existing participant is reached, changed — its token, its
    /// rooms and its history kept (the rooms are the server's, by name; the token's hash stays as it is). Inbox only for a
    /// `claude-session` (`kind` may change it in the same call); webhook with an entry name (its own by default). The
    /// server restarts to take it; what still waits for it (queued) is handed over the new way at that start.
    /// `roles`: its roles now (`[]` takes them away; nil leaves them); `deliver` nil leaves how it is reached. A role
    /// change restarts the server (the role is in the generated config): an open ask survives it.
    public func set(_ name: String, deliver: String?, kind: String? = nil, entry: String? = nil, session: String? = nil,
                    roles: [String]? = nil) async throws -> ChatDirectory.Participant {
        try await runThrowing {
            var d = try ChatDirectory.load(self.paths)
            if roles != nil && d.human == name { throw HostError(.invalid, "\(name) is you: a person decides without a role") }
            if d.human == name { throw HostError(.invalid, "\(name) is you: you are reached on your own page and socket") }
            guard let i = d.participants.firstIndex(where: { $0.name == name }) else { throw HostError(.notFound, "no participant \(name) in chat") }
            var p = d.participants[i]
            if let roles {
                for r in roles where r != "decider" { throw HostError(.invalid, "\(r) is not a role: decider, or none") }
                if !roles.isEmpty && (kind ?? p.kind) == "feed" { throw HostError(.invalid, "\(name) is a feed: a feed never decides") }
                p.roles = roles.isEmpty ? nil : ["decider"]
            }
            guard let deliver else {
                if kind != nil || entry != nil || session != nil { throw HostError(.invalid, "--kind, --webhook-entry and --session go with --deliver") }
                d.participants[i] = p
                try self.paths.write("directory.json", d.bytes())
                HostLog.line("chat: \(name) " + (p.isDecider ? "has the decider role" : "has no role"))
                self.look(blocked: false, force: true)
                return p
            }
            if let kind {
                guard ChatDirectory.kinds.contains(kind) else { throw HostError(.invalid, "\(kind) is not a kind: \(ChatDirectory.kinds.joined(separator: ", "))") }
                if kind == "feed" && p.isDecider { throw HostError(.invalid, "\(name) has the decider role: a feed never decides (--role none first)") }
                p.kind = kind
            }
            if let why = ChatDirectory.deliveryRefusal(deliver, kind: p.kind, session: session) { throw HostError(.invalid, why) }
            if entry != nil && deliver != "webhook" { throw HostError(.invalid, "--webhook-entry goes with --deliver webhook") }
            if deliver == "webhook", let why = ChatWebhookEntries.nameRefusal(entry ?? name) { throw HostError(.invalid, why) }
            switch deliver {
            case "inbox":
                // Another session named: its id binding goes (the daemon binds the new one).
                if (session ?? name) != (p.session ?? name) { p.sessionID = nil }
                p.deliver = "inbox"; p.webhook = nil; p.session = session != nil && session != name ? session : nil
            case "webhook": p.deliver = "webhook"; p.session = nil; p.sessionID = nil; p.webhook = entry != nil && entry != name ? entry : nil
            default: p.deliver = nil; p.webhook = nil; p.session = nil; p.sessionID = nil
            }
            d.participants[i] = p
            try self.paths.write("directory.json", d.bytes())
            HostLog.line("chat: \(name) is now reached by \(p.delivery)")
            self.look(blocked: false, force: true)
            return p
        }
    }

    /// An inbox participant bound to the Claude conversation id `id` (nil: unbound — by name). Nothing for any other.
    /// Answers whether it changed.
    @discardableResult
    public func bindInbox(_ name: String, sessionID id: String?) async throws -> Bool {
        try await runThrowing {
            var d = try ChatDirectory.load(self.paths)
            guard let i = d.participants.firstIndex(where: { $0.name == name }), d.participants[i].deliver == "inbox",
                  d.participants[i].sessionID != id else { return false }
            d.participants[i].sessionID = id
            try self.paths.write("directory.json", d.bytes())
            HostLog.line("chat: \(name)'s inbox is bound to its Claude conversation " + (id ?? "(none: by name)"))
            self.look(blocked: false, force: true)
            return true
        }
    }

    /// `doz chat remove`: it and its token go; it leaves every room (the server keeps no member it does not know).
    public func remove(_ name: String) async throws {
        try await runThrowing {
            var d = try ChatDirectory.load(self.paths)
            if d.human == name { throw HostError(.invalid, "\(name) is you: you stay in chat (doz chat off turns it off)") }
            guard d.participants.contains(where: { $0.name == name }) else { throw HostError(.notFound, "no participant \(name) in chat") }
            var h = try ChatTokenHashes.load(self.paths)
            d.participants.removeAll { $0.name == name }
            h.sha256[name] = nil
            try self.paths.write("tokens.json", h.bytes())
            try self.paths.write("directory.json", d.bytes())
            self.look(blocked: false, force: true)
        }
    }

    /// `doz chat add A B C` / `doz chat remove A B C` (`chat-members`): several participants added and removed, all or
    /// nothing — every name judged first (the name rule, the kind and delivery, a name twice, one already in chat, one
    /// not there to remove, the human), then ONE write of the two files and one look (the running server takes it without
    /// a restart when it can). Answers each new participant's token (made here; kept nowhere but as its hash).
    public func members(add: [ChatMemberAdd], remove: [String]) async throws -> [(name: String, token: String)] {
        try await runThrowing {
            if add.isEmpty && remove.isEmpty { throw HostError(.invalid, "no participant to add or remove") }
            var seen = Set<String>()
            for n in add.map(\.name) + remove {
                if let why = ChatNames.refusal(n) { throw HostError(.invalid, why) }
                if !seen.insert(n).inserted { throw HostError(.invalid, "\(n) is named twice") }
            }
            for a in add {
                let kind = a.kind ?? (a.inbox == true ? "claude-session" : "agent")
                let webhook = a.webhook ?? false, inbox = a.inbox ?? false
                guard ChatDirectory.kinds.contains(kind) else { throw HostError(.invalid, "\(kind) is not a kind: \(ChatDirectory.kinds.joined(separator: ", "))") }
                if a.entry != nil && !webhook { throw HostError(.invalid, "--webhook-entry goes with --webhook") }
                if webhook && inbox { throw HostError(.invalid, "one of --webhook or --inbox") }
                if kind == "feed" && (webhook || inbox) { throw HostError(.invalid, "a feed is never delivered to: it posts notices and reads nothing") }
                if webhook, let why = ChatWebhookEntries.nameRefusal(a.entry ?? a.name) { throw HostError(.invalid, why) }
                if inbox || a.session != nil, let why = ChatDirectory.deliveryRefusal(inbox ? "inbox" : "poll", kind: kind, session: a.session) {
                    throw HostError(.invalid, why)
                }
            }
            try self.paths.ensureFolder()
            var d = try ChatDirectory.load(self.paths)
            var h = try ChatTokenHashes.load(self.paths)
            for n in remove {
                if d.human == n { throw HostError(.invalid, "\(n) is you: you stay in chat (doz chat off turns it off)") }
                guard d.participants.contains(where: { $0.name == n }) else { throw HostError(.notFound, "no participant \(n) in chat") }
            }
            for a in add where d.has(a.name) { throw HostError(.exists, "\(a.name) is already in chat") }
            var out: [(name: String, token: String)] = []
            for n in remove {
                d.participants.removeAll { $0.name == n }
                h.sha256[n] = nil
            }
            for a in add {
                let kind = a.kind ?? (a.inbox == true ? "claude-session" : "agent")
                let webhook = a.webhook ?? false, inbox = a.inbox ?? false
                let token = ChatTokens.make()
                d.participants.append(.init(name: a.name, kind: kind, added: Self.timestamp(), deliver: webhook ? "webhook" : inbox ? "inbox" : nil,
                                            webhook: webhook && a.entry != nil && a.entry != a.name ? a.entry : nil,
                                            session: inbox && a.session != nil && a.session != a.name ? a.session : nil))
                h.sha256[a.name] = ChatSecrets.hash(token)
                out.append((a.name, token))
            }
            try self.paths.write("tokens.json", h.bytes())
            try self.paths.write("directory.json", d.bytes())
            HostLog.line("chat: \(add.count) participant(s) added and \(remove.count) removed at once")
            self.look(blocked: false, force: true)
            return out
        }
    }

    /// `doz chat token`: its token replaced (the old one is refused from the restart on).
    public func replaceToken(_ name: String, token given: String?) async throws -> String {
        try await runThrowing {
            let d = try ChatDirectory.load(self.paths)
            if d.human == name { throw HostError(.invalid, "\(name) is you: you need no token (your doz chat commands use your own socket)") }
            guard d.participants.contains(where: { $0.name == name }) else { throw HostError(.notFound, "no participant \(name) in chat") }
            let token = try self.tokenToUse(given)
            var h = try ChatTokenHashes.load(self.paths)
            h.sha256[name] = ChatSecrets.hash(token)
            try self.paths.write("tokens.json", h.bytes())
            self.look(blocked: false, force: true)
            return token
        }
    }

    // MARK: webhook entries

    /// `doz chat webhook set`: the entry's address and Authorization value, kept in the login keychain (one item). Refused
    /// when the keychain is locked here, when no webhook bot uses the entry, or when the address breaks the rule. The
    /// server restarts to take it. Nothing of it is logged.
    public func setWebhook(_ entry: String, url: String, authorization: String) async throws -> ChatWebhookInfo {
        try await runThrowing {
            if let why = ChatWebhookEntries.nameRefusal(entry) { throw HostError(.invalid, why) }
            let d = try ChatDirectory.load(self.paths)
            guard let users = d.webhookEntries[entry] else {
                throw HostError(.notFound, "no webhook participant uses the entry \(entry) (doz chat add NAME --webhook)")
            }
            if let why = ChatWebhookAddress.refusal(url: url, header: authorization) { throw HostError(.invalid, why) }
            if let why = self.keychainLocked() { throw HostError(.unavailable, HostSessionKind.daemonLockedWords(why)) }
            let e = ChatWebhookEntry(url: url, authorization: authorization, set: Self.timestamp())
            let value = try ChatWebhookEntries.encode(e)
            do { try self.keychain.write(service: ChatWebhookEntries.service(self.paths, entry: entry), account: Keychain.user, secret: value) } catch {
                throw HostError(.failed, "the webhook entry \(entry) could not be kept in the login keychain (is it unlocked?)")
            }
            self.entries[entry] = .set(e)
            HostLog.line("chat: the webhook entry \(entry) was set")
            self.look(blocked: false, force: true)
            return Self.info(entry, .set(e), users: users)
        }
    }

    /// `doz chat webhook remove`: the keychain item deleted. Answers the participants that now have no entry.
    public func removeWebhook(_ entry: String) async throws -> ChatWebhookInfo {
        try await runThrowing {
            if let why = ChatWebhookEntries.nameRefusal(entry) { throw HostError(.invalid, why) }
            let users = (try ChatDirectory.load(self.paths)).webhookEntries[entry] ?? []
            let service = ChatWebhookEntries.service(self.paths, entry: entry)
            let had = self.keychain.read(service: service, account: Keychain.user)
            if case .absent = had, users.isEmpty { throw HostError(.notFound, "no webhook entry \(entry)") }
            do { try self.keychain.delete(service: service, account: Keychain.user) } catch {
                throw HostError(.failed, "the webhook entry \(entry) could not be deleted from the login keychain (is it unlocked?)")
            }
            self.entries[entry] = .missing
            HostLog.line("chat: the webhook entry \(entry) was removed")
            self.look(blocked: false, force: true)
            return Self.info(entry, .missing, users: users)
        }
    }

    /// `doz chat webhook status`: each entry in use (or the one named) — set or not, its scheme, host and port, its
    /// fingerprint, when it was set. Never its path, query or header.
    public func webhookStatus(_ only: String?) async throws -> [ChatWebhookInfo] {
        try await runThrowing {
            let used = (try ChatDirectory.load(self.paths)).webhookEntries
            var names = Set(used.keys)
            if let only {
                if let why = ChatWebhookEntries.nameRefusal(only) { throw HostError(.invalid, why) }
                names = [only]
            }
            return names.sorted().map { Self.info($0, self.entry($0, now: Self.now()), users: used[$0] ?? []) }
        }
    }

    /// `doz chat import PATH` (`chat-import`): another chat server's history brought in from a copy made for import
    /// (`ChatImporter.run`) — only while chat is off (the setting read now, no child, no server holding the data folder),
    /// and on this queue, so no `doz chat on`, add or look runs beside it.
    public func importCopy(_ source: String, addMissing: Bool, replace: Bool) async throws -> ChatImportReport {
        try await runThrowing {
            self.settings = self.readSettings()
            self.settingsAt = Self.now()
            if self.settings.enabled || self.child != nil || self.processes.server(dataDir: self.paths.data).pid != nil {
                throw HostError(.unavailable, "chat is on — doz chat off first (an import never runs beside the chat server)")
            }
            let r = try ChatImporter.run(paths: self.paths, source: source, addMissing: addMissing, replace: replace)
            HostLog.line("chat: imported \(r.summary.rooms.count) room(s), \(r.summary.messages) message(s), \(r.summary.files) attachment(s) from a copy made for import"
                         + (r.keptAs != nil ? "; the earlier data folder was kept aside" : ""))
            return r
        }
    }

    static func info(_ entry: String, _ r: EntryRead, users: [String]) -> ChatWebhookInfo {
        var i = ChatWebhookInfo(entry: entry, state: "not set", usedBy: users)
        switch r {
        case .set(let e):
            i.state = "set"
            if let p = ChatWebhookAddress.parts(e.url) { i.scheme = p.scheme; i.host = p.host; i.port = p.port }
            i.fingerprint = e.fingerprint
            i.setAt = e.set.isEmpty ? nil : e.set
        case .missing: break
        case .unreadable(let why, _):
            i.state = "unreadable"
            i.problem = why
        }
        return i
    }

    /// One entry, read from the keychain the first time and when it could not be read a minute ago.
    private func entry(_ name: String, now: Double) -> EntryRead {
        switch entries[name] {
        case .set(let e)?: return .set(e)
        case .missing?: return .missing
        case .unreadable(_, let at)? where now - at < unreadableRetrySeconds: return entries[name]!
        default: break
        }
        let r: EntryRead
        switch keychain.read(service: ChatWebhookEntries.service(paths, entry: name), account: Keychain.user) {
        case .found(let v):
            r = ChatWebhookEntries.decode(v).map(EntryRead.set) ?? .unreadable("its keychain item is not an entry doz wrote", at: now)
        case .absent: r = .missing
        case .locked: r = .unreadable("the login keychain is locked", at: now)
        default: r = .unreadable("the login keychain did not answer", at: now)
        }
        entries[name] = r
        return r
    }

    // MARK: on the queue

    private func run<T: Sendable>(_ f: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { c in q.async { let v = f(); self.publish(); c.resume(returning: v) } }
    }

    private func runThrowing<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in q.async { let r = Result { try f() }; self.publish(); c.resume(with: r) } }
    }

    private func tokenToUse(_ given: String?) throws -> String {
        guard let t = given else { return ChatTokens.make() }
        if let why = ChatTokens.refusal(t) { throw HostError(.invalid, why) }
        return t
    }

    private func nameHuman(_ name: String) throws {
        if let why = ChatNames.refusal(name) { throw HostError(.invalid, why) }
        try paths.ensureFolder()
        var d = try ChatDirectory.load(paths)
        if let h = d.human {
            if h != name { throw HostError(.exists, "you are already \(h) in chat (a new name for you comes later)") }
            return
        }
        if d.participants.contains(where: { $0.name == name }) { throw HostError(.exists, "\(name) is a participant already") }
        d.human = name
        try paths.write("directory.json", d.bytes())
    }

    private func current() -> ChatServerState {
        var s = st
        s.enabled = settings.enabled
        s.pagePort = settings.pagePort
        s.linePort = settings.linePort
        return s
    }

    private func save() {
        // Chat never turned on: no folder is made for it.
        if !settings.enabled && !FileManager.default.fileExists(atPath: paths.folder) { return }
        var s = current()
        s.updatedAt = nil
        guard let d = try? ChatServerState.encoder.encode(s), d != lastWritten else { return }
        s.updatedAt = Date()
        guard let out = try? ChatServerState.encoder.encode(s), (try? paths.ensureFolder()) != nil else { return }
        if (try? paths.write("supervisor.json", out + Data("\n".utf8))) != nil { lastWritten = d }
    }

    /// One look. Never throws: what goes wrong is the state's problem.
    private func look(blocked: Bool, force: Bool) {
        defer { save() }
        let t = Self.now()
        if force || t - settingsAt >= 5 {
            settings = readSettings()
            settingsAt = t
            let missing = settings.remoteListen.isEmpty ? [] : ChatInterface.missing(settings.remoteListen, among: interfaces())
            remoteHere = settings.remoteListen.filter { !missing.contains($0) }
        }
        if let c = child, let end = processes.reap(c.pid) { exited(c, end) }
        let wanted = settings.enabled && !blocked && !exiting
        guard wanted else {
            stopChild(counted: false)
            st.state = settings.enabled ? "waiting" : "off"
            st.ready = false
            st.problem = nil
            if !settings.enabled { policy.reset(); heldFor = nil; nextTry = nil }
            return
        }
        // Before a server starts: a port left at its default that another program holds moves to a free one, saved.
        if child == nil, processes.server(dataDir: paths.data).pid == nil { moveTakenDefaults() }
        // The files, generated from the settings and the records.
        let files: Files
        do {
            if !paths.socketFits { throw HostError(.invalid, paths.socketTooLong) }
            if let why = ChatConfigFile.portClash(pagePort: settings.pagePort, linePort: settings.linePort,
                                                  dashboards: settings.dashboards.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }) {
                throw HostError(.invalid, why)
            }
            try paths.ensureFolder()
            var d = try ChatDirectory.load(paths)
            if d.human == nil {                             // chat.enabled set by hand: the human is named as `on` would
                d.human = ChatNames.defaultHuman()
                try paths.write("directory.json", d.bytes())
            }
            var h = try ChatTokenHashes.load(paths)
            h.sha256 = h.sha256.filter { k, _ in d.participants.contains { $0.name == k } }
            let webhooks = webhookInput(d, now: t)
            // The remote listener: only the addresses this Mac has now; a missing one is said, and the files change when
            // it appears (the server restarts on it).
            if settings.remoteListen.isEmpty && settings.remoteAgents.isEmpty {
                st.remote = nil
            } else {
                let r = ChatRemoteState(listen: remoteHere, agents: settings.remoteAgents,
                                        missing: settings.remoteListen.filter { !remoteHere.contains($0) })
                st.remote = r
                let w = (st.warnings ?? []) + r.warnings
                st.warnings = w.isEmpty ? nil : w
            }
            // Inbox delivery: the person's Claude Code sessions folder, handed to the server — only while one is wanted.
            let sessions = d.hasInbox ? claudeSessions() : nil
            st.claudeSessions = sessions
            files = Files(config: try ChatConfigFile.bytes(d, paths: paths, pagePort: settings.pagePort, linePort: settings.linePort,
                                                           remoteBind: remoteHere, remoteAgents: settings.remoteAgents, asks: settings.asks),
                          tokens: h.bytes(), webhooks: webhooks, sessions: sessions)
            if FileManager.default.contents(atPath: paths.config).map(Array.init) != files.config { try paths.write("config.json", Data(files.config)) }
            if FileManager.default.contents(atPath: paths.tokens) != files.tokens { try paths.write("tokens.json", files.tokens) }
        } catch {
            stopChild(counted: false)
            st.state = "stopped"
            st.ready = false
            st.problem = (error as? HostError)?.message ?? "\(error)"
            return
        }
        if let c = child {
            if c.files != files {
                // Participants added or removed, or a token replaced: the running server takes it over its control channel
                // when it can (and answers within 2 s); anything else — a port, a delivery, a webhook entry — restarts now.
                let decision = ChatReloadPolicy.decide(old: c.files, new: files)
                if decision == .reload, c.ready, let fd = c.control {
                    if reload(fd, files) {
                        child?.files = files
                        st.reloads = (st.reloads ?? 0) + 1
                        return
                    }
                    st.reloadFallbacks = (st.reloadFallbacks ?? 0) + 1
                } else if decision == .reload {
                    st.reloadFallbacks = (st.reloadFallbacks ?? 0) + 1
                    HostLog.line("chat: the chat server has no control channel (it was started before) — restarting it to take the change")
                }
                stopChild(counted: false)
            } else {
                if !c.ready {
                    let s = processes.server(dataDir: paths.data)
                    if s.pid == c.pid && s.ready {
                        child?.ready = true
                        st.state = "running"
                        st.ready = true
                        st.problem = nil
                    } else if t - c.started > Self.readySeconds {
                        stopChild(counted: false)
                        failed(c, ChatChildExit(), why: "it did not say it was ready within \(Int(Self.readySeconds)) s")
                    }
                }
                return
            }
        }
        // No server runs.
        if let held = heldFor {
            if held == files { return }                     // stopped or failing: only new files (or `doz chat on`) try again
            heldFor = nil
            policy.reset()
            nextTry = nil
        }
        if let n = nextTry, t < n { st.state = "restarting"; return }
        nextTry = nil
        start(files)
    }

    /// One request on the control channel and its answer: the first line back that `matches` (an earlier answer — the
    /// start's closed set — is passed over), within `seconds`. nil: none (closed, or no answer in time — said in the log).
    private func exchange(_ fd: Int32, _ req: [UInt8], seconds: Double, what: String, matches: (JValue) -> Bool) -> JValue? {
        var at = 0
        while at < req.count {
            let w = req[at...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
            if w < 0 && errno == EINTR { continue }
            if w <= 0 { HostLog.line("chat: the chat server's control channel is closed (\(what))"); return nil }
            at += w
        }
        var buf: [UInt8] = []
        let until = Self.now() + seconds
        while true {
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = Array(buf[..<nl])
                buf.removeSubrange(...nl)
                if let v = try? ChatJSON.parse(line), matches(v) { return v }
            }
            let left = until - Self.now()
            if left <= 0 { HostLog.line("chat: the chat server did not answer \(what) within \(Int(seconds)) s"); return nil }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&p, 1, Int32(max(1, left * 1000)))
            if r < 0 && errno == EINTR { continue }
            if r <= 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { HostLog.line("chat: the chat server's control channel is closed (\(what))"); return nil }
            buf += chunk[0..<n]
            if buf.count > 1 << 20 { return nil }
        }
    }

    /// The closed set as one control line, with a fresh id.
    private func closedLine() -> (id: String, bytes: [UInt8]) {
        controlID += 1
        let id = "c\(controlID)"
        let v = JValue.map(["version": .int(1), "id": .string(id),
                            "closed": .map(["rooms": .map(closedSet.mapValues { JValue.string($0) }), "reasons": .bool(closedReasons)])])
        return (id, ChatJSON.encode(v) + [0x0A])
    }

    /// The closed set changed (`ChatRoomControl`): kept for every start, and handed to the running server now. Answers each
    /// room's last seq as the server took it under its lock — nil when no server took it now (it is handed over at its
    /// start). A server without a control channel is restarted once to take it.
    public func setClosed(_ set: [String: String], reasons: Bool) async -> [String: Int64]? {
        await run {
            self.closedSet = set
            self.closedReasons = reasons
            guard let c = self.child else { return nil }
            guard let fd = c.control else {
                HostLog.line("chat: the chat server has no control channel (it was started before) — restarting it to take the closed rooms")
                self.stopChild(counted: false)
                self.look(blocked: false, force: true)
                return nil
            }
            guard c.ready else { return nil }   // it took (or takes) the set at its start
            let (id, line) = self.closedLine()
            guard let v = self.exchange(fd, line, seconds: 5, what: "the closed rooms", matches: { $0.field("id")?.stringValue == id }),
                  case .object(let m)? = v.field("closed") else { return nil }
            var out: [String: Int64] = [:]
            for e in m { if let n = (try? e.value.goInt(e.key)) ?? nil { out[e.key] = Int64(n) } }
            return out
        }
    }

    /// A room removed for good by the running server (`roomRemove`): its last seq checked there, under its lock.
    public func removeRoom(_ room: String, id: String, lastSeq: Int64) async throws {
        try await runThrowing {
            guard let c = self.child, c.ready, let fd = c.control else { throw HostError(.unavailable, "chat is not ready — doz chat status") }
            self.controlID += 1
            let rid = "r\(self.controlID)"
            let req = ChatJSON.encode(.map(["version": .int(1), "id": .string(rid),
                                            "roomRemove": .map(["room": .string(room), "id": .string(id), "lastSeq": .int(lastSeq)])])) + [0x0A]
            guard let v = self.exchange(fd, req, seconds: 10, what: "the removal of \(room)", matches: { $0.field("id")?.stringValue == rid }) else {
                throw HostError(.unavailable, "the chat server did not answer the removal of \(room)")
            }
            if let why = v.field("refused")?.stringValue { throw HostError(.invalidPhase, why) }
            guard v.field("removed")?.stringValue == room else { throw HostError(.failed, "the chat server did not remove \(room)") }
        }
    }

    /// 766: one of Dozable's own control requests (`systemAsk`, `systemAskClose` — ChatSystemAsks.swift) to the running
    /// server: its answer line, or why there is none. A `refused` answer is thrown as `invalidPhase` with the server's words.
    public func control(_ field: String, _ body: JValue, seconds: Double = 10) async throws -> JValue {
        try await runThrowing {
            guard let c = self.child, c.ready, let fd = c.control else { throw HostError(.unavailable, "chat is not ready — doz chat status") }
            self.controlID += 1
            let rid = "s\(self.controlID)"
            let req = ChatJSON.encode(.map(["version": .int(1), "id": .string(rid), field: body])) + [0x0A]
            guard let v = self.exchange(fd, req, seconds: seconds, what: field, matches: { $0.field("id")?.stringValue == rid }) else {
                throw HostError(.unavailable, "the chat server did not answer (\(field))")
            }
            if let why = v.field("refused")?.stringValue { throw HostError(.invalidPhase, why) }
            return v
        }
    }

    /// Asks the running server to take the files it was just written (`ChatReload`): one request line, one answer within
    /// `reloadSeconds`. True only when it answered `reloaded` with these files' sha; anything else is logged and the
    /// caller restarts it.
    private func reload(_ fd: Int32, _ files: Files) -> Bool {
        let sha = files.reloadSHA
        let req = Array(#"{"version":1,"reload":"\#(sha)"}"#.utf8) + [0x0A]
        guard let v = exchange(fd, req, seconds: Self.reloadSeconds, what: "a reload",
                               matches: { $0.field("id") == nil && ($0.field("reloaded") != nil || $0.field("refused") != nil) }) else {
            HostLog.line("chat: restarting the chat server to take the change")
            return false
        }
        if v.field("reloaded")?.stringValue == sha {
            HostLog.line("chat: the chat server took a change of participants without a restart")
            return true
        }
        HostLog.line("chat: the chat server refused a reload (\(v.field("refused")?.stringValue ?? "no reason") — restarting it")
        return false
    }

    /// The webhook entries the server is handed (only the ones read from the keychain, judged by the rule), and what the
    /// state says of each — `set`, `not set` or `unreadable`, never a value. An entry that cannot be read is withheld
    /// and tried again every minute; when it can be read the files change and the server restarts with it.
    private func webhookInput(_ d: ChatDirectory, now: Double) -> Data {
        let used = d.webhookEntries
        var warnings: [String] = []
        var states: [String: String] = [:]
        var give: [String: ChatWebhookEntry] = [:]
        for name in used.keys.sorted() {
            switch entry(name, now: now) {
            case .set(let e):
                if let why = ChatWebhookAddress.refusal(url: e.url, header: e.authorization) {
                    states[name] = "unreadable"
                    warnings.append("the webhook entry \(name) is not used: \(why) — doz chat webhook set \(name)")
                } else {
                    states[name] = "set"
                    give[name] = e
                }
            case .missing:
                states[name] = "not set"
                warnings.append("no webhook entry \(name) for \(used[name]!.joined(separator: ", ")) — doz chat webhook set \(name)")
            case .unreadable(let why, _):
                states[name] = "unreadable"
                warnings.append("the webhook entry \(name) cannot be read: \(why)")
            }
        }
        var bytes = give.isEmpty ? Data() : ChatWebhookEntries.pipeBytes(give)
        if bytes.count > ChatWebhookPipe.maxBytes {
            warnings.append("the webhook entries are more than \(ChatWebhookPipe.maxBytes >> 10) KiB together; none is handed to the server")
            bytes = Data()
        }
        st.webhooks = states.isEmpty ? nil : states
        st.warnings = warnings.isEmpty ? nil : warnings
        return bytes
    }

    private func start(_ files: Files) {
        // A server already on the data folder: ours from before (the daemon was killed and it has not noticed yet) is
        // stopped; anyone else's is a fault — two servers never share a data folder.
        if let other = processes.server(dataDir: paths.data).pid, other != child?.pid {
            let args = processes.arguments(of: pid_t(other)) ?? []
            guard let i = args.firstIndex(of: "--config"), i + 1 < args.count, args[i + 1] == paths.config else {
                st.state = "stopped"
                st.problem = "another chat server holds \(DisplayPath.tilde(paths.data)) (pid \(other))"
                heldFor = files
                return
            }
            HostLog.line("chat: an earlier chat server of this store still runs (pid \(other)) — stopping it")
            stopProcess(pid_t(other), reapable: false)
        }
        rotateLog()
        var args = ["chat", "serve", "--config", paths.config, "--bind", ChatConfigFile.bind, "--token-hashes", paths.tokens,
                    "--owner-socket", paths.socket, "--supervised"]
        // 771: where it relays an agent's journal and work-description calls — this daemon's own socket.
        if let d = daemonSocket { args += ["--daemon-socket", d] }
        // The control channel: descriptor 4, one end of a socketpair (argv names the descriptor only).
        if processes.offersControl { args += ["--control-fd", "4"] }
        // The webhook entries come on descriptor 3, a pipe: argv names the descriptor only.
        if !files.webhooks.isEmpty { args += ["--webhooks-fd", "3"] }
        // The sessions folder only while a participant is delivered to by inbox: otherwise the server reads nothing outside
        // its data folder.
        if let s = files.sessions { args += ["--claude-sessions", s, "--held-sessions", paths.held] }
        var env = ["PATH": "/usr/bin:/bin"]
        for k in ["HOME", "LANG", "TMPDIR"] { if let v = environment[k] { env[k] = v } }
        for (k, v) in testEnvironment { env[k] = v }
        do {
            let (pid, control) = try processes.spawnSupervised(executable: executable, arguments: args, environment: env, log: paths.serverLog,
                                                               input: files.webhooks.isEmpty ? nil : files.webhooks)
            child = Child(pid: pid, started: Self.now(), files: files, ready: false, control: control)
            // The closed set first, before the server says it is ready (it waits for this line before its ports answer).
            if let fd = control { ChatRoomControl.write(fd, closedLine().bytes) }
            st.pid = pid
            st.state = "starting"
            st.ready = false
            st.startedAt = Date()
            HostLog.line("chat: the chat server started (pid \(pid)) — 127.0.0.1, page port \(settings.pagePort), line port \(settings.linePort)"
                         + (remoteHere.isEmpty ? "" : "; also on \(remoteHere.joined(separator: ", "))"))
        } catch {
            st.state = "stopped"
            st.problem = "the chat server could not be started: \(error)"
            heldFor = files
        }
    }

    /// The child exited by itself (or was killed by someone else).
    private func exited(_ c: Child, _ end: ChatChildExit) {
        if let fd = c.control { close(fd) }
        child = nil
        st.pid = nil
        st.ready = false
        st.lastExit = end.text
        HostLog.line("chat: the chat server (pid \(c.pid)) ended: \(end.text)")
        failed(c, end, why: nil)
    }

    private func failed(_ c: Child, _ end: ChatChildExit, why: String?) {
        let line = why ?? lastLogLine()
        switch policy.exited(code: end.code, upSeconds: Self.now() - c.started, now: Self.now()) {
        case .stopped:
            st.state = "stopped"
            st.problem = portHint(line) ?? line
            heldFor = c.files
        case .failing:
            st.state = "failing"
            st.problem = "it failed \(ChatRestartPolicy.failingAfter) times in 10 minutes (doz chat on tries again)" + (line.isEmpty ? "" : ": " + line)
            heldFor = c.files
        case .retry(let after):
            st.state = "restarting"
            st.restarts += 1
            st.problem = line.isEmpty ? nil : line
            nextTry = Self.now() + after
        }
    }

    /// A port the person never chose (at its default) that another program holds: chat takes a free one instead — the next
    /// above it, else the system's — and saves it in this Mac's settings, so it stays the same across restarts (sandboxes,
    /// tokens and webhook bodies carry the line port). A chosen port that is taken is refused as before (`portHint`).
    private func moveTakenDefaults() {
        var avoid = Set(settings.dashboards.values).union([settings.pagePort, settings.linePort])
        var moved: [String: Int] = [:], words: [String] = []
        for (key, word, port, chosen) in [(SettingKey.chatPagePort, "page", settings.pagePort, settings.pageChosen),
                                          (SettingKey.chatLinePort, "line", settings.linePort, settings.lineChosen)]
        where !chosen && processes.portInUse(port) {
            guard let p = ChatPortChoice.free(after: port, avoid: avoid, inUse: processes.portInUse, system: processes.freePort) else { continue }
            moved[key] = p
            avoid.insert(p)
            words.append("\(word) port \(port) was taken by another program; chat uses \(p) (saved in your settings)")
        }
        guard !moved.isEmpty else { return }
        do { try savePorts(moved) } catch {
            HostLog.line("chat: a free port was found but not saved (\(error)) — the taken default stays")
            return
        }
        if let p = moved[SettingKey.chatPagePort] { settings.pagePort = p; settings.pageChosen = true }
        if let p = moved[SettingKey.chatLinePort] { settings.linePort = p; settings.lineChosen = true }
        st.note = words.joined(separator: "; ")
        HostLog.line("chat: " + st.note!)
    }

    /// "a port is in use" said with the setting to change.
    private func portHint(_ line: String) -> String? {
        guard line.contains("a port is in use") else { return nil }
        if processes.portInUse(settings.linePort) {
            return "line port \(settings.linePort) is in use by another program — doz config set chat.line_port N"
        }
        if processes.portInUse(settings.pagePort) {
            return "page port \(settings.pagePort) is in use by another program — doz config set chat.page_port N"
        }
        return line
    }

    /// Stops our child: SIGTERM, then SIGKILL after 5 s; reaped. `counted`: never (only exits it chose count).
    private func stopChild(counted: Bool) {
        guard let c = child else { return }
        child = nil
        st.pid = nil
        st.ready = false
        if let fd = c.control { close(fd) }
        let end = stopProcess(c.pid, reapable: true)
        if let end { st.lastExit = end.text }
        HostLog.line("chat: the chat server (pid \(c.pid)) stopped")
    }

    @discardableResult
    private func stopProcess(_ pid: pid_t, reapable: Bool) -> ChatChildExit? {
        processes.signal(pid, SIGTERM)
        let until = Self.now() + Self.stopSeconds
        while Self.now() < until {
            if reapable, let e = processes.reap(pid) { return e }
            if !reapable, kill(pid, 0) != 0 { return nil }
            usleep(50_000)
        }
        processes.signal(pid, SIGKILL)
        let kill2 = Self.now() + 2
        while Self.now() < kill2 {
            if reapable, let e = processes.reap(pid) { return e }
            if !reapable, kill(pid, 0) != 0 { return nil }
            usleep(20_000)
        }
        return nil
    }

    /// The server's last line on standard error, without its time and its `chat: ` (never a secret: it logs none).
    private func lastLogLine() -> String {
        guard let fh = FileHandle(forReadingAtPath: paths.serverLog) else { return "" }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        try? fh.seek(toOffset: size > 4096 ? size - 4096 : 0)
        let text = String(decoding: (try? fh.readToEnd()) ?? Data(), as: UTF8.self)
        guard var l = text.split(separator: "\n").last.map(String.init) else { return "" }
        if let r = l.range(of: #"^\d{4}/\d\d/\d\d \d\d:\d\d:\d\d "#, options: .regularExpression) { l.removeSubrange(r) }
        if l.hasPrefix("chat: ") { l.removeFirst(6) }
        return String(l.prefix(300))
    }

    private func rotateLog() {
        var s = stat()
        if stat(paths.serverLog, &s) == 0, s.st_size > Self.logLimit { rename(paths.serverLog, paths.serverLog + ".1") }
    }

    static func timestamp() -> String {
        ISODates.string(Date())
    }
}

/// The real system: posix_spawn, waitpid, kill, the server's own status, KERN_PROCARGS2.
public struct ChatSystemProcesses: ChatProcesses {
    public init() {}

    public var offersControl: Bool { true }

    public func spawn(executable: String, arguments: [String], environment: [String: String], log: String, input: Data?) throws -> pid_t {
        try spawn(executable: executable, arguments: arguments, environment: environment, log: log, input: input, control: -1)
    }

    /// The control channel: a socketpair; the child's end becomes its descriptor 4 and is closed here, the other end
    /// (close-on-exec) is answered.
    public func spawnSupervised(executable: String, arguments: [String], environment: [String: String], log: String, input: Data?) throws -> (pid: pid_t, control: Int32?) {
        var sv: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sv) == 0 else { throw HostError(.failed, "cannot make a socketpair: \(String(cString: strerror(errno)))") }
        for f in sv { _ = fcntl(f, F_SETFD, FD_CLOEXEC) }
        var on: Int32 = 1
        _ = setsockopt(sv[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // Kept off 3 and 4, so neither dup2 below lands on a descriptor another one still needs.
        let childEnd = fcntl(sv[1], F_DUPFD_CLOEXEC, 10)
        close(sv[1])
        guard childEnd >= 0 else { close(sv[0]); throw HostError(.failed, "cannot move a socket: \(String(cString: strerror(errno)))") }
        defer { close(childEnd) }
        do {
            let pid = try spawn(executable: executable, arguments: arguments, environment: environment, log: log, input: input, control: childEnd)
            return (pid, sv[0])
        } catch {
            close(sv[0])
            throw error
        }
    }

    /// `control`: the child's end of the control channel, made its descriptor 4 (-1: none).
    func spawn(executable: String, arguments: [String], environment: [String: String], log: String, input: Data?, control: Int32) throws -> pid_t {
        let logFD = open(log, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard logFD >= 0 else { throw HostError(.failed, "cannot open \(log): \(String(cString: strerror(errno)))") }
        defer { close(logFD) }
        // The input: a pipe, written whole (it fits: at most ChatWebhookPipe.maxBytes) and its write end closed BEFORE the
        // child starts, so the child reads to its end; the read end becomes the child's descriptor 3 and is closed here.
        var readFD: Int32 = -1
        if let input {
            guard input.count <= ChatWebhookPipe.maxBytes else { throw HostError(.failed, "the input for the chat server is too large") }
            var p: [Int32] = [-1, -1]
            guard pipe(&p) == 0 else { throw HostError(.failed, "cannot make a pipe: \(String(cString: strerror(errno)))") }
            for f in p { _ = fcntl(f, F_SETFD, FD_CLOEXEC) }
            _ = fcntl(p[1], F_SETFL, fcntl(p[1], F_GETFL) | O_NONBLOCK)
            let wrote = input.withUnsafeBytes { b -> Int in b.isEmpty ? 0 : Darwin.write(p[1], b.baseAddress!, b.count) }
            close(p[1])
            guard wrote == input.count else {
                close(p[0])
                throw HostError(.failed, "cannot hand the chat server its webhook entries (the pipe took \(max(wrote, 0)) of \(input.count) bytes)")
            }
            // Never dup2 a descriptor onto itself (its close-on-exec would stay), nor onto 4 before 4 is set: keep the
            // read end off 3 and 4.
            if p[0] == 3 || p[0] == 4 {
                let moved = fcntl(p[0], F_DUPFD_CLOEXEC, 10)
                close(p[0])
                guard moved >= 0 else { throw HostError(.failed, "cannot move a pipe: \(String(cString: strerror(errno)))") }
                readFD = moved
            } else {
                readFD = p[0]
            }
        }
        defer { if readFD >= 0 { close(readFD) } }
        var fa: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fa, logFD, 1)
        posix_spawn_file_actions_adddup2(&fa, logFD, 2)
        if readFD >= 0 { posix_spawn_file_actions_adddup2(&fa, readFD, 3) }
        if control >= 0 { posix_spawn_file_actions_adddup2(&fa, control, 4) }
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Only 0, 1, 2 (and 3, the webhook entries' pipe, when there are any) reach the child; its own process group (a signal to the daemon's group never reaches it).
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none); sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &all)
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { for p in argv { free(p) } }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for p in envp { free(p) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &fa, &attr, argv, envp)
        guard rc == 0 else { throw HostError(.failed, "posix_spawn \(executable): \(String(cString: strerror(rc)))") }
        return pid
    }

    public func reap(_ pid: pid_t) -> ChatChildExit? {
        var status: Int32 = 0
        let r = waitpid(pid, &status, WNOHANG)
        if r == 0 { return nil }
        if r < 0 { return errno == ECHILD ? ChatChildExit() : nil }
        let sig = status & 0x7f
        if sig == 0 { return ChatChildExit(code: (status >> 8) & 0xff) }
        return ChatChildExit(signal: sig)
    }

    public func signal(_ pid: pid_t, _ sig: Int32) { kill(pid, sig) }

    public func server(dataDir: String) -> (pid: Int32?, ready: Bool) {
        let s = ChatServer.status(dataDir: dataDir, release: "")
        return (s.running ? Int32(s.pid) : nil, s.ready)
    }

    public func arguments(of pid: pid_t) -> [String]? { ProcessArguments.of(pid) }

    public func portInUse(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = in_port_t(UInt16(port).bigEndian)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        return r != 0 && errno == EADDRINUSE
    }
}

/// A process's arguments (KERN_PROCARGS2) — to tell our own chat server from another program on the data folder, and
/// (`startedAs`) a running menu bar app whose program file is gone from what it was started as.
public enum ProcessArguments {
    /// The path the process was executed from (KERN_PROCARGS2's first string) and its argv[0]; [] when unreadable.
    public static func startedAs(_ pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        var i = 4
        let s0 = i
        while i < size, buf[i] != 0 { i += 1 }
        let exec = String(decoding: buf[s0..<i], as: UTF8.self)
        let argv0 = of(pid)?.first ?? ""
        return [exec, argv0].filter { !$0.isEmpty }
    }

    public static func of(_ pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }            // the executable's path
        while i < size, buf[i] == 0 { i += 1 }            // its padding
        var out: [String] = []
        while out.count < argc, i < size {
            let start = i
            while i < size, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[start..<i], as: UTF8.self))
            i += 1
        }
        return out
    }
}

/// A free port for chat when a default one is taken (`ChatSupervisor.moveTakenDefaults`).
public enum ChatPortChoice {
    /// How far above a taken default the next free port is looked for before the system is asked.
    public static let scan = 20

    /// The first port above `taken` (up to `scan`) that is free and not in `avoid`, else the system's free port.
    public static func free(after taken: Int, avoid: Set<Int>, inUse: (Int) -> Bool, system: () -> Int?) -> Int? {
        for p in (taken + 1)...(taken + scan) where p <= 65_535 && !avoid.contains(p) && !inUse(p) { return p }
        if let p = system(), p >= 1024, !avoid.contains(p) { return p }
        return nil
    }

    /// This Mac's settings file, with these port settings written (each through the schema's validation).
    public static func save(_ ports: [String: Int]) throws {
        var s = DozableSettings.load()
        for (k, v) in ports.sorted(by: { $0.key < $1.key }) { s = try s.writing(k, .int(v)) }
    }

    /// A port of 127.0.0.1 the system gives (bound to 0, read back, let go).
    public static func systemFreePort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = 0
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else { return nil }
        var out = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &out, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }) == 0 else { return nil }
        return Int(UInt16(bigEndian: out.sin_port))
    }
}
