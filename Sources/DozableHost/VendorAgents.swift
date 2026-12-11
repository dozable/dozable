import DozableKit
import Foundation

// 853 (owner, 11 Dec: "handled as a generic feature with setting and implemented adapter-style for the specific vendor") —
// the agent programs Dozable knows on this Mac, ONE adapter per vendor behind ONE protocol. Every generic capability of a
// held agent asks the adapter of the program its argv runs (`VendorAgents.adapter(argv:)`): what `doz hold NAME` runs,
// the environment it gets, continuing its conversation at a restart, learning that conversation's id, `restart
// --conversation ID`, pre-trusting its folder (`agent.pre_trust`, one setting for every vendor), answering the question
// its screen shows, whether its status escapes reach a viewer, its capability rows and its guide. A program with no
// adapter is held exactly as it is: nothing added, nothing answered.
//
// Claude Code's adapter delegates to the functions that were Claude's before 853 (`MacPlace.restartArgv`,
// `ClaudeFolderTrust`, `ClaudeAnswer`) — they stay its implementation, so its behaviour is unchanged byte for byte.
// docs/engineering/sessions.md, "Vendor adapters".

/// What a restart knows (the record's, the daemon's): Claude's checks are closures, asked only by Claude's adapter.
public struct VendorRestartContext {
    public var fresh: Bool
    /// The conversation to resume: chosen (`--conversation ID`), held now, or the record's learnt one.
    public var knownID: String?
    public var transcriptExists: (String) -> Bool
    public var hasConversation: () -> Bool
    /// Another RUNNING session of the same adapter works in the same folder (a per-folder continue could open its conversation).
    public var folderShared: Bool

    public init(fresh: Bool, knownID: String? = nil, transcriptExists: @escaping (String) -> Bool = { _ in false },
                hasConversation: @escaping () -> Bool = { false }, folderShared: Bool = false) {
        self.fresh = fresh
        self.knownID = knownID
        self.transcriptExists = transcriptExists
        self.hasConversation = hasConversation
        self.folderShared = folderShared
    }
}

/// A restart's argv, how it resumes, and a line for the person when there is one.
public struct VendorRestartPlan: Equatable, Sendable {
    public var argv: [String]
    public var how: MacPlace.RestartResume
    public var note: String?
    public init(argv: [String], how: MacPlace.RestartResume, note: String? = nil) { self.argv = argv; self.how = how; self.note = note }
}

/// How a vendor pre-trusts a folder (the generic part — the setting, who may, the note, Done for you — is HostCore's).
public enum VendorPreTrust: Equatable, Sendable {
    /// Nothing to do for this program, mode or argv.
    case notNeeded
    /// The LAUNCHED argv carries the trust (the record keeps the person's own); nothing is written anywhere.
    case argv([String])
    /// Trusted by writing the vendor's own file (Claude's `~/.claude.json` key) — `ClaudeFolderTrust`.
    case file
    /// It can't be pre-trusted as it is: why (the program then asks).
    case skipped(String)
}

