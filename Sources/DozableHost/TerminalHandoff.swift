import Darwin
import DozableKit
import Foundation

/// 861 — the terminal handoff: what an app that hosts a terminal (an editor's or an IDE's, say) hands to a program `doz hold`
/// holds OUTSIDE that terminal, so the program can still reach the app. The convention is neutral — Dozable names no app:
///
/// - The terminal carries `AGENT_HOST_HANDOFF`, an executable the CLI runs argv-only (stdin /dev/null, 5 s, 64 KiB):
///   `prepare --session S --program P [--folder DIR] [-- ARGS]` (before the start), `connect --session S --pid N` (after
///   the start, at each attach from such a terminal), `release --pid N`. Each prints ONE JSON object, this type.
/// - The held program gets `env`, `path` in front of its PATH, the `prompt` in its ONE `--append-system-prompt` (Claude
///   Code — with `promptInjectedVariable=1` set only when it was injected), `argv` (at most `--model V`, and only when its
///   own argv has none), and `AGENT_HOST_HANDOFF_FILE`: a file the daemon keeps current (each attach from a terminal
///   that hands off rewrites it), so the program finds the terminal it was last attached from.
///
/// Every value is CHECKED (`validated`) — names, sizes, paths, the argv's shape. Unfenced sessions only: a fenced session
/// never gets a handoff (it could not reach the app's socket, and its fence is not to be widened by a terminal). The record
/// keeps the NAMES only (`MacHandoffRef`), never a value; the file holds the values (0600, in the store's 0700 folder).
public struct TerminalHandoff: Codable, Equatable, Sendable {
    public var v: Int
    /// Who handed it over, in words ("Some App · workspace \"my-app\"").
    public var label: String
    public var env: [String: String]
    public var path: [String]
    public var prompt: String?
    public var promptInjectedVariable: String?
    public var argv: [String]
    /// The app registered the program (connect), or not yet (prepare).
    public var connected: Bool?
    public var session: String?

    public init(v: Int = 1, label: String, env: [String: String] = [:], path: [String] = [], prompt: String? = nil,
                promptInjectedVariable: String? = nil, argv: [String] = [], connected: Bool? = nil, session: String? = nil) {
        self.v = v; self.label = label; self.env = env; self.path = path; self.prompt = prompt
        self.promptInjectedVariable = promptInjectedVariable; self.argv = argv; self.connected = connected; self.session = session
    }

    enum CodingKeys: String, CodingKey { case v, label, env, path, prompt, promptInjectedVariable, argv, connected, session }

