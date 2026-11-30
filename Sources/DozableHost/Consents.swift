import CryptoKit
import DozableKit
import Darwin
import Foundation

/// 790b — standing consent: a kept agent with No fence whose own command bypasses its permissions starts WITHOUT you there
/// (the login start, the keeper's restart after a lost login) only with your one-time, revocable consent. Everywhere else
/// such an agent is confirmed by the person who starts it, every time.
///
///   · `<store>/consents.json` (version 1, 0600, written atomically, read in-process; fields only ever added);
///   · given ONLY at a terminal on this Mac (`doz sessions consent @mac S --start-at-login`, `doz bot consent W/NAME
///     --start-at-login`: the CLI refuses no terminal or ssh, and asks for the name typed) or in this Mac's own browser
///     (`agent-consent`, 403 `mac-only` elsewhere) — never from an environment value, a space file or another computer;
///   · it covers only the keeper's and the login item's starts; a person's `up` or `start` still confirms;
///   · it is for a NORMALISED command (790.03 #4): the program, its permission mode, its model, its folder, its fence — never
///     the session id, `--resume` or a display name (`--name`, `--remote-control NAME`), which a resumed Claude changes. Any
///     change to those five voids it;
///   · revoked by `… consent revoke` or the switch, and listed (`… consent ls`, the agent's page).
public enum StartConsent {
    public static let kind = "start-at-login"

    /// The parts of a command a consent is for.
    public struct Command: Codable, Equatable, Sendable {
        public var program: String
        public var permissionMode: String?
        public var model: String?
        public var folder: String
        /// `fenced` | `no-fence`.
        public var fence: String
        public init(program: String, permissionMode: String?, model: String?, folder: String, fence: String) {
            self.program = program; self.permissionMode = permissionMode; self.model = model; self.folder = folder; self.fence = fence
        }

        /// Its hash (the five parts, in order, each named).
        public var sha256: String {
            let text = ["program=" + program, "permission-mode=" + (permissionMode ?? ""), "model=" + (model ?? ""),
                        "folder=" + folder, "fence=" + fence].joined(separator: "\n")
            return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }

        /// In words: "claude · permission mode bypassPermissions · model opus · in ~/x · No fence".
        public var words: String {
            var p = [(program as NSString).lastPathComponent]
            if let m = permissionMode { p.append("permission mode " + m) }
            if let m = model { p.append("model " + m) }
            p.append("in " + DisplayPath.tilde(folder))
            p.append(fence == "fenced" ? "Fenced" : "No fence")
            return p.joined(separator: " · ")
        }
    }

    /// The normalised command of `argv` run in `workdir`, fenced or not (pure — `ConsentTests`).
    /// `mode`: its EFFECTIVE permission mode when its command names none (F6: its settings, its screen).
    public static func normalise(argv: [String], workdir: String, fenced: Bool, mode effective: String?) -> Command {
        var c = normalise(argv: argv, workdir: workdir, fenced: fenced)
        if c.permissionMode == nil { c.permissionMode = effective }
        return c
    }

    public static func normalise(argv: [String], workdir: String, fenced: Bool) -> Command {
        let i = MacPlace.programIndex(argv) ?? 0
        let prog = argv.indices.contains(i) ? argv[i] : (argv.first ?? "")
        let rest = Array(argv.dropFirst(i + 1))
        var mode: String?
        var model: String?
        var k = 0
        while k < rest.count {
            let a = rest[k]
            let next = k + 1 < rest.count ? rest[k + 1] : nil
            if a == "--dangerously-skip-permissions" || a == "--dangerously-bypass-approvals-and-sandbox" { mode = "bypassPermissions" }
            else if a == "--permission-mode", let n = next { mode = n; k += 1 }
            else if a.hasPrefix("--permission-mode=") { mode = String(a.dropFirst("--permission-mode=".count)) }
            else if a == "--model", let n = next { model = n; k += 1 }
            else if a.hasPrefix("--model=") { model = String(a.dropFirst("--model=".count)) }
            k += 1
        }
        let folder = URL(fileURLWithPath: workdir).resolvingSymlinksInPath().standardizedFileURL.path
        return Command(program: (prog as NSString).lastPathComponent, permissionMode: mode, model: model, folder: folder,
                       fence: fenced ? "fenced" : "no-fence")
    }

    /// Whether an automatic start of this command needs a consent: No fence, and its own command bypasses its permissions.
    public static func needed(argv: [String], fenced: Bool) -> Bool { !fenced && MacPlace.bypassesPermissions(argv) }

    /// One consent.
    public struct Record: Codable, Equatable, Sendable {
        /// `@mac/S` (a loose agent) or `W/NAME` (a workspace's agent).
        public var subject: String
        public var kind: String
        public var commandSHA256: String
        public var command: Command
        public var fence: String
        public var bypass: Bool
        public var at: Date
        /// `terminal` | `browser` (this Mac's).
        public var by: String
    }

    public struct File: Codable, Equatable, Sendable {
        public var version = 1
        public var consents: [Record] = []
        public init() {}
    }

    public enum Check: Equatable, Sendable {
        case notNeeded
        case valid(Record)
        case missing
        /// There is one, for another command: what changed.
        case voided(String)
    }

    /// Whether `subject`'s automatic start of `command` is consented (pure).
    public static func check(_ file: File, subject: String, command: Command, needed: Bool) -> Check {
        guard needed else { return .notNeeded }
        guard let r = file.consents.last(where: { $0.subject == subject && $0.kind == kind }) else { return .missing }
        if r.commandSHA256 == command.sha256 { return .valid(r) }
        var what: [String] = []
        if r.command.program != command.program { what.append("its program") }
        if r.command.permissionMode != command.permissionMode { what.append("its permission mode") }
        if r.command.model != command.model { what.append("its model") }
        if r.command.folder != command.folder { what.append("its folder") }
        if r.command.fence != command.fence { what.append("its fence") }
        return .voided("its command changed since you gave it (\(what.isEmpty ? "its command" : what.joined(separator: ", ")))")
    }