public protocol VendorAgent: Sendable {
    /// The recipe's id (`AgentKind`'s raw value): `claude-code`, `codex`, `antigravity`.
    var id: String { get }
    /// The word `doz agent new --from VENDOR:ID` takes.
    var vendor: String { get }
    /// For people: Claude Code, Codex, Antigravity.
    var title: String { get }
    /// The short name a sentence uses ("trusted ~/x for Claude").
    var shortName: String { get }
    /// The executables (last path part) that are this vendor's program.
    var programs: [String] { get }
    /// What `doz hold NAME` knows it by — the first is the one listed.
    var holdNames: [String] { get }
    /// What `doz hold NAME` runs (words after `--` are appended).
    var defaultArgv: [String] { get }
    /// Variables set for its program; a person's `-e` (and a moved conversation's own) wins.
    var environment: [String: String] { get }
    /// Dozable learns the conversation it holds (Claude's `<sessions>/<pid>.json`).
    var learnsConversationID: Bool { get }
    /// A conversation can be continued by its exact id (`--from VENDOR:ID`).
    var resumesByExactID: Bool { get }
    /// What `doz sessions answer` takes for it (empty: none).
    var answers: [String] { get }
    /// `doz sessions restart … --conversation ID` is taken for it (Claude Code's is its own path).
    var resumesChosen: Bool { get }
    /// A restart continues the FOLDER's newest conversation (agy `-c`) — so two sessions of it in one folder are a hazard.
    var continuesByFolder: Bool { get }
    /// The argv a restart opens: its conversation continued unless `fresh` (pure).
    func restartArgv(_ argv: [String], _ c: VendorRestartContext) -> VendorRestartPlan
    /// The person's `doz sessions restart … --conversation ID` (and `--folder`), checked: the id as it is used. Throws why not.
    func checkChosenConversation(_ given: String, folder: String?, session s: String) throws -> String
    /// How the folder is pre-trusted for `argv` (`fenced`: the session's mode).
    func preTrust(argv: [String], folder: String, fenced: Bool) -> VendorPreTrust
    /// The argv to LAUNCH when the vendor's own launch setting is on (`agent.agy_full_screen`); the record keeps the person's.
    func launchArgv(_ argv: [String]) -> [String]
    /// The question its screen (and status) shows now, in words (nil: none it answers).
    func showing(screen: String, status: SessionStatus?) -> String?
    /// The keys that give `answer` to the question showing (each typed in turn), or why not — never another question's.
    func answerKeys(_ answer: String, screen: String, status: SessionStatus?) throws -> [Data]
    /// Rows of "What this session can do" only this vendor has.
    func capabilityRows(fenced: Bool) -> [MacCapability]
    /// `doz guide NAME` when no sandbox is called that.
    var guide: String { get }
    /// 859: its program-status text (OSC 7501 `msg` while working, and `title`) is its MODEL's words — private: dropped
    /// where the daemon makes its record (`SessionStatus.init`), so it is never shown, kept in a projection or logged.
    var statusTextPrivate: Bool { get }
    /// What a restart did, said after "session S on this Mac restarted".
    func restartWords(_ how: MacPlace.RestartResume) -> String
}

extension VendorAgent {
    public var environment: [String: String] { [:] }
    public var learnsConversationID: Bool { false }
    public var resumesByExactID: Bool { false }
    public var answers: [String] { [] }
    public var resumesChosen: Bool { false }
    public var continuesByFolder: Bool { false }
    public var statusTextPrivate: Bool { false }
    public func restartArgv(_ argv: [String], _ c: VendorRestartContext) -> VendorRestartPlan { VendorRestartPlan(argv: argv, how: .none) }
    public func checkChosenConversation(_ given: String, folder: String?, session s: String) throws -> String {
        throw HostError(.invalid, "\(s) does not run Claude Code: --conversation is a Claude conversation's id")
    }
    public func preTrust(argv: [String], folder: String, fenced: Bool) -> VendorPreTrust { .notNeeded }
    public func launchArgv(_ argv: [String]) -> [String] { argv }
    public func showing(screen: String, status: SessionStatus?) -> String? { nil }
    public func answerKeys(_ answer: String, screen: String, status: SessionStatus?) throws -> [Data] {
        throw HostError(.invalid, "\(title) is not answered this way — only Claude Code (trust, bypass, continue) and Antigravity (trust)")
    }
    public func capabilityRows(fenced: Bool) -> [MacCapability] { [] }
    public func restartWords(_ how: MacPlace.RestartResume) -> String { "" }
}

/// The registry: every adapter, and the lookups the call sites use.
public enum VendorAgents {
    public static let all: [any VendorAgent] = [ClaudeCodeAgent(), CodexAgent(), AntigravityAgent()]

    /// The adapter of the program `argv` runs (`MacPlace.program`: also after a leading `env NAME=VALUE …`), else nil.
    public static func adapter(argv: [String]) -> (any VendorAgent)? {
        guard let p = MacPlace.program(argv) else { return nil }
        let base = (p as NSString).lastPathComponent
        return all.first { $0.programs.contains(base) }
    }