    /// Lenient on what is missing (an app may leave out what it has nothing for), strict on types.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        v = try c.decode(Int.self, forKey: .v)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? "the terminal's app"
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? [:]
        path = try c.decodeIfPresent([String].self, forKey: .path) ?? []
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        promptInjectedVariable = try c.decodeIfPresent(String.self, forKey: .promptInjectedVariable)
        argv = try c.decodeIfPresent([String].self, forKey: .argv) ?? []
        connected = try c.decodeIfPresent(Bool.self, forKey: .connected)
        session = try c.decodeIfPresent(String.self, forKey: .session)
    }

    // MARK: limits

    public static let version = 1
    public static let maximumVariables = 32
    public static let maximumEnvironmentBytes = 16 * 1024
    public static let maximumPrompt = 32 * 1024
    public static let maximumLabel = 200
    public static let maximumPathEntries = 8
    /// The program's output, at most.
    public static let maximumOutput = 64 * 1024

    /// Variables a terminal may never set in a held program: what the session's own environment is built from, Dozable's
    /// and the convention's own, the loaders', interpreters', shells', git's and the tools' start-up hooks (each runs code
    /// or chooses what runs), and Claude Code's markers. NOT a security boundary: the handoff program is already the
    /// person's own code — this list keeps a careless app from breaking or redirecting the session.
    public static func refusal(name k: String) -> String? {
        guard isName(k) else { return "\(k.isEmpty ? "an empty name" : k) is not a variable name" }
        if let why = MacSessionsEnvironment.refusal(k) { return why }
        let exact: Set<String> = ["PATH", "HOME", "SHELL", "USER", "LOGNAME", "TMPDIR", "LANG", "TERM", "COLORTERM", "SSH_AUTH_SOCK",
                                  // shells
                                  "BASH_ENV", "ENV", "ZDOTDIR", "IFS", "PS4", "PROMPT_COMMAND", "SHELLOPTS", "BASHOPTS", "CDPATH", "FPATH",
                                  // interpreters
                                  "NODE_OPTIONS", "NODE_PATH", "PYTHONSTARTUP", "PYTHONPATH", "PYTHONHOME", "PERL5OPT", "PERL5LIB", "PERLLIB",
                                  "RUBYOPT", "RUBYLIB", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "JDK_JAVA_OPTIONS",
                                  // git, ssh, sudo, pagers, editors, compilers
                                  "GIT_SSH", "GIT_SSH_COMMAND", "GIT_ASKPASS", "GIT_EXEC_PATH", "GIT_EDITOR", "GIT_PAGER", "GIT_EXTERNAL_DIFF",
                                  "SSH_ASKPASS", "SUDO_ASKPASS", "PAGER", "MANPAGER", "LESSOPEN", "LESSCLOSE", "EDITOR", "VISUAL", "BROWSER",
                                  "RUSTC_WRAPPER", "RUSTC", "CC", "CXX", "LD", "CPP"]
        let prefixes = ["DOZ_", "AGENT_HOST_", "XDG_", "LC_", "DYLD_", "LD_", "DECKHOLD_", "ANTHROPIC_", "CLAUDE_", "HTTP_PROXY", "HTTPS_PROXY",
                        "ALL_PROXY", "NO_PROXY", "GIT_CONFIG", "GEM_", "BUNDLE_"]
        if exact.contains(k) || prefixes.contains(where: { k.hasPrefix($0) }) {
            return "\(k) is not something a terminal may set in a held program"
        }
        return nil
    }

    /// Why `p` may not go in front of a held program's PATH: it must be a folder that is there (not a link), yours or the
    /// system's (root), and writable by no one else — a folder others can write would let them choose what runs.
    public static func folderRefusal(_ p: String) -> String? {
        var st = stat()
        guard lstat(p, &st) == 0 else { return "not there" }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return (st.st_mode & S_IFMT) == S_IFLNK ? "a link" : "not a folder" }
        guard st.st_uid == getuid() || st.st_uid == 0 else { return "neither yours nor the system's" }
        guard (st.st_mode & 0o022) == 0 else { return "others may write in it" }
        return nil
    }

    /// `^[A-Z][A-Z0-9_]{0,63}$`.
    public static func isName(_ k: String) -> Bool {
        guard let f = k.utf8.first, (65...90).contains(f), k.utf8.count <= 64 else { return false }
        return k.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) || $0 == 95 }
    }

    public static func hasControl(_ s: String, allowNewlines: Bool = false) -> Bool {
        s.unicodeScalars.contains { c in
            if allowNewlines, c == "\n" || c == "\t" { return false }
            return c.value < 0x20 || c.value == 0x7F || (0x80...0x9F).contains(c.value)
        }
    }

    /// The model a handoff's argv may name: `--model V`, V short and plain.
    static func isModel(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 64 && !s.hasPrefix("-")
            && s.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || ".-_:[]".unicodeScalars.contains($0) }
    }

    /// This handoff, checked — or why it is refused (nothing of it is used then).
    public func validated() throws -> TerminalHandoff {
        func no(_ why: String) -> HostError { HostError(.invalid, "the terminal's handoff is refused: \(why)") }
        guard v == Self.version else { throw no("version \(v), not \(Self.version)") }
        guard !label.isEmpty, label.count <= Self.maximumLabel, !Self.hasControl(label) else { throw no("its label") }
        guard env.count <= Self.maximumVariables else { throw no("more than \(Self.maximumVariables) variables") }
        var bytes = 0
        for (k, value) in env {
            if let why = Self.refusal(name: k) { throw no(why) }
            guard !value.utf8.contains(0), value.utf8.count <= 4096, !Self.hasControl(value) else { throw no("the value of \(k)") }
            bytes += k.utf8.count + value.utf8.count
        }
        guard bytes <= Self.maximumEnvironmentBytes else { throw no("its variables are larger than \(Self.maximumEnvironmentBytes) bytes") }
        guard path.count <= Self.maximumPathEntries else { throw no("more than \(Self.maximumPathEntries) PATH entries") }
        for p in path {
            guard p.hasPrefix("/"), !p.contains(":"), p.utf8.count <= 1024, !Self.hasControl(p),
                  !p.split(separator: "/").contains("..") else { throw no("PATH entry \(p) — an absolute folder") }
            if let why = Self.folderRefusal(p) { throw no("PATH entry \(p): \(why)") }
        }
        if let p = prompt {
            guard p.utf8.count <= Self.maximumPrompt, !p.utf8.contains(0), !Self.hasControl(p, allowNewlines: true) else { throw no("its prompt") }
        }
        if let n = promptInjectedVariable {
            if let why = Self.refusal(name: n) { throw no(why) }
        }
        switch argv.count {
        case 0: break
        case 2 where argv[0] == "--model" && Self.isModel(argv[1]): break
        default: throw no("its arguments — only --model NAME is taken")
        }
        if let s = session { try MacPlace.validateSessionName(s) }
        return self
    }

    /// Parse the program's output (one JSON object) and check it.
    public static func parse(_ data: Data) throws -> TerminalHandoff {
        guard data.count <= maximumOutput else { throw HostError(.invalid, "the terminal's handoff is larger than \(maximumOutput) bytes") }
        let h: TerminalHandoff
        do { h = try JSONDecoder().decode(TerminalHandoff.self, from: data) } catch {
            throw HostError(.invalid, "the terminal's handoff is not the JSON object the convention says")
        }
        return try h.validated()
    }

    /// The names it sets — what a record keeps (never a value).
    public var names: [String] { env.keys.sorted() }

    // MARK: applying it

    /// The variables the held program gets from it: `env`, the file, and — only when the prompt went in — the injected mark.
    public func environment(file: String?, injected: Bool) -> [String: String] {
        var e = env
        if let file { e[Self.fileVariable] = file }
        if injected, let n = promptInjectedVariable { e[n] = "1" }
        return e
    }

    /// `path` in front of `base` (an entry `base` has already is moved to the front, never listed twice).
    public func prependPath(_ base: String) -> String {
        guard !path.isEmpty else { return base }
        let rest = base.split(separator: ":").map(String.init).filter { !path.contains($0) }
        return (path + rest).joined(separator: ":")
    }

    /// `argv` (the program's) with the handoff's `--model V`: Claude Code only, and only when its own argv names none.
    public func addModel(_ argv: [String]) -> [String] {
        guard self.argv.count == 2, MacPlace.isClaude(argv) else { return argv }
        return MacPlace.onProgram(argv) { a in
            let rest = a.dropFirst()
            if rest.contains(where: { $0 == "--model" || $0.hasPrefix("--model=") }) { return a }
            if let first = rest.first, MacAgentPrompt.subcommands.contains(first) { return a }
            return [a[0]] + self.argv + rest
        }
    }

    /// The variable naming the file in a held program.
    public static let fileVariable = "AGENT_HOST_HANDOFF_FILE"
    /// The variable naming the executable in a terminal.
    public static let programVariable = "AGENT_HOST_HANDOFF"
}

