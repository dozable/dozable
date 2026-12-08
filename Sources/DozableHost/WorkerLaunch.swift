import CryptoKit
import Foundation

/// How a worker (`doz worker add`) is launched — pure (`WorkerLaunchTests`): its isolation, its place's names, its token's
/// variables, an anonymous worker's name, the flags that do not go together, and the argv, environment and ports of one
/// launch (`AgentLaunch.plan`, the manager's builders). The token is never in any of it. `docs/engineering/workspaces.md`
/// ("Workers").
public enum WorkerIsolation {
    /// The isolation a worker gets — the narrowest unless asked: as asked; else vm when the workspace's default or (from a
    /// bot) the bot's default is vm; else fenced. Never unfenced unless named (`--isolation unfenced`), whatever a default
    /// says.
    public static func resolve(asked: String?, workspaceDefault: String?, botDefault: String?) throws -> ManagerIsolation {
        if let a = IsolationWord.stored(asked) {
            guard let i = ManagerIsolation(rawValue: a) else {
                throw HostError(.invalid, "--isolation is fenced, sandbox or unfenced, not \(a.prefix(40))")
            }
            return i
        }
        return workspaceDefault == "vm" || botDefault == "vm" ? .vm : .fenced
    }
}

public enum WorkerLaunch {
    /// What every Claude Code worker Dozable starts may do without asking: talk in chat. `--allow-tool` adds to a fenced one's.
    public static let defaultAllowedTools = ["Bash(dozchat:*)"]
    /// 797 (D-F13, the owner, 1 Dec: "if they are fenced then the protection is there — they should be able to run
    /// anything"): a FENCED Claude Code worker may also use every tool — any shell command, edit, write, read, search,
    /// fetch — without asking; the fence is what limits its files and network. A No-fence worker (it acts as you) keeps
    /// the default list only.
    public static let fencedAllowedTools = ["Bash", "Edit", "Write", "NotebookEdit", "Read", "Glob", "Grep", "WebFetch", "WebSearch"]
    /// A worker's allow-list: the default, then (fenced) every tool, then its own `--allow-tool` rules.
    public static func allowedTools(isolation: ManagerIsolation, extra: [String]) -> [String] {
        isolation == .fenced ? defaultAllowedTools + fencedAllowedTools + extra.filter { !fencedAllowedTools.contains($0) } : defaultAllowedTools
    }
    /// The permission modes a worker can be given (`--permissions`): `standard` (as today) or `bypass` (its own argv
    /// bypasses permissions — marked wherever it shows).
    public static let permissionModes = ["standard", "bypass"]
    /// The longest task (`--task`), in bytes.
    public static let maximumTaskBytes = 16 << 10
    /// The most workers `doz workspace new --worker` declares at once.
    public static let maximumDeclared = 16
    /// Where a VM worker's START is copied (under the image user's home): `~/.doz-workspace/NAME/start.md`.
    public static let vmStartFolder = ManagerLaunch.vmStartFolder

    /// A worker's own place: `W-NAME` (a session on this Mac, or a new sandbox) — or NAME alone when it already starts
    /// with `W-` (a template's agent is named for its workspace, `W-agent`: never `W-W-agent`) — or, over 32 characters (a
    /// session's limit), its first 27, `-` and 4 hex of the whole name's SHA-256.
    public static func placeName(workspace w: String, name: String) -> String {
        let full = name.hasPrefix(w + "-") ? name : w + "-" + name
        guard full.count > MacPlace.maximumSessionName else { return full }
        let h = SHA256.hash(data: Data(full.utf8)).map { String(format: "%02x", $0) }.joined()
        return String(full.prefix(27)) + "-" + h.prefix(4)
    }

    /// The token's variables: `CHAT_TOKEN` / `CHAT_TOKEN_FILE` in a place of its own; in a shared sandbox its own pair,
    /// `CHAT_TOKEN_<NAME>` / `CHAT_TOKEN_FILE_<NAME>` (upper case, `-` → `_`) — aliased to the plain pair for its session only.
    public static func tokenVariables(name: String, shared: Bool) -> (variable: String, fileVariable: String) {
        guard shared else { return (ManagerLaunch.tokenVariable, ManagerLaunch.tokenFileVariable) }
        let suffix = name.uppercased().replacingOccurrences(of: "-", with: "_")
        return (ManagerLaunch.tokenVariable + "_" + suffix, ManagerLaunch.tokenFileVariable + "_" + suffix)
    }

    /// An anonymous worker's name: the first free `botN` (N from 1).
    public static func nextAnonymousName(taken: Set<String>) -> String {
        var n = 1
        while taken.contains("bot\(n)") { n += 1 }
        return "bot\(n)"
    }