    /// The adapter `doz hold NAME` names (any of its hold names, lower-cased).
    public static func adapter(holdName n: String) -> (any VendorAgent)? {
        let n = n.lowercased()
        return all.first { $0.holdNames.contains(n) }
    }

    /// The adapter of a `--from VENDOR` word.
    public static func adapter(vendor v: String) -> (any VendorAgent)? { all.first { $0.vendor == v.lowercased() } }

    /// The adapter of a recipe id (`MacCapabilityShape.vendor`).
    public static func adapter(id: String?) -> (any VendorAgent)? { id.flatMap { i in all.first { $0.id == i } } }

    /// A conversation id as the vendors here use one: an RFC 4122 UUID, lower-cased (nil: not one).
    public static func uuid(_ s: String?) -> String? { MacPlace.claudeSessionID(s) }

    /// Answers every adapter takes (the CLI's check before it asks the daemon).
    public static var answers: [String] {
        var out: [String] = []
        for a in all { for w in a.answers where !out.contains(w) { out.append(w) } }
        return out
    }
}

// MARK: Claude Code — the functions that were Claude's before 853, unchanged, behind the adapter.

public struct ClaudeCodeAgent: VendorAgent {
    public init() {}
    public var id: String { "claude-code" }
    public var vendor: String { "claude" }
    public var title: String { "Claude Code" }
    public var shortName: String { "Claude" }
    public var programs: [String] { ["claude"] }
    public var holdNames: [String] { ["claude"] }
    public var defaultArgv: [String] { ["claude"] }
    public var learnsConversationID: Bool { true }
    public var resumesByExactID: Bool { true }
    public var answers: [String] { ClaudeAnswer.answers }

    public func restartArgv(_ argv: [String], _ c: VendorRestartContext) -> VendorRestartPlan {
        let (out, how) = MacPlace.restartArgv(argv, fresh: c.fresh, knownID: c.knownID, transcriptExists: c.transcriptExists,
                                              hasConversation: c.hasConversation())
        // claude --continue with no conversation in the folder exits at once — and the session with it: it starts fresh.
        return VendorRestartPlan(argv: out, how: how, note: nil)
    }

    public func checkChosenConversation(_ given: String, folder: String?, session s: String) throws -> String {
        guard let id = MacPlace.claudeSessionID(given) else {
            throw HostError(.invalid, "\(given.prefix(40)) is not a conversation id (\(CommandName.current) sessions find-conversation @mac \(s) lists them)")
        }
        return id
    }

    /// No fence only (a fenced Claude has its own first-run file): the person's `~/.claude.json`, one key.
    public func preTrust(argv: [String], folder: String, fenced: Bool) -> VendorPreTrust { fenced ? .notNeeded : .file }

    public func showing(screen: String, status: SessionStatus?) -> String? { ClaudeAnswer.showing(ClaudeScreenSignals.read(screen)) }

    public func answerKeys(_ answer: String, screen: String, status: SessionStatus?) throws -> [Data] {
        try ClaudeAnswer.keys(answer, ClaudeScreenSignals.read(screen))
    }

    public var guide: String {
        """
        Claude Code on this Mac — Anthropic's coding agent, held by Dozable in a session of its own.

          doz hold claude            start it in this folder (or come back to it), and attach
          doz sessions wait @mac S --until idle
          doz sessions restart @mac S   it resumes its conversation
          doz sessions answer @mac S trust|bypass|continue

        In a sandbox: doz try claude-code.

        """
    }

    public func restartWords(_ how: MacPlace.RestartResume) -> String {
        switch how {
        case .resume(let id): return " — claude resumes its conversation \(id)"
        case .sessionID(let id): return " — claude opens its conversation \(id) again"
        case .continued: return " — claude continues the folder's newest conversation"
        case .none: return ""
        }
    }
}

// MARK: Codex — what it does today: held as it is, restarted as it was, never answered.