/// 861 — what a session's record keeps of its handoff: who, which names, when (never a value).
public struct MacHandoffRef: Codable, Equatable, Sendable {
    public var label: String
    public var names: [String]
    public var at: Date
    public init(label: String, names: [String], at: Date) { self.label = label; self.names = names; self.at = at }
    public init(_ h: TerminalHandoff, at: Date = Date()) { self.init(label: h.label, names: h.names, at: at) }
}

/// 861 — the per-session handoff file: `<store>/mac-sessions/handoff/<session>.json`, 0600 in a 0700 folder, written
/// atomically (a held program reading it never sees half a file). It holds the CHECKED handoff, the prompt included (a
/// restart by the keeper applies it again).
public enum TerminalHandoffFile {
    public static func folder(_ sessionsFolder: URL) -> String { sessionsFolder.appendingPathComponent("handoff").path }
    public static func path(_ sessionsFolder: URL, session: String) -> String { folder(sessionsFolder) + "/\(session).json" }

    public static func write(_ h: TerminalHandoff, sessionsFolder: URL, session: String) throws {
        try MacPlace.validateSessionName(session)
        let dir = folder(sessionsFolder)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir, 0o700)
        // The store's own folder (trusted — a store under /tmp is under a link) resolved; the file is written by the fence's
        // rules from there (no link followed, by descriptor, temp and rename).
        guard let real = realpath(dir, nil) else { throw HostError(.failed, "the handoff folder is not there") }
        defer { free(real) }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try MacFenceHostFS.writeAtomically(try enc.encode(h), dir: String(cString: real), name: "\(session).json", mode: 0o600)
    }

    /// The file's handoff, checked again (nil: none, or not one).
    public static func read(sessionsFolder: URL, session: String) -> TerminalHandoff? {
        let p = path(sessionsFolder, session: session)
        var st = stat()
        guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_size <= TerminalHandoff.maximumOutput,
              let d = FileManager.default.contents(atPath: p) else { return nil }
        return try? TerminalHandoff.parse(d)
    }

    public static func remove(sessionsFolder: URL, session: String) {
        unlink(path(sessionsFolder, session: session))
    }
}
