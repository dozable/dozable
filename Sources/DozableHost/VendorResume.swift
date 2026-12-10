import Darwin
import Foundation

// 791n — continuing a conversation a vendor's program holds (`doz agent new NAME --from VENDOR:ID`). Each vendor is resumed by
// its own mechanism, behind this seam; a vendor that cannot be resumed transparently (by exact id, with nothing lost) is
// refused before anything happens, naming its limit. Claude Code is the first adapter; every other vendor answers "not
// supported yet". Everything here is pure or READ-ONLY: Claude's own files are read defensively (a regular file of this
// user's, no link in its path, at most 64 KiB) and the `<pid>.<hash>.key` beside each record is never opened — a secret.

/// One live process that has a conversation open, as its vendor records it.
public struct ConversationHolder: Codable, Equatable, Sendable {
    public var pid: Int
    /// The conversation it holds.
    public var conversation: String
    public var cwd: String?
    /// The name the vendor shows for it, and where that name came from (`user`: given with `--name` or `/rename`).
    public var name: String?
    public var nameSource: String?
    /// The vendor's own word for what it is doing (`idle`, `busy`, …; nil: the version records none).
    public var status: String?
    /// The Remote Control session the conversation is attached to (Claude's `bridgeSessionId`; nil: none, or unreadable).
    public var remote: String?
    /// `interactive` (a terminal) or another kind the vendor records (a background session).
    public var kind: String?
    public init(pid: Int, conversation: String) { self.pid = pid; self.conversation = conversation }
}

/// Whether a conversation's holder is between turns — by its own evidence, never by time; can't tell is never idle.
public enum IdleVerdict: Equatable, Sendable {
    case idle
    case working(String)
    case cantTell(String)

    public var isIdle: Bool { self == .idle }
    public var words: String {
        switch self {
        case .idle: return "idle"
        case .working(let w): return "working (\(w))"
        case .cantTell(let w): return "can't tell whether it is idle (\(w))"
        }
    }
}

public enum VendorResume {
    /// The vendors `--from` names, and the program each makes the agent run.
    /// 853: derived from the vendor adapters that can be continued by exact id (`VendorAgent.resumesByExactID`).
    public static let programs: [String: String] = Dictionary(uniqueKeysWithValues:
        VendorAgents.all.filter(\.resumesByExactID).map { ($0.vendor, $0.id) })

    /// `VENDOR:ID` split and checked (pure). `claude:self` is resolved by the CLI before it is sent.
    public static func parse(_ from: String) throws -> (vendor: String, id: String) {
        guard let colon = from.firstIndex(of: ":"), colon != from.startIndex else {
            throw HostError(.usage, "--from takes VENDOR:ID, like claude:0b7c… (a conversation's id)")
        }
        let vendor = from[..<colon].lowercased()
        let rest = String(from[from.index(after: colon)...])
        if let why = refusal(vendor: vendor) { throw HostError(.unavailable, why) }
        guard let id = MacPlace.claudeSessionID(rest) else {
            throw HostError(.usage, "\(rest.prefix(60)) is not a Claude conversation's id (a UUID — doz sessions find-conversation lists them)")
        }
        return (vendor, id)
    }

    /// Why `vendor` cannot be continued here (nil: it can). Each names the vendor's own limit; nothing is ever moved with a loss.
    public static func refusal(vendor: String) -> String? {
        if VendorAgents.adapter(vendor: vendor)?.resumesByExactID == true { return nil }
        switch vendor {
        case "claude": return nil
        case "codex":
            return "continuing a conversation is not supported yet for codex: its hang-up and its resume by id are not yet checked against the pinned Codex"
        case "gemini":
            return "continuing a conversation is not supported yet for gemini: Gemini CLI resumes only its newest or a numbered conversation, not one by id — moving it could open the wrong one"
        case "grok":
            return "continuing a conversation is not supported yet for grok: Grok Build can't resume a conversation"
        case "cursor":
            return "continuing a conversation is not supported yet for cursor: Dozable doesn't know Cursor's agent yet"
        case "antigravity", "pi", "opencode", "copilot", "kimi", "qwen", "droid", "factory":
            return "continuing a conversation is not supported yet for \(vendor): it resumes only the folder's newest conversation, not one by id — moving it could open the wrong one"
        default:
            return "continuing a conversation is not supported yet for \(vendor.prefix(40)) (only claude: is)"
        }
    }
}

/// The Claude Code adapter (P0, Claude Code 2.1.332): `<sessions>/<pid>.json` names each running process's conversation
/// (`sessionId`), its folder, its name, its `status` and its Remote Control session (`bridgeSessionId`); a hang-up is a clean
/// exit that removes the record; `--resume ID --remote-control NAME` keeps the conversation AND the Remote Control session.
public enum ClaudeResume {
    /// The records in `sessions` whose process is alive — `<pid>.json` only (never `<pid>.<hash>.key`).
    public static func records(sessions: String, alive: (Int) -> Bool) -> [ConversationHolder] {
        let dir = MacFencePaths.resolve(sessions) ?? sessions
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        var out: [ConversationHolder] = []
        for n in names.sorted() where n.hasSuffix(".json") {
            guard let pid = Int(n.dropLast(".json".count)), pid > 1, alive(pid),
                  let d = try? MacFenceHostFS.readRegular(dir + "/" + n, maximum: 64 << 10),
                  var h = record(d) else { continue }
            h.pid = pid
            out.append(h)
            if out.count >= ClaudeConversations.maximumFiles { break }
        }
        return out
    }