public struct CodexAgent: VendorAgent {
    public init() {}
    public var id: String { "codex" }
    public var vendor: String { "codex" }
    public var title: String { "Codex" }
    public var shortName: String { "Codex" }
    public var programs: [String] { ["codex"] }
    public var holdNames: [String] { ["codex"] }
    public var defaultArgv: [String] { ["codex"] }
    public var guide: String {
        """
        Codex on this Mac — OpenAI's coding agent, held by Dozable in a session of its own.

          doz hold codex             start it in this folder (or come back to it), and attach
          doz sessions restart @mac S   it starts again as it was (its conversation is not continued yet)

        In a sandbox: doz try codex.

        """
    }
}

// MARK: Antigravity (`agy`, Google's Antigravity CLI) — 853, probed on agy 1.5.28 (853.02, 854.04).

public struct AntigravityAgent: VendorAgent {
    public init() {}
    public var id: String { "antigravity" }
    public var vendor: String { "antigravity" }
    public var title: String { "Antigravity" }
    public var shortName: String { "Antigravity" }
    public var programs: [String] { ["agy"] }
    public var holdNames: [String] { ["agy", "antigravity", "google/antigravity"] }
    /// The owner's ruling (10 Dec): permissions bypassed (marked, by its own flag) and agy's own terminal sandbox off —
    /// it blocks the network, builds and `.git`; under the fence, the fence holds it.
    public var defaultArgv: [String] { ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false}"#] }
    /// agy reports OSC 7501 only to a terminal that answers its query; deckhold does, and this makes sure of it.
    public var environment: [String: String] { ["AGY_CLI_OSC7501": "on"] }
    public var answers: [String] { ["trust"] }
    public var resumesChosen: Bool { true }
    public var continuesByFolder: Bool { true }
    /// 859: agy's `working` msg is a title its model wrote, and its `done` msg the whole answer (859.02).
    public var statusTextPrivate: Bool { true }

    /// agy's flags that take a value — the value is never read as a flag.
    static let valueFlags: Set<String> = ["--settings", "--model", "--effort", "--mode", "--log-file", "-i"]
    /// The flags that choose a conversation.
    static let conversationFlags: Set<String> = ["--conversation", "-r", "--resume"]

    /// The argv a restart opens (pure; `VendorAgentsTests`): every conversation choice taken out (`-c`/`--continue`,
    /// `--conversation ID`, `-r ID`, `--resume ID`, `=` forms), then ONE put back where the first was (else after the
    /// flags): the chosen id → `--conversation ID`; else the argv's own `--conversation ID`; else `-c` — agy continues the
    /// newest conversation OF THE FOLDER it starts in (probed). Another running agy in the same folder: fresh, said (its
    /// newer conversation would be opened). Continuing drops a starting `-i PROMPT` (827: the conversation has it).
    public func restartArgv(_ argv: [String], _ c: VendorRestartContext) -> VendorRestartPlan {
        guard let p = MacPlace.programIndex(argv) else { return VendorRestartPlan(argv: argv, how: .none) }
        if p > 0 {
            let r = restartArgv(Array(argv[p...]), c)
            return VendorRestartPlan(argv: Array(argv[..<p]) + r.argv, how: r.how, note: r.note)
        }
        var kept: [String] = [argv[0]]
        var insertAt: Int?
        var own: String?
        var prompt: [Int] = []
        var i = 1
        func strip() { if insertAt == nil { insertAt = kept.count } }
        while i < argv.count {
            let a = argv[i]
            let next: String? = i + 1 < argv.count ? argv[i + 1] : nil
            if a == "--" { kept.append(contentsOf: argv[i...]); break }
            if a == "-c" || a == "--continue" { strip(); i += 1; continue }
            if Self.conversationFlags.contains(a) {
                strip()
                if let n = next, !n.hasPrefix("-") { own = own ?? VendorAgents.uuid(n); i += 2 } else { i += 1 }
                continue
            }
            if let pre = ["--conversation=", "--resume="].first(where: { a.hasPrefix($0) }) {
                strip(); own = own ?? VendorAgents.uuid(String(a.dropFirst(pre.count))); i += 1; continue
            }
            if a == "-i", let n = next { prompt += [kept.count, kept.count + 1]; kept += [a, n]; i += 2; continue }
            kept.append(a)
            if Self.valueFlags.contains(a), let n = next { kept.append(n); i += 2; continue }
            i += 1
        }
        if c.fresh { return VendorRestartPlan(argv: kept, how: .none) }
        let add: [String]
        let how: MacPlace.RestartResume
        var note: String?
        if let id = VendorAgents.uuid(c.knownID) ?? own {
            add = ["--conversation", id]; how = .resume(id)
        } else if c.folderShared {
            return VendorRestartPlan(argv: kept, how: .none,
                                     note: "another agy session works in this folder: agy -c could open its conversation — started fresh")
        } else {
            add = ["-c"]; how = .continued
        }
        for k in prompt.reversed() {
            kept.remove(at: k)
            if let at = insertAt, k < at { insertAt = at - 1 }
        }
        if !prompt.isEmpty { note = "its starting prompt (-i) is not sent again: the conversation has it" }
        let dash = kept.firstIndex(of: "--") ?? kept.count
        kept.insert(contentsOf: add, at: min(insertAt ?? dash, dash))
        return VendorRestartPlan(argv: kept, how: how, note: note)
    }

