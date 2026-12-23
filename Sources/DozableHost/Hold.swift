import CryptoKit
import Foundation

// 828: `doz hold` — hold a program in a session on this Mac, in a folder, and come back to it with the same command.
// Everything it decides is here, pure (no daemon, no files but `realpath`): the session's name from the folder, what a
// bare `doz hold` runs, the built-in configs, and whether to attach, show the not-running panel, refuse or start.
// Starting and attaching are `doz run @mac` and `doz attach @mac`'s own paths (`Hold` in DozableCLI).

/// What `doz hold` made — marked in the session's record (`MacSessionRecord.hold`); nil on every session it did not make
/// and on every record before it existed.
public struct MacHeld: Codable, Equatable, Sendable {
    /// What decided its command, in words ("your login shell", "the built-in claude", "your command").
    public var source: String?
    public init(source: String?) { self.source = source }
}

/// The session's name: the folder's, slugged like the dashboard's names.
public enum HoldNaming {
    /// The dashboard's rule for a name made from a free text (`workspaceNameFrom` in `put-in-workspace.js`): lower-case,
    /// every run of characters other than a-z, 0-9 and `-` → `-`, no `-` at either end. Never longer than it was.
    public static func slug(_ s: String) -> String {
        var out = ""
        var replacing = false
        for ch in s.lowercased().unicodeScalars {
            if ("a"..."z").contains(ch) || ("0"..."9").contains(ch) || ch == "-" {
                out.unicodeScalars.append(ch)
                replacing = false
            } else if !replacing {
                out.append("-")
                replacing = true
            }
        }
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    /// The name a folder whose name slugs to nothing (`/`, `日本`, `...`) gets.
    public static let fallback = "hold"

    /// `s` in at most `limit` characters: as it is when it fits, else its start and a 4-hex hash of the whole
    /// (`ManagerLaunch.sessionName`'s form), so two long names that share a start stay apart.
    public static func fit(_ s: String, limit: Int) -> String {
        guard s.count > limit else { return s }
        let h = SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
        var head = String(s.prefix(max(1, limit - 5)))
        while head.count > 1, head.hasSuffix("-") { head.removeLast() }
        return head + "-" + h.prefix(4)
    }

    /// `base` (slugged) with `-suffix`, the whole at most `MacPlace.maximumSessionName`: the base is shortened, never the suffix.
    public static func name(base: String, suffix: String?) throws -> String {
        let b = slug(base).isEmpty ? fallback : slug(base)
        guard let suffix else { return fit(b, limit: MacPlace.maximumSessionName) }
        let room = MacPlace.maximumSessionName - suffix.count - 1
        guard room >= 6 else {
            throw HostError(.invalid, "\(suffix) is too long to name a session after it (at most \(MacPlace.maximumSessionName - 7) characters) — doz hold --session NAME names it outright")
        }
        let n = fit(b, limit: room) + "-" + suffix
        try MacPlace.validateSessionName(n)
        return n
    }

    /// The folder's own name: `my-app`, or `my-app-claude` with a NAME.
    public static func folderName(_ folder: String, suffix: String?) throws -> String {
        try name(base: (folder as NSString).lastPathComponent, suffix: suffix)
    }

    /// The name used when the folder's own is taken by a session in another folder: `<parent>-<folder>[-NAME]`; nil when
    /// the folder has no parent with a name (`/`, `/x`).
    public static func parentName(_ folder: String, suffix: String?) -> String? {
        let parent = (folder as NSString).deletingLastPathComponent
        let p = (parent as NSString).lastPathComponent
        guard parent != "/", !parent.isEmpty, !slug(p).isEmpty else { return nil }
        let joined = p + "-" + (folder as NSString).lastPathComponent
        return try? name(base: joined, suffix: suffix)
    }

    /// A folder as compared: absolute, `.`/`..` removed, links resolved when it exists (`/tmp/x` is `/private/tmp/x`).
    public static func canonical(_ path: String) -> String {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        guard let r = realpath(std, nil) else { return std }
        defer { free(r) }
        return String(cString: r)
    }
}

/// The built-in configs: a NAME `doz hold` knows runs its program (words after `--` are appended). v1: the agent programs
/// Dozable already starts on this Mac (a workspace manager's: `ManagerLaunch.program`). One table.
public enum HoldConfigs {
    public struct Config: Equatable, Sendable {
        public var name: String
        public var argv: [String]
    }

    /// 853: one per vendor adapter (`VendorAgents`), by its first hold name; its other names (agy's `antigravity`) are
    /// found by `lookup` too.
    public static let builtIn: [Config] = VendorAgents.all.map { Config(name: $0.holdNames[0], argv: $0.defaultArgv) }

    public static func lookup(_ name: String) -> Config? {
        if let c = builtIn.first(where: { $0.name == name }) { return c }
        return VendorAgents.adapter(holdName: name).map { Config(name: $0.holdNames[0], argv: $0.defaultArgv) }
    }
    public static var names: [String] { builtIn.map(\.name) }
}

/// What a bare `doz hold` runs here — ONE resolver over an ordered list of sources, the first that answers decides. v1 has
/// one source, the login shell; later ones (the folder's project file, the workspace it belongs to, a per-user default)
/// go ahead of it without changing the command.
public enum HoldDefault {
    public struct Resolved: Equatable, Sendable {
        public var argv: [String]
        /// Which source decided, in words.
        public var source: String
    }