    // MARK: the file

    public static func url(_ store: DozableStore) -> URL { store.root.appendingPathComponent("consents.json") }

    /// The file (empty when none, or not readable). Never from the environment.
    public static func read(_ store: DozableStore) -> File {
        guard let d = try? Data(contentsOf: url(store)), let f = try? HostWire.decoder.decode(File.self, from: d) else { return File() }
        return f
    }

    static func write(_ store: DozableStore, _ f: File) throws {
        let d = try HostWire.encoder.encode(f)
        try SavedScreens.writePrivate(d, to: url(store))
    }

    /// Give (or give again) `subject`'s consent for `command`.
    @discardableResult
    public static func give(_ store: DozableStore, subject: String, command: Command, by: String, now: Date = Date()) throws -> Record {
        var f = read(store)
        f.consents.removeAll { $0.subject == subject && $0.kind == kind }
        let r = Record(subject: subject, kind: kind, commandSHA256: command.sha256, command: command, fence: command.fence,
                       bypass: command.permissionMode == "bypassPermissions", at: now, by: by)
        f.consents.append(r)
        try write(store, f)
        return r
    }

    /// Take `subject`'s consent away (whether there was one).
    @discardableResult
    public static func revoke(_ store: DozableStore, subject: String) throws -> Bool {
        var f = read(store)
        let n = f.consents.count
        f.consents.removeAll { $0.subject == subject }
        guard f.consents.count != n else { return false }
        try write(store, f)
        return true
    }

    /// The subject of a loose agent on this Mac, and of a workspace's agent.
    public static func subject(session s: String) -> String { MacPlace.name + "/" + s }
    public static func subject(workspace w: String, agent a: String) -> String { w + "/" + a }

    /// The command that gives `subject` its consent, by the name this Dozable is run by.
    public static func agreeCommand(_ subject: String, command: String) -> String {
        subject.hasPrefix(MacPlace.name + "/")
            ? "\(command) sessions consent @mac \(subject.dropFirst(MacPlace.name.count + 1)) --start-at-login"
            : "\(command) agent consent \(subject) --start-at-login"
    }

    /// 790a-fix: why the KEEPER may not restart this agent by itself (nil: it may) — No fence, its command bypasses its
    /// permissions, and no valid consent (pure — `ConsentTests`). It comes back only once you consent.
    /// `effective`: its effective mode (F6 — its command, its settings, its screen); nil: its command alone.
    public static func keeperRefusal(_ file: File, subject: String, argv: [String], workdir: String, fenced: Bool, command: String,
                                     effective: ClaudePermissionMode.Effective? = nil) -> String? {
        let bypass = effective?.bypass ?? MacPlace.bypassesPermissions(argv)
        guard !fenced, bypass else { return nil }
        let cmd = normalise(argv: argv, workdir: workdir, fenced: fenced, mode: effective?.mode)
        switch check(file, subject: subject, command: cmd, needed: true) {
        case .valid, .notNeeded: return nil
        case .missing: return "stopped: restarting it needs your consent (\(agreeCommand(subject, command: command)))"
        case .voided(let w): return "stopped: restarting it needs your consent again — \(w) (\(agreeCommand(subject, command: command)))"
        }
    }

    /// What the person is told before agreeing (one plain line — 784: no warning tick).
    public static func question(_ name: String, _ c: Command) -> String {
        "\(name) will start by itself when you log in and after a lost login, with No fence, as you, with its permissions bypassed: \(c.words)."
    }
}

/// `consent-give` / `consent-revoke` / `consent-ls`'s answer.
public struct ConsentAnswer: Codable, Equatable, Sendable {
    public var subject: String?
    public var given: Bool?
    public var revoked: Bool?
    public var consent: StartConsent.Record?
    public var consents: [StartConsent.Record]?
    public var notice: String?
    /// give with `preview`: the command it would be for, its hash, and whether one is needed at all (nothing written).
    public var command: StartConsent.Command?
    public var commandSHA256: String?
    public var needed: Bool?
    /// What says its permissions are bypassed ("bypass: from its settings").
    public var bypassFrom: String?
    public init(subject: String? = nil, given: Bool? = nil, revoked: Bool? = nil, consent: StartConsent.Record? = nil,
                consents: [StartConsent.Record]? = nil, notice: String? = nil) {
        self.subject = subject; self.given = given; self.revoked = revoked; self.consent = consent; self.consents = consents; self.notice = notice
    }
}

/// What `consent-*` carries.
public struct ConsentRequest: Codable, Equatable, Sendable {
    /// A loose agent's session on this Mac, or a workspace and its agent's name.
    public var session: String?
    public var workspace: String?
    public var agent: String?
    /// Where it was given: `terminal` (the CLI checked it is one, on this Mac) or `browser` (this Mac's own).
    public var from: String?
    /// give: the command's hash the person was shown (changed since → refused, nothing given).
    public var ifCommand: String?
    /// give: only say what it would be for (nothing written).
    public var preview: Bool?
    public init(session: String? = nil, workspace: String? = nil, agent: String? = nil, from: String? = nil, ifCommand: String? = nil,
                preview: Bool? = nil) {
        self.session = session; self.workspace = workspace; self.agent = agent; self.from = from; self.ifCommand = ifCommand
        self.preview = preview
    }
}