    public func checkChosenConversation(_ given: String, folder: String?, session s: String) throws -> String {
        if folder != nil { throw HostError(.invalid, "--folder is for Claude Code: agy records no folder for a conversation") }
        guard let id = VendorAgents.uuid(given) else {
            throw HostError(.invalid, "\(given.prefix(40)) is not an Antigravity conversation id (a UUID — agy conversations list shows them)")
        }
        return id
    }

    /// The folder in that session's `--settings` `trustedWorkspaces` (merged into the ONE `--settings` JSON — never a
    /// second flag, never the person's `~/.gemini` settings), fenced or not: nothing is written anywhere.
    public func preTrust(argv: [String], folder: String, fenced: Bool) -> VendorPreTrust {
        Self.trusting(argv, folder: folder)
    }

    /// `argv` with `folder` in its `--settings` JSON's `trustedWorkspaces` (pure).
    public static func trusting(_ argv: [String], folder: String) -> VendorPreTrust {
        mergingSettings(argv, create: ["trustedWorkspaces": [folder]]) { o in
            var list: [String] = []
            if let t = o["trustedWorkspaces"] {
                guard let l = t as? [String] else { return "its --settings' trustedWorkspaces is not a list of folders" }
                list = l
            }
            if !list.contains(folder) { list.append(folder); o["trustedWorkspaces"] = list }
            return nil
        }
    }

    /// The argv to launch with `"altScreenMode":"always"` in its ONE `--settings` JSON (`agent.agy_full_screen`; pure): agy's
    /// alternate screen with the mouse (probed on 1.5.28: any other value and agy does not start). A person's own
    /// `altScreenMode` is kept; a `--settings` that cannot be merged (a file, two) leaves the argv as it is.
    public func launchArgv(_ argv: [String]) -> [String] {
        if case .argv(let out) = Self.mergingSettings(argv, create: ["altScreenMode": "always"], { o in
            if o["altScreenMode"] == nil { o["altScreenMode"] = "always" }
            return nil
        }) { return out }
        return argv
    }