    /// One record parsed (pure; nil: not JSON, or no UUID `sessionId`). The pid comes from the file's name.
    public static func record(_ d: Data) -> ConversationHolder? {
        guard let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let id = MacPlace.claudeSessionID(o["sessionId"] as? String) else { return nil }
        var h = ConversationHolder(pid: (o["pid"] as? Int) ?? 0, conversation: id)
        func text(_ k: String, _ max: Int = 200) -> String? {
            guard let s = o[k] as? String, !s.isEmpty, s.count <= max, !s.unicodeScalars.contains(where: { $0.value < 0x20 }) else { return nil }
            return s
        }
        h.cwd = text("cwd", 4096).flatMap { $0.hasPrefix("/") ? $0 : nil }
        h.name = text("name")
        h.nameSource = text("nameSource", 40)
        h.status = text("status", 40)
        h.remote = text("bridgeSessionId", 200)
        h.kind = text("kind", 40)
        return h
    }

    /// The live processes holding conversation `id`.
    public static func holders(_ id: String, sessions: String, alive: (Int) -> Bool) -> [ConversationHolder] {
        records(sessions: sessions, alive: alive).filter { $0.conversation == id }
    }

    /// 792 (AD-F1): the record's words for an agent whose TURN is over but which keeps background work of its own — a
    /// `run_in_background` Bash task (a dev server), a Monitor. That work is not a turn: the agent sits at its prompt.
    /// It is what the move's plan says it loses ("background Bash and Monitor tasks"), never a reason to wait.
    public static let backgroundStatuses: Set<String> = ["shell", "shells", "monitor", "monitors", "background", "background-task", "background-tasks"]

    /// Idle from the TURN state — the record's own `status` (P0): `idle`, or a word for background work only (above), is
    /// idle; another word (`busy`, `waiting` for the person, …) is working; none is can't tell. Never from the process's
    /// children: an idle agent with a live background server is idle.
    public static func idle(_ h: ConversationHolder) -> IdleVerdict {
        guard let s = h.status?.lowercased() else { return .cantTell("its Claude Code records no status — an older version") }
        return s == "idle" || backgroundStatuses.contains(s) ? .idle : .working(s)
    }

    /// The source's argv as a command Dozable can start: `claude …` as it is; Claude Code run through an interpreter — node
    /// (`node …/bin/claude …`, `node …/@anthropic-ai/claude-code/cli.js …`) or a shell (`sh …/claude …`: how the kernel
    /// shows a script started as `claude`) — becomes the script itself (`…/claude …`; `claude …` for cli.js). nil: not
    /// Claude Code.
    public static func command(_ argv: [String]) -> [String]? {
        if MacPlace.isClaude(argv) { return argv }
        guard argv.count >= 2, ["node", "sh", "bash", "zsh", "dash"].contains((argv[0] as NSString).lastPathComponent) else { return nil }
        let script = argv[1]
        if (script as NSString).lastPathComponent == "claude" { return [script] + argv.dropFirst(2) }
        if (argv[0] as NSString).lastPathComponent == "node", script.contains("@anthropic-ai/claude-code/") { return ["claude"] + argv.dropFirst(2) }
        return nil
    }

    /// The held command (pure; `VendorResumeClaudeTests`' invariants): every conversation choice taken out and ONE
    /// `--resume ID` put back (`MacPlace.restartArgv`), every other flag kept as it was — never `--fork-session`,
    /// `--continue` or a bypass flag the source did not have — and the name Claude shows carried when the person gave it.
    public static func resumeArgv(_ source: [String], id: String, shown: (name: String, source: String?)?) -> [String] {
        var argv = MacPlace.restartArgv(source, fresh: false, knownID: id, transcriptExists: { _ in true }, hasConversation: true).argv
        if let s = shown, MacPlace.carriesName(argv, held: s) { argv = MacPlace.withDisplayName(argv, s.name) }
        return argv
    }

    /// Why this holder can't be moved transparently (nil: it can) — named, so nothing is ever moved with a loss.
    public static func refusal(argv: [String], environment: [String: String], kind: String?) -> String? {
        if environment["CLAUDECODE"] != nil {
            return "it was started from inside another Claude Code (CLAUDECODE is set in its environment): moving it would make it a Claude inside nothing"
        }
        if let p = MacPlace.programIndex(argv), argv[(p + 1)...].contains(where: { $0 == "-p" || $0 == "--print" }) {
            return "it runs with --print (not interactive): there is no conversation to continue"
        }
        if let k = kind, k != "interactive" {
            return "it is a Claude Code background session (\(k)): continuing one is not supported yet — end it with claude stop, then run this again"
        }
        return nil
    }