    /// What was asked, as the flags give it.
    public struct Flags: Equatable, Sendable {
        public var isolation: String?
        public var sandbox: String?
        public var session: String?
        public var cpus: Int?
        public var memory: String?
        public var agent: String?
        public var fromBot: String?
        public var name: String?
        public var allowTools: [String]
        /// 821: `--chrome`; 822: `--any-local-port`.
        public var chrome = false
        public var anyLocalPort = false
        public init(isolation: String? = nil, sandbox: String? = nil, session: String? = nil, cpus: Int? = nil, memory: String? = nil,
                    agent: String? = nil, fromBot: String? = nil, name: String? = nil, allowTools: [String] = [], chrome: Bool = false,
                    anyLocalPort: Bool = false) {
            self.isolation = isolation; self.sandbox = sandbox; self.session = session; self.cpus = cpus; self.memory = memory
            self.agent = agent; self.fromBot = fromBot; self.name = name; self.allowTools = allowTools; self.chrome = chrome
            self.anyLocalPort = anyLocalPort
        }
    }

    /// The flags that do not go together (nil: none), given the isolation they resolve to and the program it runs.
    public static func flagProblems(_ f: Flags, isolation: ManagerIsolation, program: String?) -> String? {
        flagProblem(f, isolation: isolation, program: program)?.text
    }

    /// The same, with the request's field each is about (`sandbox`, `cpus`, `memory`, `session`, `agent`, `name`,
    /// `allowTools`) — the plan shows it beside that field.
    public static func flagProblem(_ f: Flags, isolation: ManagerIsolation, program: String?) -> (field: String, text: String)? {
        let sizeField = f.cpus != nil ? "cpus" : "memory"
        if f.sandbox != nil {
            if f.isolation != nil { return ("sandbox", "--sandbox or --isolation, not both: a worker in a sandbox has the sandbox's isolation") }
            if f.cpus != nil || f.memory != nil { return (sizeField, "--cpus and --memory are for a new sandbox, not --sandbox (it keeps its own)") }
            if f.session != nil { return ("session", "--session names a session on this Mac; in --sandbox X the worker's session is its name") }
        }
        else if isolation != .vm, f.cpus != nil || f.memory != nil {
            return (sizeField, "--cpus and --memory go with --isolation sandbox (a Sandbox of its own)")
        } else if isolation == .vm, f.session != nil {
            return ("session", "--session names a session on this Mac; a worker in a Sandbox of its own has it named for it")
        }
        if f.chrome, f.sandbox != nil || isolation != .fenced {
            return ("chrome", "--chrome goes with a fenced worker on this Mac (a Sandbox or an unfenced worker runs Chrome without it)")
        }
        if f.anyLocalPort, f.sandbox != nil || isolation != .fenced {
            return ("anyLocalPort", "--any-local-port goes with a fenced worker on this Mac (a Sandbox has its own ports; an unfenced worker reaches every port)")
        }
        if let b = f.fromBot {
            if f.agent != nil { return ("agent", "--agent goes with an anonymous worker; \(b) runs its own agent") }
            if let n = f.name, n != b { return ("name", "a worker from an agent takes the agent's name: leave NAME out, or give \(b)") }
        }
        if !f.allowTools.isEmpty {
            guard f.sandbox == nil, isolation == .fenced, program == "claude" else {
                return ("allowTools", "--allow-tool goes with a fenced Claude Code worker (on this Mac)")
            }
            for t in f.allowTools {
                guard (1...200).contains(t.count), !t.hasPrefix("-"), !t.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                    return ("allowTools", "--allow-tool \(t.prefix(40)): a tool rule like Edit or \"Bash(git status:*)\" (1–200 characters)")
                }
            }
        }
        return nil
    }

    /// One worker's launch: `AgentLaunch.plan` with its role, its token's variables and its allow-list (the default list,
    /// then `--allow-tool`; only a fenced one takes any beyond the default).
    public static func plan(isolation: ManagerIsolation, agent: String, model: String?, bot: String?, startFile: String, pagePort: Int,
                            fingerprint: String, tokenFile: String? = nil, name: String, shared: Bool,
                            allowTools: [String] = [], permissionMode: String? = nil, session: String? = nil,
                            readFiles: [String] = []) throws -> ManagerLaunch.Plan {
        let v = tokenVariables(name: name, shared: shared)
        return try AgentLaunch.plan(role: .worker, isolation: isolation, agent: agent, model: model, bot: bot, startFile: startFile,
                                    pagePort: pagePort, fingerprint: fingerprint, tokenFile: tokenFile, variable: v.variable,
                                    fileVariable: v.fileVariable, allowedTools: allowedTools(isolation: isolation, extra: allowTools),
                                    permissionMode: permissionMode, session: session, readFiles: readFiles)
    }

    /// What isolates it, as a person reads it (`doz worker ls`'s CONTROL).
    public static func control(isolation: String?, shares: String? = nil) -> String {
        let base: String
        switch isolation {
        case "vm": base = "Sandbox · proxy · placeholders"
        case "unfenced": base = "no proxy · no placeholders · no guard · acts as you"
        case "fenced": base = "proxy · placeholders · guard"
        default: base = "—"
        }
        return base + (shares.map { " · shares \($0)" } ?? "")
    }

    /// The task as a list shows it: its first line, at most `limit` characters.
    public static func shortTask(_ t: String, limit: Int = 48) -> String {
        let first = t.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return first.count > limit ? String(first.prefix(limit - 1)) + "…" : first
    }
}