    /// The ONE merge of agy's `--settings` JSON (never a second flag): `edit` changes the object (returns why not, or nil);
    /// no `--settings` at all: one is put after the program, holding `create`.
    static func mergingSettings(_ argv: [String], create: [String: Any],
                                _ edit: (inout [String: Any]) -> String?) -> VendorPreTrust {
        guard let p = MacPlace.programIndex(argv) else { return .skipped("its command is not one Dozable reads") }
        var at: [(index: Int, inline: Bool)] = []
        var i = p + 1
        while i < argv.count {
            let a = argv[i]
            if a == "--" { break }
            if a == "--settings" { if i + 1 < argv.count { at.append((i + 1, false)) }; i += 2; continue }
            if a.hasPrefix("--settings=") { at.append((i, true)); i += 1; continue }
            i += valueFlags.contains(a) || conversationFlags.contains(a) ? 2 : 1
        }
        guard at.count <= 1 else { return .skipped("its command gives --settings more than once") }
        func json(_ o: [String: Any]) -> String? {
            (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]))
                .map { String(decoding: $0, as: UTF8.self) }
        }
        guard let place = at.first else {
            guard let s = json(create) else { return .skipped("its settings could not be written") }
            var out = argv
            out.insert(contentsOf: ["--settings", s], at: p + 1)
            return .argv(out)
        }
        let raw = place.inline ? String(argv[place.index].dropFirst("--settings=".count)) : argv[place.index]
        guard let d = raw.data(using: .utf8), var o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            return .skipped("its --settings is not inline JSON (a file?) — agy asks about the folder")
        }
        let before = o as NSDictionary
        if let why = edit(&o) { return .skipped(why) }
        if (o as NSDictionary).isEqual(before) { return .argv(argv) }
        guard let s = json(o) else { return .skipped("its settings could not be written") }
        var out = argv
        out[place.index] = place.inline ? "--settings=" + s : s
        return .argv(out)
    }

    /// agy's own status says it waits for "Trust this folder?" (OSC 7501 `blocked:kind=permission`).
    static func asksTrust(_ status: SessionStatus?) -> Bool {
        guard let s = status, s.state == .blocked, s.kind == .permission else { return false }
        return (s.message ?? "").lowercased().contains("trust this folder")
    }

    public func showing(screen: String, status: SessionStatus?) -> String? {
        Self.asksTrust(status) && screen.lowercased().contains("trust this folder") ? "Antigravity asks whether to trust the folder" : nil
    }

    /// Only `trust`, only when its status AND its screen both ask it; Enter takes the prompt's default (trust).
    public func answerKeys(_ answer: String, screen: String, status: SessionStatus?) throws -> [Data] {
        guard answer == "trust" else {
            throw HostError(.invalid, "\(answer.prefix(40)): Antigravity is answered only with trust (its folder)")
        }
        guard showing(screen: screen, status: status) != nil else {
            throw HostError(.invalid, "its screen does not ask that — no question of Antigravity's is on its screen — nothing typed")
        }
        return [Data("\r".utf8)]
    }

    public func capabilityRows(fenced: Bool) -> [MacCapability] {
        [MacCapability(id: "agent-sandbox", name: "Agent sandbox",
                       state: "off",
                       sentence: fenced ? "Antigravity's own terminal sandbox is off; the fence holds it." :
                           "Antigravity's own terminal sandbox is off (it blocks the network, builds and .git); nothing else holds it.",
                       editable: "restart")]
    }

    public var guide: String {
        """
        Antigravity on this Mac — Google's Antigravity CLI (agy), held by Dozable in a session of its own.

          doz hold agy               start it in this folder (or come back to it), and attach
                                     (runs: agy --dangerously-skip-permissions --settings '{"enableTerminalSandbox":false}',
                                     full screen so the mouse works: agent.agy_full_screen)
          doz sessions wait @mac S --until idle
          doz sessions restart @mac S   it continues the folder's conversation (agy -c)
          doz sessions answer @mac S trust   when it asks "Trust this folder?" (agent.pre_trust off)

        Its permissions are bypassed (marked wherever it shows) and its own terminal sandbox is off; doz hold agy --fenced
        holds it in Dozable's fence instead. Its folder is trusted for that session only (agent.pre_trust): nothing is
        written to ~/.gemini.

        It starts full screen (agent.agy_full_screen, on): the mouse works in it, and you select text by holding Shift
        or Option. doz config set agent.agy_full_screen false starts it inline.

        """
    }

    public func restartWords(_ how: MacPlace.RestartResume) -> String {
        switch how {
        case .resume(let id): return " — agy resumes its conversation \(id)"
        case .continued: return " — agy continues the folder's newest conversation"
        case .sessionID, .none: return ""
        }
    }
}