    /// The conversation's folder when no process holds it: the `cwd` its transcript records, found under `projects`.
    public static func transcriptFolder(_ id: String, projects: String) -> String? {
        let root = MacFencePaths.resolve(projects) ?? projects
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: root) else { return nil }
        for d in dirs.sorted() {
            let p = root + "/" + d + "/" + id + ".jsonl"
            var st = stat()
            guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, let ht = ClaudeConversations.headTail(p) else { continue }
            if let cwd = ClaudeConversations.summary(head: ht.head, tail: ht.tail).cwd { return cwd }
        }
        return nil
    }

    /// The display name a conversation's transcript gives (its newest `/rename`), when nothing holds it.
    public static func transcriptName(_ id: String, folder: String, projects: String) -> String? {
        ClaudeConversations.displayName(id: id, workdir: folder, projects: projects)
    }
}

/// What a move carries of the source's environment, and what it drops (pure — `AgentMovePlanTests`). Everything the program
/// was started with is carried, but the terminal's own variables (Deckhold is the terminal now), what Dozable sets for the
/// session (`DECKHOLD_*`, `CHAT_URL`, `CHAT_TOKEN*`), and `CLAUDECODE` (a Claude inside Claude — such a source is refused
/// anyway). The person's own `CLAUDE_CODE_*` settings ARE carried: they are the program's settings, not markers inherited
/// from the daemon (the exception to `MacSessionsEnvironment.isRefusedName`, for a moved conversation only).
public enum CarriedEnvironment {
    public static func isTerminalOwn(_ k: String) -> Bool {
        if ["TERM", "COLORTERM", "SHLVL", "PWD", "OLDPWD", "_", "TERM_SESSION_ID", "TMUX", "TMUX_PANE", "STY", "WINDOWID",
            "SECURITYSESSIONID", "DOZ_TTY"].contains(k) { return true }
        return ["TERM_PROGRAM", "ITERM_", "__CF", "XPC_", "LC_TERMINAL", "KITTY_", "WEZTERM_", "ALACRITTY_", "GHOSTTY_", "VSCODE_"]
            .contains { k.hasPrefix($0) }
    }

    /// Names Dozable sets itself for a held session.
    public static func isDozableOwn(_ k: String) -> Bool {
        k.hasPrefix("DECKHOLD_") || k == "CHAT_URL" || k == "CHAT_TOKEN" || k == "CHAT_TOKEN_FILE"
    }

    /// The carried values and the dropped names.
    public static func split(_ env: [String: String]) -> (carried: [String: String], dropped: [String]) {
        var carried: [String: String] = [:], dropped: [String] = []
        for (k, v) in env {
            if k.isEmpty || k.contains("=") || k == "CLAUDECODE" || isTerminalOwn(k) || isDozableOwn(k) { dropped.append(k); continue }
            carried[k] = v
        }
        return (carried, dropped.sorted())
    }

    /// Why a carried name can't be set (nil: it can) — never `CLAUDECODE`.
    public static func refusal(_ k: String) -> String? {
        if k.isEmpty || k.contains("=") || k.utf8.contains(0) { return "\(k) is not a variable name" }
        if k == "CLAUDECODE" { return "CLAUDECODE is never carried: it would tell the program it runs inside Claude Code" }
        return nil
    }

    /// The keychain item holding session `s`'s carried values (JSON) — names only ever in the record.
    public static func service(store: URL, session s: String) -> String {
        "com.dozable.session-env." + SHA256Hex.of(store.standardizedFileURL.path).prefix(8) + "." + s
    }

    /// The values' fingerprint, recorded beside their names (12 hex of sha256 of the sorted JSON).
    public static func fingerprint(_ env: [String: String]) -> String {
        let d = (try? JSONSerialization.data(withJSONObject: env, options: [.sortedKeys])) ?? Data()
        return String(SHA256Hex.of(String(decoding: d, as: UTF8.self)).prefix(12))
    }

    /// Keep `env` for session `s` (`KeychainChunks` above one item's 1800 bytes; refused above eight).
    public static func write(_ k: KeychainAccess, store: URL, session s: String, _ env: [String: String]) throws {
        let d = try JSONSerialization.data(withJSONObject: env, options: [.sortedKeys])
        try KeychainChunks.write(k, service: service(store: store, session: s), secret: String(decoding: d, as: UTF8.self))
    }

    /// Read back what was kept (nil: none, unreadable, or not this fingerprint).
    public static func read(_ k: KeychainAccess, store: URL, session s: String, fingerprint fp: String?) -> [String: String]? {
        guard case .found(let text) = KeychainChunks.read(k, service: service(store: store, session: s)),
              let env = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String] else { return nil }
        if let fp, fingerprint(env) != fp { return nil }
        return env
    }

    public static func remove(_ k: KeychainAccess, store: URL, session s: String) {
        KeychainChunks.remove(k, service: service(store: store, session: s))
    }
}