/// 803: a workspace's opt-in (`WorkspaceDefaults.workerBypass`, off by default) — its No-fence Claude Code WORKERS start with
/// their permissions bypassed, as the owner's own kept `--unfenced` sessions run. Pure (`WorkerBypassTests`). Only a worker
/// (never a manager), only No fence (a Fenced worker may use every tool already — `WorkerLaunch.fencedAllowedTools` — and a
/// Sandbox's approvals are skipped), only Claude Code (Codex has no such mode Dozable starts it with). The bypass is the
/// worker's own argv — the flag Dozable already gives a `--permissions bypass` worker (`AgentLaunch.plan`) —, so every place
/// that marks a bypassed session marks it (`MacPlace.bypassesPermissions`). docs/engineering/workspaces.md, "Workers".
public enum WorkerBypass {
    /// The flag: Claude Code's own permission mode, as `AgentLaunch.plan` writes it for a `bypass` worker.
    public static let flag = ["--permission-mode", "bypassPermissions"]

    /// Whether the workspace's setting applies to a worker of this isolation running this agent.
    public static func applies(isolation: ManagerIsolation, agent: String) -> Bool {
        isolation == .unfenced && ManagerLaunch.program(agent: agent) == "claude"
    }

    /// The permission mode a new worker is launched with: its own ask wins (`bypass`); else the workspace's bypass when it
    /// applies; else none (Claude Code's own prompts — and `dontAsk` when fenced, `AgentLaunch.plan`).
    public static func launchMode(asked: String?, workspaceBypass: Bool, isolation: ManagerIsolation, agent: String) -> String? {
        if asked == "bypass" { return "bypass" }
        return workspaceBypass && applies(isolation: isolation, agent: agent) ? "bypass" : nil
    }

    /// A No-fence Claude Code worker's stored argv at its restart (the daemon's relaunch, after `AgentLaunch.replannedArgv`):
    /// the workspace's setting as it is NOW. `asked` is the worker's record (`WorkspaceAgent.permissionMode`): `bypass` — its
    /// own: unchanged; `standard` — it follows the workspace: the flag added when on, removed when off; nil — a worker added
    /// before the setting: the flag only ever added (an older own `--permissions bypass` is not told apart, so never removed).
    /// Any other argv (not Claude Code, not one Dozable made — no `--allowedTools`) is returned unchanged.
    public static func relaunchArgv(_ argv: [String], asked: String?, workspaceBypass: Bool) -> [String] {
        guard asked != "bypass", MacPlace.isClaude(argv), let p = MacPlace.programIndex(argv), let a = argv.lastIndex(of: "--allowedTools"), a > p else {
            return argv
        }
        let has = MacPlace.bypassesPermissions(argv)
        if workspaceBypass, !has {
            // Where `AgentLaunch.plan` puts it: before the allow-list (which takes every word after it). An explicit other mode
            // (none Dozable gives a No-fence worker) is replaced, never left beside it.
            var out = removingMode(argv)
            let at = out.lastIndex(of: "--allowedTools") ?? out.count
            out.insert(contentsOf: flag, at: at)
            return out
        }
        if !workspaceBypass, has, asked == "standard" { return removingMode(argv) }
        return argv
    }

    /// `argv` without its `--permission-mode M` / `--permission-mode=M` (the program's own words only, never the prompt's).
    static func removingMode(_ argv: [String]) -> [String] {
        guard let p = MacPlace.programIndex(argv) else { return argv }
        var out = Array(argv[...p])
        var i = p + 1
        while i < argv.count {
            if argv[i] == "--permission-mode", i + 1 < argv.count { i += 2; continue }
            if argv[i].hasPrefix("--permission-mode=") { i += 1; continue }
            out.append(argv[i]); i += 1
        }
        return out
    }

    /// The edit's one line on how a change takes effect (and what it is).
    public static func effectNote(workspace w: String, on: Bool, changed: Bool) -> String {
        guard changed else {
            return on ? "\(w)'s No-fence Claude Code workers already start with their permissions bypassed"
                : "\(w)'s No-fence Claude Code workers already ask for permission (their permissions are not bypassed)"
        }
        return on
            ? "from its next start, each No-fence Claude Code worker of \(w) runs with its permissions bypassed (Claude Code's own --permission-mode bypassPermissions in its command, marked wherever it shows) — not its manager, not a Fenced or Sandbox worker; none running is changed now: a worker you add, \(CommandName.current) workspace start or wake, or a restart starts it so"
            : "from its next start, each No-fence Claude Code worker of \(w) asks for permission again (one added with --permissions bypass keeps its own); none running is changed now: a worker you add, \(CommandName.current) workspace start or wake, or a restart starts it so"
    }

    /// Claude Code's one question about bypass mode: Dozable never answers it by itself for a No-fence agent (that would mean
    /// writing into your own Claude settings) — you do, or an allowed caller with `doz worker answer`.
    public static func questionNote(workspace w: String) -> String {
        "Claude Code may ask once to accept bypass mode: answer it in the agent, or with \(CommandName.current) worker answer \(w) NAME bypass"
    }
}