    public static func resolve(folder: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Resolved {
        let sources: [(String, [String: String]) -> Resolved?] = [loginShell]
        for s in sources { if let r = s(folder, environment) { return r } }
        return loginShell(folder, environment)!
    }

    static func loginShell(_ folder: String, _ env: [String: String]) -> Resolved? {
        let shell = env["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        return Resolved(argv: [shell, "-l"], source: "your login shell")
    }
}

/// What `doz hold` runs, from NAME and the words after `--`.
public enum HoldCommand {
    public static let yourCommand = "your command"

    public static func resolve(name: String?, extra: [String], folder: String,
                               environment: [String: String] = ProcessInfo.processInfo.environment) throws -> HoldDefault.Resolved {
        if let name, let c = HoldConfigs.lookup(name) {
            return HoldDefault.Resolved(argv: c.argv + extra, source: "the built-in \(c.name)")
        }
        if !extra.isEmpty { return HoldDefault.Resolved(argv: extra, source: yourCommand) }
        if let name {
            throw HostError(.invalid, "\(name) is not a program doz hold knows (\(HoldConfigs.names.joined(separator: ", "))) — say what it runs: doz hold \(name) -- CMD …")
        }
        return HoldDefault.resolve(folder: folder, environment: environment)
    }
}

/// One session on this Mac as `doz hold` sees it.
public struct HoldSessionFact: Equatable, Sendable {
    public var name: String
    public var folder: String?
    public var running: Bool
    public var hold: MacHeld?
    public var workspace: String?
    public var argv: [String]?
    public var exitCode: Int32?
    public var gone: Bool
    /// 916: the running program was started (or restarted) with a terminal's handoff — `SessionRow.startedWithHandoff`.
    public var startedWithHandoff: Bool?

    public init(name: String, folder: String?, running: Bool, hold: MacHeld? = nil, workspace: String? = nil, argv: [String]? = nil,
                exitCode: Int32? = nil, gone: Bool = false, startedWithHandoff: Bool? = nil) {
        self.name = name; self.folder = folder; self.running = running; self.hold = hold; self.workspace = workspace
        self.argv = argv; self.exitCode = exitCode; self.gone = gone; self.startedWithHandoff = startedWithHandoff
    }

    public init(_ r: SessionRow) {
        self.init(name: r.name, folder: r.folder, running: !r.ended, hold: r.hold, workspace: r.workspace, argv: r.argv,
                  exitCode: r.exitCode, gone: r.gone == true, startedWithHandoff: r.startedWithHandoff)
    }

    /// Who made it, as `--list` shows it: hold, workspace W, or run.
    public var owner: String {
        if hold != nil { return "hold" }
        if let w = workspace { return "workspace \(w)" }
        return "run"
    }

    /// The same, in a sentence.
    var ownerWords: String {
        if let w = workspace { return "workspace \(w)'s" }
        return "opened by doz run"
    }

    /// Its state in a word: running, ended (exit N), gone.
    public var state: String {
        if running { return "running" }
        if gone { return "gone" }
        return exitCode.map { "ended (exit \($0))" } ?? "ended"
    }
}

/// What `doz hold` does — the decision table, pure.
public enum HoldDecision: Equatable, Sendable {
    /// No session of the name: start it (`doz run @mac … --session NAME -- CMD`), then attach.
    case start(session: String)
    /// Hold's own session, running, in this folder: attach. `running`: its command, when it differs from the one asked now
    /// (which is NOT used — said in one line).
    case attach(session: String, running: [String]?)
    /// Hold's own session, in this folder, its program not running (ended, or its holder gone): attach to the not-running
    /// panel (`r` restarts) — never a silent restart.
    case panel(session: String)
    /// Refused (exit: not possible now), with what to do.
    case refuse(String)

    /// - `primary`: the folder's name (or `--session`'s); `fallback`: `<parent>-<folder>[-NAME]`, nil with `--session`.
    /// - `asked`: the command this call would run.
    /// `asked` is nil when the words given name no command (a name of your own with no `-- CMD`): fine for a session that
    /// exists — it is reached — and refused by the caller only when one has to be started.
    public static func decide(primary: String, fallback: String?, folder: String, asked: [String]?, sessions: [HoldSessionFact]) -> HoldDecision {
        func at(_ n: String) -> HoldSessionFact? { sessions.first { $0.name == n } }
        func here(_ s: HoldSessionFact) -> Bool { s.folder.map { HoldNaming.canonical($0) == HoldNaming.canonical(folder) } ?? false }
        func place(_ s: HoldSessionFact) -> String { s.folder.map { DisplayPath.tilde($0) } ?? "another folder" }
        func join(_ s: HoldSessionFact) -> HoldDecision {
            guard s.hold != nil else {
                return .refuse("session \(s.name) on this Mac is \(s.ownerWords), not one doz hold made, so doz hold does not join it — "
                               + "doz attach @mac \(s.name) reaches it; doz hold NAME or doz hold --session NAME holds another here")
            }
            // What it was started with carries the session's `--name` for Claude Code (`AgentLaunch.namedArgv`): compared alike.
            let same = asked.map { AgentLaunch.namedArgv($0, session: s.name) }
            if s.running { return .attach(session: s.name, running: s.argv.flatMap { asked == nil || $0 == asked || $0 == same ? nil : $0 }) }
            return .panel(session: s.name)
        }
        guard let p = at(primary) else { return .start(session: primary) }
        if here(p) { return join(p) }
        guard let fallback, fallback != primary else {
            return .refuse("session \(primary) on this Mac works in \(place(p)), not here — doz hold --session NAME names another")
        }
        guard let f = at(fallback) else { return .start(session: fallback) }
        if here(f) { return join(f) }
        return .refuse("sessions \(primary) (in \(place(p))) and \(fallback) (in \(place(f))) on this Mac are both taken — doz hold --session NAME names another")
    }
}
