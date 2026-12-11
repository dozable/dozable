import Foundation
import DozableKit
import DozableHost

// 590 — what the UI's API returns. These are PROJECTIONS, field by field, of the host's results —
// never the host's JSON passed through — so a field added to the host protocol later (which may be
// sensitive) reaches the browser only when someone adds it here on purpose. No type in this file
// has a field that can hold a secret: credentials appear as state, source NAMES, and fingerprints
// (`WebModelTests` asserts no encoded key is secret-shaped).

public struct WebHost: Codable, Equatable, Sendable {
    /// A host process owns the store right now.
    public var running: Bool
    public var version: String?
    public var pid: Int32?
    public var startedAt: Date?
    public var idleTimeoutMinutes: Double?
    public var idleSeconds: Double?
    public var liveSandboxes: [String]
    public var connections: Int?
    /// Sandboxes a crashed host left live — the next host recovers them.
    public var recoveryPending: [String]
    public var store: String
    /// This UI's own version (the CLI's).
    public var uiVersion: String
    /// 594 W20: set when the host and this UI are different builds — advice for the OLDER side.
    public var versionNote: WebVersionNote? = nil
    /// 714: the doz installed now (the release at this UI's stable path — after `brew upgrade`, the new keg's), when it is
    /// known; newer than `uiVersion` = this dashboard still runs an older copy.
    public var installedVersion: String? = nil
}

/// 594 W20: the host and `doz ui` are different builds. The advice is for the OLDER side (the owner saw
/// "restart doz ui" when the UI was the newer one — restarting it changed nothing).
///   · `older == "host"`: stop the host (its sandboxes hibernate); the next action starts this UI's build
///     — the page offers Restart host;
///   · `older == "ui"`: restart the dashboard (714: the page offers Restart dashboard in this Mac's browser; a dashboard
///     in the background has no Ctrl-C) — also when the daemon is this UI's build but a newer doz is INSTALLED;
///   · `older == nil`: not comparable (a build that is not semver): only that they differ.
public struct WebVersionNote: Codable, Equatable, Sendable {
    public var older: String?
    public var text: String

    static let restartUI = "restart the dashboard (Restart dashboard, or doz ui restart)"

    /// `host` nil: no daemon runs (only the installed doz is compared).
    public static func make(ui: String, host: String?, installed: String? = nil) -> WebVersionNote? {
        let newerInstalled = installed.flatMap { WebVersion.compare($0, ui) == .orderedDescending ? $0 : nil }
        guard let host, host != ui else {
            return newerInstalled.map { WebVersionNote(older: "ui", text: "doz \($0) is installed, and this dashboard is still \(ui) — \(restartUI).") }
        }
        switch WebVersion.compare(host, ui) {
        case .orderedAscending?:
            return WebVersionNote(older: "host", text: "The daemon is still \(host) — doz daemon stop (sandboxes hibernate) and the next action runs \(ui).")
        case .orderedDescending?:
            return WebVersionNote(older: "ui", text: "This dashboard is \(ui), the daemon is \(host) — \(restartUI) so the page and the daemon are the same build.")
        case .orderedSame?:
            // The same release (build metadata differs) — unless a newer one is installed.
            return newerInstalled.map { WebVersionNote(older: "ui", text: "doz \($0) is installed, and this dashboard is still \(ui) — \(restartUI).") }
        case nil:
            return WebVersionNote(older: nil, text: "doz ui is \(ui), the daemon is \(host) — different builds.")
        }
    }
}

/// 594 W22: what Restart host did — the stop (each sandbox) and the host that runs now. Internal: the
/// page only sees the operation's summary and lines.
struct WebHostRestart: Codable {
    var stop: HostStopResult?
    var host: HostStatus?
}

/// 594 W20: semantic-version order (semver.org §11): X.Y.Z numerically; a pre-release sorts BEFORE its
/// release (0.12.0-rc.3 < 0.12.0-rc.5 < 0.12.0); pre-release identifiers dot by dot — numbers
/// numerically, below alphanumerics, which compare as ASCII; a shorter list first when all else is
/// equal. Build metadata (`+…`) is ignored. nil when either is not a version.
public enum WebVersion {
    /// 611: the one implementation is DozableHost's `SemVer` (the updater orders versions with it too).
    public static func compare(_ a: String, _ b: String) -> ComparisonResult? { SemVer.compare(a, b) }
}

/// 594 W18: what the UI's poll can learn about the host WITHOUT starting one — read before the
/// overview, because the overview starts a host to recover a crash (the CLI's rule), and the gap
/// between the old host and that new one is what tells a crash from a clean stop.
public struct WebHostProbe: Equatable, Sendable {
    /// A host holds the store's lock.
    public var running: Bool
    /// `host.pid` names a host that is gone: a clean exit removes it, a kill -9 or a crash does not.
    public var stalePID: Bool
    /// Sandboxes whose VM ran when the host went (they are shut down by the next host; an asleep
    /// one is restored asleep, so it is not among them).
    public var lost: [String]
    /// Anything a gone host left live (`lost` plus the asleep ones): a crash when not empty.
    public var recovering: [String]
    /// Why the last host said it exited (its log): `stop`, `signal`, `idle`, `program changed`.
    public var exitReason: String?

    public init(running: Bool, stalePID: Bool = false, lost: [String] = [], recovering: [String] = [], exitReason: String? = nil) {
        self.running = running
        self.stalePID = stalePID
        self.lost = lost
        self.recovering = recovering
        self.exitReason = exitReason
    }
}

/// 594 W18: why the last daemon exited, from the end of `daemon.log` — the line its exit path wrote
/// before `daemon exiting` (`HostServer`). nil when the last daemon did not say (it was killed).
enum HostExitReason {
    static func read(_ log: URL, tail: Int = 16_384) -> String? {
        guard let h = try? FileHandle(forReadingFrom: log) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > UInt64(tail) ? end - UInt64(tail) : 0)
        guard let d = try? h.readToEnd() else { return nil }
        return parse(String(decoding: d, as: UTF8.self))
    }

    static func parse(_ text: String) -> String? {
        let lines = text.split(separator: "\n").map(String.init)
        guard let exit = lines.lastIndex(where: { $0.hasSuffix(" daemon exiting") }) else { return nil }
        // A daemon started after that exit (and did not say it exited): it was killed.
        if lines[(exit + 1)...].contains(where: { $0.contains(" doz daemon ") && $0.contains("(pid ") }) { return nil }
        let start = lines[..<exit].lastIndex(where: { $0.contains(" doz daemon ") && $0.contains("(pid ") }) ?? 0
        for l in lines[start..<exit].reversed() {
            if l.contains("daemon stop requested") { return "doz daemon stop" }
            if l.contains(" signal ") && l.contains("hibernating every sandbox") {
                return l.contains("signal 15:") ? "SIGTERM" : l.contains("signal 2:") ? "SIGINT" : "a signal"
            }
            if l.contains("my program changed") { return "its program changed" }
            if l.contains(" idle for ") { return "idle" }
        }
        return nil
    }
}

/// 594 W18: a change of the host, told to every page as the SSE `host` event.
///   · `running` — a host (re)started: `version`, and `previousVersion` when the build differs from
///     the host before it;
///   · `stopped` — it exited cleanly (`doz host stop`, SIGTERM, idle): `sandboxes` were hibernated;
///   · `died` — it was killed or crashed: `sandboxes` were running and are shut down.
public struct WebHostChange: Codable, Equatable, Sendable {
    public var state: String
    public var version: String?
    public var previousVersion: String?
    public var pid: Int32?
    public var sandboxes: [String]
    public var reason: String?
    public var time: Date

    public init(state: String, version: String?, previousVersion: String? = nil, pid: Int32?, sandboxes: [String] = [],
                reason: String? = nil, time: Date = Date()) {
        self.state = state
        self.version = version
        self.previousVersion = previousVersion
        self.pid = pid
        self.sandboxes = sandboxes
        self.reason = reason
        self.time = time
    }

    /// The Activity line.
    public var text: String {
        let n = sandboxes.count
        let list = n == 0 ? "" : ": " + sandboxes.joined(separator: ", ")
        switch state {
        case "running":
            let was = previousVersion.map { " — was doz \($0)" } ?? ""
            return "Dozable started (pid \(pid.map(String.init) ?? "?"), doz \(version ?? "?"))\(was)"
        case "stopped":
            let why = reason.map { " (\($0))" } ?? ""
            return "Dozable stopped\(why)" + (n == 0 ? "" : " — \(n) sandbox\(n == 1 ? "" : "es") hibernated\(list)")
        default:
            return "Dozable stopped unexpectedly" + (n == 0 ? " — no sandbox was running" : " — \(n) sandbox\(n == 1 ? " was" : "es were") running, now shut down\(list)")
        }
    }
}

/// 594 W18: the host's transitions, from the UI's poll (pure: the monitor feeds it, the tests too).
/// The first look sets the state and tells nothing; after it, every start, clean stop, crash and
/// change of build is told once.
struct WebHostWatch {
    private(set) var running: Bool?
    private var pid: Int32?
    /// The version of the last host seen running (kept across a stop, for "was rc.3").
    private(set) var version: String?
    private var live: [String] = []
    /// Sandboxes shown "died with host" at the last look.
    private var died: Set<String>?
    /// Sandboxes a `died` change already named (so their mark, seen later, is not told again).
    private var told: Set<String> = []

    /// Before the overview: the host is gone. Tells `stopped` or `died` once.
    mutating func probed(_ p: WebHostProbe, now: Date = Date()) -> WebHostChange? {
        guard running == true, !p.running else { return nil }
        running = false
        let crashed = p.stalePID || !p.recovering.isEmpty
        if crashed { told.formUnion(p.lost) }
        return WebHostChange(state: crashed ? "died" : "stopped", version: version, pid: pid,
                             sandboxes: crashed ? p.lost : live, reason: crashed ? nil : p.exitReason, time: now)
    }

    /// After the overview: a start (or a new host between two looks), and crashes whose gap was
    /// missed (a sandbox newly "died with host" that no change named).
    mutating func saw(_ o: WebOverview, now: Date = Date()) -> [WebHostChange] {
        var out: [WebHostChange] = []
        let h = o.host
        let diedNow = Set(o.sandboxes.filter { $0.diedWithHost == true }.map(\.name))
        if let before = died {
            let fresh = diedNow.subtracting(before).subtracting(told)
            if !fresh.isEmpty {
                out.append(WebHostChange(state: "died", version: version, pid: pid, sandboxes: fresh.sorted(), time: now))
            }
        }
        told.subtract(diedNow)
        died = diedNow
        if h.running {
            if let was = running, !was || pid != h.pid {
                // A new host between two looks was a stop the poll never saw: say so first.
                if was && out.isEmpty {
                    out.append(WebHostChange(state: "stopped", version: version, pid: pid, sandboxes: live, time: now))
                }
                let changed = version != nil && h.version != nil && version != h.version
                out.append(WebHostChange(state: "running", version: h.version, previousVersion: changed ? version : nil, pid: h.pid, time: now))
            }
            running = true
            pid = h.pid
            version = h.version ?? version
            live = h.liveSandboxes
        } else {
            if running == true {
                // No probe saw the gap (a source without one): what the overview says.
                let crashed = !h.recoveryPending.isEmpty
                out.append(WebHostChange(state: crashed ? "died" : "stopped", version: version, pid: pid,
                                         sandboxes: crashed ? h.recoveryPending : live, time: now))
            }
            running = false
        }
        return out
    }
}

public struct WebSandboxRow: Codable, Equatable, Sendable {
    public var name: String
    public var image: String
    public var phase: String
    public var phaseLabel: String
    public var busy: Bool
    public var cpus: Int
    public var memoryMiB: UInt64
    public var ramHeldMiB: UInt64
    public var memoryReturnedMiB: UInt64
    public var diskBytes: Int64
    public var sessions: Int?
    public var network: String
    public var deniedConnections: Int?
    public var folder: String?
    public var createdAt: Date?
    public var diedWithHost: Bool?
    public var account: String?
    public var credentialState: String?
    public var credentialPolicy: String?
    public var foreignCredentials: Int?
    /// Whether the account can matter: only a proxied network whose policy may reach Anthropic's
    /// API uses one (the data source decides from the sandbox's policy; this default is by preset).
    /// bake/locked/nat/none show "n/a" (590 nit).
    public var accountApplies: Bool
    /// 594: the agent it runs (claude-code, pi) and what is wrong with its account for it (the page's banner).
    public var agent: String?
    public var credentialProblem: String?
    /// 594 W28: made from an image an older doz's recipe made — the notice (with what reset keeps).
    public var olderImage: String?
    /// 596: its base (catalogue id or `df-…`), "Python · Claude Code", the Dockerfile it was built
    /// from, and — a Dockerfile's sandbox — "Dockerfile changed — rebuild available".
    public var base: String?
    public var imageTitle: String?
    public var dockerfile: String?
    public var rebuildAvailable: String?
    /// 599g: the workspace's rules in one line (".dozignore: 3 patterns (lock) · .dozreadonly: 1 pattern — in
    /// force"), and whether the guest serves them (`running`, `pending`, `stopped`). nil: no rule file.
    public var folderRules: String?
    public var folderRulesView: String?
    /// 612: each session's program status (from the host's memory — no guest call), the most urgent one (the
    /// sidebar's dot), and whether any is working. nil: no program reported anything.
    public var sessionStatuses: [WebAgentStatus]?
    public var agentStatus: WebAgentStatus?
    public var agentWorking: Bool?
    /// 634: the folder Dozable made for it (nil: none, or one the person chose) — what a Delete removes when it is empty.
    public var createdFolder: String?
    /// 617 (RP-1): its web ports — the header's Open buttons (listening, with a URL) and the details' list.
    public var ports: [WebPort]?
    /// 635: its sessions as the host knows them (the sidebar's lines — no guest call, no command line) and how many
    /// more there are. nil: none.
    public var sessionList: [WebSessionBrief]?
    public var sessionMore: Int?
    /// Owner, 2026-10-23 (All sandboxes: "the tool / recipe vendor icon"): the mark of the agent its image runs (the
    /// icon registry: product → vendor → a lettermark); nil for an image with no agent.
    public var icon: ResolvedIcon?
    /// 657: its dotfiles — where from, the commit, how the last apply went (nil: none).
    public var dotfiles: WebDotfiles?
    /// 667: its sound (`speakers` / `on`; nil: none) and its microphone (`mac`, or why it is silent; nil: not booted yet).
    public var sound: String?
    public var microphone: String?
    /// 660: where its agent gets its model ("via OpenRouter · model X"; nil: its own provider and model), and the ONE
    /// port of this Mac it may reach (its model server).
    public var modelLine: String?
    public var localModelPort: Int?
    /// Its guest did not answer a read in time (a starved guest): it is running, and reported, never waited on. nil: it answers.
    public var unresponsive: Bool?

    public init(_ i: SandboxInfo) {
        unresponsive = i.unresponsive == true ? true : nil
        sound = i.sound
        microphone = i.microphone
        dotfiles = i.dotfiles.map(WebDotfiles.init)
        modelLine = i.modelLine
        localModelPort = i.localModelPort
        icon = ImageChoice.parse(i.image).flatMap { $0.agent == .none ? nil : $0.agent.recipe }.map(AgentIcons.resolve)
        sessionList = i.sessionList.map { $0.map(WebSessionBrief.init) }
        sessionMore = i.sessionMore
        createdFolder = i.createdFolder
        ports = i.ports.map { $0.map(WebPort.init) }
        sessionStatuses = i.sessionStatuses.map { $0.map(WebAgentStatus.init) }
        agentStatus = i.agentStatus.map(WebAgentStatus.init)
        agentWorking = i.agentWorking
        folderRules = i.folderRules?.line
        folderRulesView = i.folderRules?.view
        accountApplies = ["agent", "open", "custom"].contains(i.network)
        // 596: the AGENT (python-claude-code runs claude-code) — the page's account choice follows it.
        agent = i.agent.map { a in ImageChoice.parse(a).map { $0.agent == .none ? a : $0.agent.rawValue } ?? a }
        base = i.base
        imageTitle = i.imageTitle
        dockerfile = i.dockerfile
        rebuildAvailable = i.rebuildAvailable
        credentialProblem = i.credentialProblem
        olderImage = i.olderImageLine
        name = i.name
        image = i.image
        phase = i.phase
        phaseLabel = Phase(rawValue: i.phase).map(PhaseName.label) ?? i.phase
        busy = i.busy
        cpus = i.cpus
        memoryMiB = i.memoryMiB
        ramHeldMiB = i.ramHeldMiB
        memoryReturnedMiB = i.memoryReturnedMiB
        diskBytes = i.diskBytes
        sessions = i.sessions
        network = i.network
        deniedConnections = i.deniedConnections
        folder = i.folder
        createdAt = i.createdAt
        diedWithHost = i.diedWithHost
        account = i.account
        credentialState = i.credentialState
        credentialPolicy = i.credentialPolicy
        foreignCredentials = i.foreignCredentials
    }
}

/// 635: one session in the overview — its name, its program's name, whether it is the sandbox's own, when it was
/// opened, and whether it is a saved screen (asleep). Never its command line.
public struct WebSessionBrief: Codable, Equatable, Sendable {
    public var name: String
    public var program: String
    public var isDefault: Bool?
    public var openedAt: Date?
    public var saved: Bool?
    /// 642 (owner: "bring back the app icons in the session glyphs"): the mark of the agent its program is (the recipe
    /// whose command it runs — `claude`, `codex`, `pi`); nil for anything else (a shell), drawn as a terminal.
    public var icon: ResolvedIcon?
    public init(_ b: SessionBrief) {
        name = b.name; program = b.program; isDefault = b.isDefault; openedAt = b.openedAt; saved = b.saved
        icon = Self.mark(of: b.program)
    }
    static func mark(of program: String) -> ResolvedIcon? {
        AgentRecipes.all.first { $0.shortName == program }.map(AgentIcons.resolve)
    }
}

/// 617 (RP-1): one web port of a sandbox, for the page (field by field; camelCase like every projection). The URL is
/// only ever this Mac's loopback forward — anything else is dropped, so the page's Open link can never point elsewhere.
public struct WebPort: Codable, Equatable, Sendable {
    public var port: Int
    public var title: String
    public var path: String
    public var `protocol`: String
    public var origin: String
    public var state: String
    public var macPort: Int?
    public var url: String?
    public var moved: Bool?
    public var why: String?
    public var auth: String?
    /// Where a port that asks for a sign-in gets it (the recipe's words, e.g. "printed in its session") — a hint, never
    /// a value; named so no API field is secret-shaped.
    public var askHint: String?
    /// A program in the sandbox listens on the port (nil: not checked); the recipe's command that serves it.
    public var serving: Bool?
    public var serveHint: String?
    /// 666: Open signs this Mac's browser in by itself — the command the host runs in the sandbox (`opencode pair`;
    /// words, never its output). The page's Open then asks the server (`POST …/ports/open`) instead of linking.
    public var signIn: String?

    public init(_ r: PortForwardRow) {
        serving = r.serving; serveHint = r.serveHint; signIn = r.signIn
        port = r.port; title = r.title; path = r.path; `protocol` = r.protocol; origin = r.origin; state = r.state
        macPort = r.macPort; moved = r.moved; why = r.why; auth = r.auth; askHint = r.tokenHint
        url = r.url.flatMap { u in u.hasPrefix("http://127.0.0.1:") ? u : nil }
    }
}

/// 666 `POST /api/v1/sandboxes/NAME/ports/open` — `{port}`: the web port to open on the Mac. Strict: that one field.
public enum WebPortOpen {
    public static func decode(_ body: Data) throws -> Int {
        guard let obj = try? JSONSerialization.jsonObject(with: body), let d = obj as? [String: Any], Set(d.keys) == ["port"],
              let n = d["port"] as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(), !CFNumberIsFloatType(n),
              (1...65_535).contains(n.intValue) else {
            throw WebAction.Invalid("the body is {port} — a port 1–65535")
        }
        return n.intValue
    }
}

/// 666: what an Open did, for the page — the plain URL (never the sign-in link: the host opened it), whether it signed
/// in, and why not; `message` is the line the page shows.
public struct WebPortOpened: Codable, Equatable, Sendable {
    public var port: Int
    public var title: String
    public var url: String
    public var signedIn: Bool
    public var problem: String?
    public var message: String

    public init(_ o: PortOpened) {
        port = o.port; title = o.title; signedIn = o.signedIn; problem = o.problem
        url = o.url.hasPrefix("http://127.0.0.1:") ? o.url : ""
        message = o.signedIn ? "Opened \(o.title) in this Mac's browser — signed in"
            : o.problem.map { "\(o.title): could not sign in — \($0). Opened it without signing in." } ?? "Opened \(o.title) in this Mac's browser"
    }
}

/// 612: what a session's program says it is doing (OSC 7501), for the page. `message` and `title` are the
/// PROGRAM's text — untrusted guest text: capped here, rendered with textContent only.
public struct WebAgentStatus: Codable, Equatable, Sendable {
    public var session: String
    /// idle | working | done | blocked | error
    public var state: String
    /// For people: "working 40%", "blocked: needs permission", "done", …
    public var label: String
    /// permission | question | auth (blocked only)
    public var kind: String?
    public var progress: Int?
    public var app: String?
    public var message: String?
    public var title: String?
    public var updatedAt: Date
    /// 859: what it needs from a person — `working`, `waiting`, `your-turn`, `idle` (nil: not stamped: show the state as before);
    /// `reason` (waiting: permission, question, auth), `error` (your turn because it stopped with an error), and since when.
    public var attention: String?
    public var reason: String?
    public var error: Bool?
    public var since: Date?

    public static let maximumMessage = 300
    public static let maximumTitle = 100

    public init(_ s: SessionStatus) {
        session = s.session
        state = s.state.rawValue
        label = s.label
        kind = s.kind?.rawValue
        progress = s.progress
        app = s.app
        // 859: a second guard after the daemon's (`SessionStatus.init`): the program's message reaches the page only while it
        // is blocked (Claude's question — what you answer) or failed; never a `done` answer or a `working` line.
        message = s.state == .blocked || s.state == .error ? s.message.map { Self.cap($0, Self.maximumMessage) } : nil
        title = SessionStatus.textPrivate(app: s.app) ? nil : s.title.map { Self.cap($0, Self.maximumTitle) }
        updatedAt = s.updatedAt
        attention = s.attention?.state.rawValue
        reason = s.attention?.reason?.rawValue
        error = s.attention?.error
        since = s.attention?.since
    }

    static func cap(_ s: String, _ n: Int) -> String { s.count <= n ? s : String(s.prefix(n - 1)) + "…" }
}

public struct WebTotals: Codable, Equatable, Sendable {
    public var sandboxes: Int
    public var live: Int
    public var ramHeldMiB: UInt64
    public var diskBytes: Int64
    public var sessions: Int
}

public struct WebOverview: Codable, Equatable, Sendable {
    public var host: WebHost
    public var sandboxes: [WebSandboxRow]
    public var totals: WebTotals
    /// `host` (asked the running host) or `store` (read in this process; nothing is running).
    public var source: String
    /// 594 (D8): the store has an onboarding record (the page opens on the wizard until it has).
    public var onboarded: Bool?
    /// 859: every session that waits on you (all places, longest first) and how many are your turn — the tab's title, the
    /// sidebar's line, the desktop notification. A remote browser's leaves this Mac out unless `serve.mac_sessions` allows.
    public var attention: AttentionSummary?

    public init(host: WebHost, sandboxes: [WebSandboxRow], source: String) {
        self.host = host
        self.sandboxes = sandboxes
        self.source = source
        totals = WebTotals(sandboxes: sandboxes.count,
                           live: sandboxes.filter { ["booting", "running", "paused", "asleep"].contains($0.phase) }.count,
                           ramHeldMiB: sandboxes.reduce(0) { $0 + $1.ramHeldMiB },
                           diskBytes: sandboxes.reduce(0) { $0 + $1.diskBytes },
                           sessions: sandboxes.reduce(0) { $0 + ($1.sessions ?? 0) })
    }
}

public struct WebSessionRow: Codable, Equatable, Sendable {
    public var name: String
    public var pid: Int?
    public var cols: UInt16?
    public var rows: UInt16?
    public var clients: Int
    public var screen: String?
    public var command: String
    public var exitCode: Int32?
    public var ended: Bool
    /// 593 §9: from the saved screen (the sandbox is not running), and when/why it was saved.
    public var saved: Bool
    public var savedAt: Date?
    public var savedReason: String?
    /// 612: what its program says it is doing.
    public var status: WebAgentStatus?
    /// 635: when the host opened it (Home's "running since").
    public var openedAt: Date?

    public init(_ s: SessionRow) {
        openedAt = s.openedAt
        status = s.status.map(WebAgentStatus.init)
        name = s.name
        pid = s.pid
        cols = s.cols
        rows = s.rows
        clients = s.clients
        screen = s.screen
        command = s.command
        exitCode = s.exitCode
        ended = s.ended
        saved = s.saved ?? false
        savedAt = s.savedAt
        savedReason = s.savedReason
    }
}

public struct WebRestorePoint: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var note: String
    public var createdAt: Date
    public var takenWhile: String
    public var automatic: Bool
    public var needsFsck: Bool
    public var sourceImage: String?

    public init(_ p: RestorePoint) {
        id = p.id
        name = p.name
        note = p.note
        createdAt = p.createdAt
        takenWhile = p.takenWhile.rawValue
        automatic = p.automatic
        needsFsck = p.needsFsck
        sourceImage = p.sourceImage
    }
}

public struct WebForeignCredential: Codable, Equatable, Sendable {
    public var kind: String
    /// At most 13 characters (the library's rule) — never enough to use.
    public var prefix: String
    /// 12 hex of sha256.
    public var fingerprint: String
    public var header: String
    public var requests: Int
    public var firstSeen: Date
    public var lastSeen: Date
    public var matches: String?

    public init(_ f: ForeignCredential) {
        kind = f.kind
        prefix = String(f.prefix.prefix(13))
        fingerprint = f.fingerprint
        header = f.header
        requests = f.requests
        firstSeen = f.firstSeen
        lastSeen = f.lastSeen
        matches = f.matches
    }
}

public struct WebCredential: Codable, Equatable, Sendable {
    public var binding: String
    public var hosts: [String]
    public var set: Bool
    /// `stdin`, `prompt`, `keychain:<service>`, `account:<name>` — where it came from, never it.
    public var source: String?
    public var account: String?
    public var state: String?
    public var expiresAt: Date?
    public var policy: String?
    public var foreign: [WebForeignCredential]

    public init(_ c: CredentialRow) {
        binding = c.binding
        hosts = c.hosts
        set = c.set
        source = c.source
        account = c.account
        state = c.state
        expiresAt = c.expiresAt
        policy = c.policy
        foreign = (c.foreign ?? []).map(WebForeignCredential.init)
    }
}

public struct WebRule: Codable, Equatable, Sendable {
    public var action: String
    public var label: String
    public var note: String
}

public struct WebPolicy: Codable, Equatable, Sendable {
    public var preset: String?
    public var defaultAction: String
    public var rules: [WebRule]

    /// 597: its permissions by name (nil: an older policy of rules).
    public var permissions: [String]?

    public init(_ p: NetworkPolicy) {
        preset = p.preset
        defaultAction = p.effectiveDefault.rawValue
        // 597: every rule evaluated — the user's own first, then the permissions' (this build's hosts).
        rules = p.effectiveRules.map { WebRule(action: $0.action.rawValue, label: $0.label, note: $0.note) }
        permissions = p.permissions
    }
}

/// 597: "What the agent can do" — the host's `PermissionReport`, field by field.
public struct WebPermissions: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var summary: String
        public var on: Bool
        public var locked: Bool
        public var warning: String?
        public var group: String?
        public var hosts: [String]
        public var standard: Bool
    }
    public struct Suggestion: Codable, Equatable, Sendable {
        public var permission: String?
        public var what: String
        public var hosts: [String]
        public var count: Int
        public var grant: String
    }
    public var preset: String?
    public var rows: [Row]
    public var sites: [String]
    public var suggestions: [Suggestion]
    public var inferred: Bool
    /// 691: the ports of this Mac it reaches as `host.dozable.internal:PORT` (nil: none) — shown, changed only with
    /// `doz net allow|deny NAME host:PORT` (the dashboard has no control for them).
    public var hostPorts: [HostPort]?
    public var hostName: String?

    public init(_ r: PermissionReport) {
        preset = r.preset
        rows = r.permissions.map { Row(id: $0.id, title: $0.title, summary: $0.summary, on: $0.on, locked: $0.locked, warning: $0.warning,
                                       group: $0.group, hosts: $0.hosts, standard: $0.standard) }
        sites = r.sites
        suggestions = r.suggestions.map { Suggestion(permission: $0.permission, what: $0.what, hosts: $0.hosts, count: $0.count, grant: $0.grant) }
        inferred = r.inferred
        hostPorts = r.hostPorts
        hostName = r.hostPorts == nil ? nil : HostRoute.hostName
    }
}

public struct WebShare: Codable, Equatable, Sendable {
    public var hostPath: String
    public var guestPath: String
}

public struct WebSandboxDetail: Codable, Equatable, Sendable {
    public var info: WebSandboxRow
    public var cpus: Int
    public var memoryMiB: UInt64
    public var rootfsMiB: UInt64
    public var stateDiskMiB: UInt64
    public var journalMiB: Int?
    public var networkMode: String
    public var subnet: String?
    public var shares: [WebShare]
    public var policy: WebPolicy?
    public var sessions: [WebSessionRow]?
    public var restorePoints: [WebRestorePoint]
    public var credentials: [WebCredential]
    public var directory: String
    public var snapshotBytes: Int64
    public var hasRootDisk: Bool
    public var defaultSession: String
    /// What to type in a terminal to attach (phase 1's terminal hand-off: copy it).
    public var attachCommand: String
    /// 594 (D15/D16): the environment prompt the agent gets at its next session — on/off, the
    /// rendered facts block, why it does not render, its layers, and where the skill goes.
    public var agentPrompt: WebAgentPrompt?
    /// 594: the doz_project.yaml it was made from.
    public var project: String?
    /// 617.11: a recipe agent's guide (the Guide tab) — nil: none.
    public var guide: WebGuide?
    /// 635: the default session's program — the tab bar's New <agent> session opens another with it.
    public var defaultArgv: [String]?
    /// 669 (659 item 13): the Config tab's Settings block — what it overrides, what it follows, what was recorded.
    public var settings: [WebSandboxSetting]?

    public init(_ d: SandboxDetail, attachCommand: String) {
        info = WebSandboxRow(d.info)
        cpus = d.spec.cpus
        memoryMiB = d.spec.memoryMiB
        rootfsMiB = d.spec.rootfsMiB
        stateDiskMiB = d.spec.stateDiskMiB
        journalMiB = d.spec.journalMiB
        networkMode = d.info.network
        subnet = d.spec.subnet
        shares = d.spec.shares.map { WebShare(hostPath: $0.hostPath, guestPath: $0.guestPath) }
        policy = d.policy.map(WebPolicy.init)
        sessions = d.sessions?.map(WebSessionRow.init)
        restorePoints = d.restorePoints.map(WebRestorePoint.init)
        credentials = d.credentials.map(WebCredential.init)
        directory = d.directory
        snapshotBytes = d.snapshotBytes
        hasRootDisk = d.hasRootDisk
        defaultSession = d.defaultSession
        self.attachCommand = attachCommand
        agentPrompt = d.agentPrompt.map(WebAgentPrompt.init)
        project = d.project
        guide = d.guide.map(WebGuide.init)
        defaultArgv = d.defaultArgv
        settings = d.settings?.settings.map(WebSandboxSetting.init)
    }
}

/// 669: one of a sandbox's settings, field by field (`SandboxSettingRow`) — never a secret: the schema has none.
public struct WebSandboxSetting: Codable, Equatable, Sendable {
    public var key: String
    public var value: TOMLValue
    /// `sandbox` · `project` (its own) · `mac` · `recipe` · `default` · `env` (what it follows) — or, recorded, where it
    /// came from when it was made (`flag` too, `recorded` before 669).
    public var source: String
    /// This Mac's value now, and its source.
    public var macValue: TOMLValue
    public var macSource: String?
    /// The doz.toml key it stands for (`approvals` → `recipes.anthropic.claude-code.approvals`).
    public var settingKey: String?
    public var recorded: Bool
    public var typeName: String
    public var description: String
    public var choices: [String]?

    public init(_ r: SandboxSettingRow) {
        key = r.key
        value = r.value
        source = r.source
        macValue = r.settingValue
        macSource = r.settingSource
        settingKey = r.settingKey
        recorded = r.recorded == true
        typeName = r.typeName
        description = r.description
        choices = r.choices
    }
}

/// 617.11: a recipe agent's guide, field by field (the recipe's text and Dozable's facts — never a secret).
public struct WebGuide: Codable, Equatable, Sendable {
    public struct Fact: Codable, Equatable, Sendable { public var id: String; public var label: String; public var value: String }
    public struct Step: Codable, Equatable, Sendable { public var text: String; public var command: String?; public var edit: Bool }
    public var agent: String
    public var title: String
    public var what: String
    /// shell (steps run in its own session) | screen (its session is its own screen: steps run in a shell beside it).
    public var session: String
    public var agentSession: String
    public var howTo: String
    public var intro: String
    public var facts: [Fact]
    public var steps: [Step]
    public var tips: [String]
    public var docs: String?
    public var checked: String?

    public init(_ g: SandboxGuide) {
        agent = g.agent; title = g.title; what = g.what; session = g.session; agentSession = g.agentSession; howTo = g.howTo; intro = g.intro
        facts = g.facts.map { Fact(id: $0.id, label: $0.label, value: $0.value) }
        steps = g.steps.map { Step(text: $0.text, command: $0.command, edit: $0.edit == true) }
        tips = g.tips; docs = g.docs; checked = g.checked
    }
}

/// 594: a sandbox's environment prompt, field by field.
public struct WebAgentPrompt: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var agent: String
    public var text: String?
    public var error: String?
    public var layers: [String]
    public var promptPath: String
    public var skillPath: String
    public var skillLines: Int

    public init(_ r: AgentPromptReport) {
        enabled = r.enabled
        agent = r.agent
        text = r.text
        error = r.error
        layers = r.layers
        promptPath = r.promptPath
        skillPath = r.skillPath
        skillLines = (r.skill ?? "").split(separator: "\n", omittingEmptySubsequences: false).count
    }
}

/// 594: an image preparation in the host (the wizard's Preparing step, the Operations page).
public struct WebPreparation: Codable, Equatable, Sendable {
    public var id: String
    public var image: String
    public var state: String
    public var requestedBy: [String]
    public var startedAt: Date
    public var finishedAt: Date?
    public var seconds: Double
    public var error: String?
    public var step: String?
    public var stepSeconds: Double?
    public var transferLabel: String?
    public var transferLine: String?
    public var transferFraction: Double?
    public var output: [String]
    public var lines: [String]
    /// 594 (owner: "more progress detail"): step N of M, the finished steps, the estimates.
    public var stepIndex: Int?
    public var plannedSteps: Int?
    public var steps: [WebPreparationStep]
    public var stepUsualSeconds: Double?
    public var remainingSeconds: Double?
    public var estimateBasis: String?
    /// 634: a BASE preparation (the store's one base): its catalogue id and title ("Node.js") — `image` is `base:<id>`.
    public var base: String?
    public var baseTitle: String?
    /// 634: the download's bytes so far and in all (the setup's base strip: "130 of 381 MiB").
    public var transferBytes: Int64?
    public var transferTotalBytes: Int64?

    public struct WebPreparationStep: Codable, Equatable, Sendable {
        public var label: String
        public var kind: String
        public var seconds: Double
        public var usualSeconds: Double?
        public var error: String?
        public var output: [String]?
    }

    public init(_ p: PreparationInfo) {
        id = p.id
        image = p.image
        state = p.state
        requestedBy = p.requestedBy
        startedAt = p.startedAt
        finishedAt = p.finishedAt
        seconds = p.seconds
        error = p.error
        step = p.step
        stepSeconds = p.stepSeconds
        transferLabel = p.transfer?.label
        transferLine = p.transfer?.line
        if let t = p.transfer, let total = t.totalBytes, total > 0 { transferFraction = min(1, Double(t.completedBytes) / Double(total)) }
        output = p.output
        lines = p.lines
        stepIndex = p.stepIndex
        plannedSteps = p.plannedSteps
        steps = (p.steps ?? []).map { WebPreparationStep(label: $0.label, kind: $0.kind, seconds: $0.seconds, usualSeconds: $0.usualSeconds,
                                                         error: $0.error, output: $0.output) }
        stepUsualSeconds = p.stepUsualSeconds
        remainingSeconds = p.remainingSeconds
        estimateBasis = p.estimateBasis
        base = p.base
        baseTitle = p.base.flatMap { BaseCatalogue.base($0)?.title }
        transferBytes = p.transfer?.completedBytes
        transferTotalBytes = p.transfer?.totalBytes
    }
}

/// 594: the onboarding wizard's facts (D11). 634 (the setup v2): the store's ONE base and the catalogue's others, the
/// sign-ins found on this Mac and the key choices (providers, gateways — OpenRouter — and the key-less ones).
public struct WebOnboarding: Codable, Equatable, Sendable {
    public struct Check: Codable, Equatable, Sendable {
        public var check: String
        public var status: String
        public var detail: String
        public var hard: Bool
    }
    public struct Record: Codable, Equatable, Sendable {
        public var dozVersion: String
        public var date: Date
        public var images: [String]
        /// 634: the base the onboarding prepared (nil: none).
        public var base: String?
    }
    /// 634: a base, as the Base image step shows it.
    public struct Base: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var useCase: String
        /// `node:22-bookworm` (the registry's library prefix dropped).
        public var reference: String
        public var downloadBytes: Int64
        public var prepareSeconds: Int
        /// Prepared in this store (its flattened disk is there).
        public var prepared: Bool
    }
    /// 634: one way to give tools a model — `Onboarding.KeyChoice`.
    public struct KeyChoice: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var gateway: Bool
        public var keyless: Bool
        public var accountKind: String
        public var keyHint: String?
        public var tools: [String]
    }

    public var onboarded: Record?
    public var hostRunning: Bool
    public var checks: [Check]
    /// A hard check other than the disk failed: onboarding cannot go on.
    public var blocked: Bool
    public var freeBytes: Int64?
    public var macSignedIn: Bool
    /// 634: this Mac's own Codex login is signed in (read-only).
    public var codexMac: Bool
    /// The store's default account now.
    public var defaultAccount: String
    /// 634: the store's base (`defaults.base`, else the onboarding's, else node) and every base of the catalogue.
    public var base: Base?
    public var bases: [Base]
    /// What the base needs on disk now (0 when it is prepared).
    public var baseNeedBytes: Int64
    public var keyChoices: [KeyChoice]
    public var preparations: [WebPreparation]
    public var settingsPath: String?
    public var settingsExists: Bool
    public var promptTemplatePath: String?
    public var promptTemplateExists: Bool
    /// 599g: the Workspace rules step's words (the same `doz onboard` prints).
    public var rulesGuide = WebRulesGuide()

    public init(status: PrepareStatus, checks: [OnboardingCheck], freeBytes: Int64?, macSignedIn: Bool, codexMac: Bool = false,
                defaultAccount: String) {
        onboarded = status.onboarded.map { Record(dozVersion: $0.dozVersion, date: $0.date, images: $0.images, base: $0.base) }
        hostRunning = status.hostRunning
        self.checks = checks.map { Check(check: $0.check, status: $0.status, detail: $0.detail, hard: $0.hard) }
        blocked = checks.contains { $0.blocks && $0.check != "disk" }
        self.freeBytes = freeBytes
        self.macSignedIn = macSignedIn
        self.codexMac = codexMac
        self.defaultAccount = defaultAccount
        func short(_ r: String) -> String { r.hasPrefix("docker.io/library/") ? String(r.dropFirst("docker.io/library/".count)) : r }
        let current = status.base
        base = current.map { Base(id: $0.id, title: $0.title, useCase: $0.useCase, reference: short($0.reference), downloadBytes: $0.downloadBytes,
                                  prepareSeconds: $0.prepareSeconds, prepared: $0.prepared) }
        bases = BaseCatalogue.all.map { b in
            Base(id: b.id, title: b.title, useCase: b.useCase, reference: short(b.reference), downloadBytes: b.downloadBytes,
                 prepareSeconds: b.prepareSeconds, prepared: current?.id == b.id && current?.prepared == true)
        }
        baseNeedBytes = current.flatMap { c in BaseCatalogue.base(c.id).map { Onboarding.baseNeed($0, prepared: c.prepared) } } ?? 0
        keyChoices = Onboarding.keyChoices().map {
            KeyChoice(id: $0.id, title: $0.title, gateway: $0.gateway, keyless: $0.keyless, accountKind: $0.accountKind, keyHint: $0.keyHint, tools: $0.tools)
        }
        preparations = status.preparations.map(WebPreparation.init)
        settingsPath = nil
        settingsExists = false
        promptTemplatePath = nil
        promptTemplateExists = false
    }
}

/// 594: `POST /api/v1/onboarding/config` — the settings file and the prompt template, each written
/// only when missing (D7).
public struct WebOnboardingConfigResult: Codable, Equatable, Sendable {
    /// written · kept · unavailable
    public var settings: String
    public var settingsPath: String?
    public var promptTemplate: String
    public var promptTemplatePath: String?
    /// 599e: the Access settings written (`key = value`), when the wizard sent its choices.
    public var accessSet: [String]? = nil
    /// 599g: the Workspace rules step's setting written (`key = value`; empty: the file already said so).
    public var rulesSet: [String]? = nil
    /// 634: `defaults.base` written into a file that was kept (empty: the file already said so).
    public var baseSet: [String]? = nil
}

/// 599g (owner A1/A2): workspace rules explained — `WorkspaceRulesGuide`, the words `doz onboard` and `doz init`
/// print, for the onboarding's and the New Sandbox wizard's step. Static text, no value from anywhere else.
public struct WebRulesGuide: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable { public var term: String?; public var text: String }
    public struct Mode: Codable, Equatable, Sendable { public var value: String; public var label: String; public var detail: String; public var recommended: Bool }
    public var title = WorkspaceRulesGuide.title
    public var intro = WorkspaceRulesGuide.intro
    public var points = WorkspaceRulesGuide.points.map { Point(term: $0.term, text: $0.text) }
    public var question = WorkspaceRulesGuide.question
    public var modes = WorkspaceRulesGuide.modes.map { Mode(value: $0.value, label: $0.label, detail: $0.detail, recommended: $0.recommended) }
    public var defaultScope = WorkspaceRulesGuide.defaultScope
    public var sandboxScope = WorkspaceRulesGuide.sandboxScope
    public var noRules = WorkspaceRulesGuide.noRules
    public var howToAdd = WorkspaceRulesGuide.howToAdd
    public init() {}
}

/// 599g: a rule file found in a project folder — its name, how many usable patterns, the first few (inert), the
/// lines skipped.
public struct WebRuleFile: Codable, Equatable, Sendable {
    public var name: String
    public var patterns: Int
    public var count: String
    public var first: [String]
    public var skipped: Int
    public init(_ f: WorkspaceRulesGuide.FolderFile) {
        name = f.name
        patterns = f.patterns
        count = WorkspaceRulesGuide.count(f)
        first = f.first
        skipped = f.skipped
    }
}

public struct WebConnection: Codable, Equatable, Sendable {
    public var time: Date
    public var kind: String
    public var host: String
    public var port: UInt16?
    public var method: String?
    /// Without its query string (the library never records one).
    public var path: String?
    public var verdict: String
    public var rule: String
    public var decrypted: Bool
    /// What happened to a credential (`injected anthropic`, a fingerprint) — never a value.
    public var credential: String?
    public var bytesUp: Int
    public var bytesDown: Int
    public var latencyMs: Double?
    public var durationMs: Double?

    public init(_ c: ConnectionRecord) {
        time = c.time
        kind = c.kind.rawValue
        host = c.host
        port = c.port
        method = c.method
        path = c.path
        verdict = c.verdict.rawValue
        rule = c.rule
        decrypted = c.decrypted
        credential = c.credential
        bytesUp = c.bytesUp
        bytesDown = c.bytesDown
        latencyMs = c.latencyMs
        durationMs = c.durationMs
    }
}

public struct WebNetwork: Codable, Equatable, Sendable {
    public var name: String
    public var proxied: Bool
    public var mode: String
    public var policy: WebPolicy?
    /// The newest `limit` records, newest last.
    public var log: [WebConnection]
    public var logTotal: Int
    public var denied: Int
    /// The log lives in the host, from its start: false when no host runs (nothing to show).
    public var logAvailable: Bool
    public var note: String?
    /// 597: what the agent can do (nil: not proxied).
    public var permissions: WebPermissions? = nil
    /// 660: the ONE port of this Mac it may reach (its model server), and the name it uses (nil: none).
    public var macPort: Int? = nil
    public var macHost: String? = nil
}

public struct WebImage: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    public var baked: Bool
    public var key: String?
    public var bakedAt: Date?
    public var allocatedBytes: Int64?
    public var note: String?
    public var fromSandbox: String?
    /// 594: prepared for this build (a built-in image).
    public var current: Bool?
    /// 594: an agent image's version (the one a new sandbox gets), its setting, the registry's latest,
    /// a newer version available and whether it is being prepared, and the line saying all that.
    public var version: String?
    public var versionSetting: String?
    public var latest: String?
    public var available: String?
    public var preparing: Bool?
    public var versionLine: String?
    /// 594: the agent a sandbox of this image runs (a template's: the image it was saved from).
    public var agent: String?
    /// 594 W28: `up to date` · `older recipe` · `update available` · `not prepared` · `preparing`, what
    /// an older doz's image lacks, and the line that says it (with the rebuild command).
    public var status: String?
    public var olderRecipe: [String]?
    public var standing: String?
    /// 596: base × agent ("Python · Claude Code"), the Dockerfile, a newer base than it was made from.
    public var base: String?
    public var title: String?
    public var dockerfile: String?
    public var baseUpdate: String?

    public init(_ r: ImageRow) {
        agent = r.agent
        base = r.base
        title = r.title
        dockerfile = r.dockerfile
        baseUpdate = r.baseUpdate
        status = r.status
        olderRecipe = r.olderRecipe
        standing = r.standing
        name = r.name
        kind = r.kind
        baked = r.baked
        key = r.key
        bakedAt = r.bakedAt
        allocatedBytes = r.allocatedBytes
        note = r.note
        fromSandbox = r.fromSandbox
        current = r.current
        version = r.version
        versionSetting = r.versionSetting
        latest = r.latest
        available = r.available
        preparing = r.preparing
        versionLine = r.versionLine
    }
}

/// 593: Images › Lineage — the host's `ImageTree`, field by field (no host path: there is none in it).
public struct WebImageTree: Codable, Equatable, Sendable {
    public struct Node: Codable, Equatable, Sendable {
        public var id: Int
        public var parent: Int?
        public var depth: Int
        public var kind: String
        public var name: String
        public var detail: String?
        public var sandbox: String?
        public var allocatedBytes: Int64
        public var uniqueBytes: Int64
        public var sharedWithParentBytes: Int64?
        public var stateAllocatedBytes: Int64?

        public init(_ n: ImageTreeNode) {
            id = n.id
            parent = n.parent
            depth = n.depth
            kind = n.kind
            name = n.name
            detail = n.detail
            sandbox = n.sandbox
            allocatedBytes = n.allocatedBytes
            uniqueBytes = n.uniqueBytes
            sharedWithParentBytes = n.sharedWithParentBytes
            stateAllocatedBytes = n.stateAllocatedBytes
        }
    }

    public var nodes: [Node]
    public var unionBytes: Int64
    public var milliseconds: Double

    public init(_ t: ImageTree) {
        nodes = t.nodes.map(Node.init)
        unionBytes = t.unionBytes
        milliseconds = t.milliseconds
    }
}

public struct WebAccount: Codable, Equatable, Sendable {
    public var name: String
    public var kind: String
    public var plan: String?
    public var identity: String?
    public var expiresAt: Date?
    public var verification: String?
    public var isDefault: Bool
    public var usedBy: [String]
    public var state: String
    /// The keychain item's NAME (service) — never its contents.
    public var keychainService: String?
    public var fingerprint: String?
    /// 617: a key's provider (xai, google, custom …).
    public var provider: String?
    /// 617 (§7): where a key read on use comes from ("1Password: op://…") and the last read — never a value. The page
    /// shows them and offers Refresh; it never adds or changes a source (D7).
    public var sourceLabel: String?
    public var sourceState: String?
    public var sourceProblem: String?
    /// 617 (D6): a custom key's hosts (read-only in the page).
    public var hosts: [String]?
    /// 617: when its key was last checked and worked (nil: never).
    public var verifiedAt: Date?
    /// 641: a keychain item the person named — the page offers no "Replace the key" for it.
    public var adopted: Bool?

    public init(_ a: AccountRow) {
        verifiedAt = a.verifiedAt
        adopted = a.adopted
        provider = a.provider
        sourceLabel = a.sourceLabel
        sourceState = a.sourceState
        sourceProblem = a.sourceProblem
        hosts = a.hosts
        name = a.name
        kind = a.kind
        plan = a.plan
        identity = a.identity
        expiresAt = a.expiresAt
        verification = a.verification
        isDefault = a.isDefault
        usedBy = a.usedBy
        state = a.state
        keychainService = a.keychainService
        fingerprint = a.fingerprint
    }
}

/// 617: the plan (the host's `plan` op) as the New sandbox wizard's review will show it — field by field (stage D adds
/// its route). Never a secret: an account's name, kind and where its key comes from only.
public struct WebPlan: Codable, Equatable, Sendable {
    public struct Line: Codable, Equatable, Sendable { public var kind: String; public var text: String }
    public struct Image: Codable, Equatable, Sendable { public var name: String; public var title: String?; public var state: String }
    public struct Account: Codable, Equatable, Sendable { public var name: String?; public var kind: String?; public var provider: String?; public var sourceLabel: String? }
    public struct Problem: Codable, Equatable, Sendable { public var code: String; public var text: String; public var fix: String? }
    /// 617 (models@1): the model source and model, and every source the agent could use instead (its default first).
    public struct Model: Codable, Equatable, Sendable {
        public struct Source: Codable, Equatable, Sendable {
            public var id: String
            public var title: String
            public var gateway: Bool
            public var defaultModel: String
            /// `key` (with the provider), `api-key` (Anthropic), `openai-key` — what a pasted key is saved as.
            public var accountKind: String
            public var keyHint: String?
            /// 618: where a key of it is made (the gateway's own page; a provider's from the recipes that name one).
            public var keysPage: String?
        }
        public var source: String
        public var title: String
        public var gateway: Bool
        public var model: String
        public var offered: [Source]
        /// 660: the agent picks its own model (a built-in agent on its own provider, none chosen).
        public var own: Bool? = nil
        /// 660: a model server on this Mac — the port chosen (nil: none yet), and the servers known to work.
        public var localPort: Int? = nil
        public struct LocalServer: Codable, Equatable, Sendable {
            public var title: String
            public var port: Int
            public var native: Bool
            public var reason: String?
        }
        public var localServers: [LocalServer]? = nil
        /// 660: the name the sandbox reaches this Mac's server by (`mac.dozable.internal`).
        public var localHost: String? = nil
    }
    public var model: Model?

    public var name: String
    public var image: Image
    public var folder: String?
    public var command: String
    public var argv: [String]
    public var yaml: String
    public var yamlNote: String?
    public var reach: [Line]
    public var account: Account?
    public var problems: [Problem]
    /// 617 (stage D): what the ordinary `create` action takes to make exactly this (the page sends these fields).
    public struct Create: Codable, Equatable, Sendable {
        public var image: String
        public var network: String?
        public var folder: String?
        public var isolated: Bool?
        public var account: String?
        public var modelSource: String?
        public var model: String?
        /// 660: a model server on this Mac's port.
        public var localPort: Int? = nil
    }
    public var create: Create?
    /// 618: the release it installs and what it is made as (`opencode@1`) — the setup's Version row.
    public struct Version: Codable, Equatable, Sendable { public var version: String?; public var ref: String; public var title: String }
    public var version: Version?
    /// 653: a recipe that is not Dozable's — whose it is, what its bake installs and reaches (the setup's "Whose recipe").
    /// Text the host wrote from the recipe, which met the community requirements (plain text); capped here again.
    public struct Recipe: Codable, Equatable, Sendable {
        public var kind: String
        public var label: String
        public var whose: String
        public var lines: [String]
    }
    public var recipe: Recipe? = nil

    public init(_ p: CreatePlan) {
        version = p.version.map { Version(version: $0.version, ref: $0.ref, title: $0.title) }
        recipe = p.recipe.map { r in
            Recipe(kind: r.kind, label: String(r.label.prefix(60)), whose: String(r.whose.prefix(400)), lines: r.lines.prefix(8).map { String($0.prefix(300)) })
        }
        name = p.name
        image = Image(name: p.imageState.name, title: p.imageState.title, state: p.imageState.state)
        folder = p.folder
        command = p.command
        argv = p.argv
        yaml = p.yaml
        yamlNote = p.yamlNote
        reach = p.reach.map { Line(kind: $0.kind, text: $0.text) }
        account = p.account.map { Account(name: $0.name, kind: $0.kind, provider: $0.provider, sourceLabel: $0.sourceLabel) }
        problems = p.problems.map { Problem(code: $0.code, text: $0.text, fix: $0.fix) }
        create = Create(image: p.create.image, network: p.create.network, folder: p.create.folder, isolated: p.create.isolated,
                        account: p.create.account, modelSource: p.create.modelSource, model: p.create.model, localPort: p.create.localPort)
        model = p.model.map { m in
            var x = Model(source: m.source, title: m.title, gateway: m.gateway, model: m.model,
                          offered: m.offered.map { Model.Source(id: $0.id, title: $0.title, gateway: $0.gateway, defaultModel: $0.defaultModel,
                                                                accountKind: $0.accountKind, keyHint: $0.keyHint,
                                                                keysPage: WebPlan.keysPage($0.id)) })
            x.own = m.own                                                                         // 660
            x.localPort = m.localPort
            x.localServers = m.localServers?.map { Model.LocalServer(title: $0.title, port: $0.port, native: $0.native, reason: $0.reason) }
            if m.localServers != nil { x.localHost = MacModelServer.hostName }
            return x
        }
    }

    /// 618: where a key of `source` is made — a gateway's own keys page, else the first recipe that names one for it.
    static func keysPage(_ source: String) -> String? {
        if let g = Gateways.gateway(source) { return g.keysPage }
        for r in AgentRecipes.all {
            if let m = r.auth.methods.first(where: { $0.provider == source && $0.keysPage != nil }) { return m.keysPage }
        }
        return nil
    }
}

/// 617 (stage D): the Quick try page's list — every agent this build has a recipe for, its plan for a try (key, image,
/// folder and bridges), its "What you need" card when a key is missing, and the agents that are coming (dimmed, why).
public struct WebTryCatalog: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable { public var kind: String; public var label: String; public var consequence: String }
    public struct Card: Codable, Equatable, Sendable {
        public var title: String
        public var options: [Option]
        public var notOffered: [String]
        public var getKey: String?
        /// The CLI command that adds a key of this provider (1Password, AWS and commands are CLI-only).
        public var addCommand: String?
    }
    public struct Agent: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var publisher: String
        public var provider: String?
        public var providerTitle: String?
        /// The base it runs on by default (title, e.g. "Debian").
        public var base: String?
        /// nil in the list alone (`WebTryCatalog.list`): the plan comes with the whole list.
        public var plan: WebPlan?
        public var card: Card?
        /// 617: its latest release as this Mac last saw it (`latest 1.3.3 · released 10 Oct 2026 (2 days ago) · active`).
        public var latest: String? = nil
        /// 617: its standing with its maker when not current (the note), and what replaces it.
        public var standing: String? = nil
        public var supersededBy: String? = nil
        /// 617 (the Quick try redesign): its mark from the icon registry (product → vendor → a lettermark; drawn from
        /// `d`, never fetched), what the search matches (`aliases`, the supported `tags`), and the pills' facts.
        public var icon: ResolvedIcon? = nil
        public var aliases: [String] = []
        public var tags: [String] = []
        public var openSource = false
        public var headless = false
        /// Works through a model gateway (documented or verified for at least one).
        public var gateway = false
        /// Current with its maker (not superseded or retired).
        public var current = true
        /// Its key is there and nothing else blocks it: Start works now.
        public var ready = false
        /// The version Dozable installs, and how long ago its latest release came out ("4 days"), when measured.
        public var version: String? = nil
        public var age: String? = nil
        /// 617: one sentence about it (the recipe's description).
        public var description: String? = nil
        /// 617: the accounts it can use (name, kind, where the key comes from, the provider's default) — never a secret.
        public var usableAccounts: [Usable] = []
        /// 617 (owner: "split them"): `coding-agent` | `ai-tool`, and its categories (the pills).
        public var catalogKind: String? = nil
        public var categories: [String] = []
        /// 618: the major it is of a family (OpenCode 1 / OpenCode 2), and the name that means exactly it (`opencode@1`)
        /// — the plan's `agent`. One card per family (its recommended major); the setup's Version choice re-plans by `ref`.
        public var family: FamilyInfo? = nil
        public var ref: String? = nil
        /// 654: its full name (`anomalyco/opencode2`, `mine/acme/tool`) — the details' "Full name" row.
        public var qualified: String? = nil
        /// 653: whose recipe it is when it is not Dozable's — `kind` `mine` | `community`, the pill's words ("Yours",
        /// "Community · NAME"). nil: Dozable's.
        public var origin: Origin? = nil
        public struct Origin: Codable, Equatable, Sendable {
            public var kind: String
            public var title: String
        }
        public struct Usable: Codable, Equatable, Sendable {
            public var name: String
            public var kind: String
            public var source: String?
            public var isDefault: Bool
            /// 617 (models@1): the model source its key is of (`openai`, `openrouter` …), for a recipe agent's choice.
            public var modelSource: String? = nil
        }
    }
    /// 618: a recipe's family@1 as the page needs it.
    public struct FamilyInfo: Codable, Equatable, Sendable {
        public var name: String
        public var major: Int
        public var title: String
        public var recommended: Bool
        public init(_ f: AgentRecipe.Family) { name = f.family; major = f.major; title = f.title; recommended = f.isRecommended }
    }
    public struct Coming: Codable, Equatable, Sendable {
        public var id: String; public var title: String; public var publisher: String; public var reason: String
        public var aliases: [String] = []
        public var icon: ResolvedIcon? = nil
        public var catalogKind: String? = nil
        public var categories: [String] = []
    }
    public var agents: [Agent]
    public var coming: [Coming]
    /// 617 (owner): the two sections and the categories (the pills), in the vocabulary's order — tags.json's words.
    public struct Word: Codable, Equatable, Sendable { public var id: String; public var title: String; public var meaning: String }
    public var kinds: [Word] = Categories.kinds.map { Word(id: $0.id, title: $0.title, meaning: $0.meaning) }
    public var categories: [Word] = Categories.all.map { Word(id: $0.id, title: $0.title, meaning: $0.meaning) }
    /// `ui.allow_secret_entry` (and a secure enough connection): a key may be pasted here.
    public var secretEntry: Bool
}

public struct WebAccounts: Codable, Equatable, Sendable {
    public var accounts: [WebAccount]
    public var defaultAccount: String
    public var keepalive: Bool
    /// 594: the kinds of account each agent can use (`AgentImages.credentials`): claude-code → mac,
    /// setup-token, api-key; pi → api-key. The forms offer only these.
    public var agents: [String: [String]] = [:]
    /// 599i: the OpenAI account Codex sandboxes follow (nil: none).
    public var openaiDefault: String?

    /// 617 (models@1): each recipe agent's model sources (its default first) — a key account fits it when its source is
    /// one of these (`api-key` = anthropic, `openai-key` = openai, `key` = its provider) — and the account it follows by
    /// default (the first source's default, as the host decides); the sources' names.
    public var sources: [String: [String]] = [:]
    public var recipeDefaults: [String: String] = [:]
    public var sourceTitles: [String: String] = [:]
    /// 617 (the Accounts & keys redesign): the providers in Dozable's order (Anthropic, OpenAI, then providers.json's), the
    /// tools each one's key serves (agent ids, in the try list's order — `agentTitles` names them), and the providers whose
    /// key has no check (a custom key has none either).
    public var providers: [String] = []
    public var providerTools: [String: [String]] = [:]
    public var agentTitles: [String: String] = [:]
    public var uncheckedProviders: [String] = []
    /// 618: the sources that are gateways, and each source's default model (New Sandbox's "Where TOOL gets its model").
    public var gatewaySources: [String] = []
    public var sourceModels: [String: String] = [:]
    /// 618: the sources that take no key (OpenCode Zen's free models) — no account, nothing to add.
    public var keylessSources: [String] = []
    /// 641 (Add a key, by tool): every tool's providers among `providers` (its own order) and its name — the tools a
    /// person may come with, the withdrawn ones too (an existing sandbox of one still needs its key; knowing which
    /// provider a tool takes offers nothing to make). `providerTools` stays the published ones (the groups' "for …").
    public var toolProviders: [String: [String]] = [:]
    public var toolTitles: [String: String] = [:]
    /// 660: a model server on this Mac — the servers known to work (and the ones not yet), and the name the sandbox
    /// reaches it by; the tools that can use one (`local` among their sources).
    public var localServers: [WebPlan.Model.LocalServer] = MacModelServer.servers.map {
        WebPlan.Model.LocalServer(title: $0.title, port: $0.port, native: $0.native, reason: $0.reason)
    }
    public var localHost = MacModelServer.hostName

    public init(accounts: [WebAccount], defaultAccount: String, keepalive: Bool, openaiDefault: String? = nil,
                providerDefaults: [String: String] = [:]) {
        self.accounts = accounts
        self.defaultAccount = defaultAccount
        self.keepalive = keepalive
        self.openaiDefault = openaiDefault
        for image in ["claude-code", "pi", "codex"] {
            if let c = AgentImages.credentials(image) { agents[image] = c.flatMap(\.accountKinds) }
        }
        let kinds = Dictionary(accounts.compactMap { a in AccountKind(rawValue: a.kind).map { (a.name, $0) } }) { a, _ in a }
        // 629: the published agents and sources only — what New Sandbox and the key forms offer.
        for kind in AgentKind.published {
            guard let r = kind.recipe, let s = AgentCredentials.sources(r.id)?.filter(ModelSources.isPublished), let k = AgentCredentials.kinds(r.id) else { continue }
            // 660: a built-in agent's own kinds first, in their order (Claude Code: mac, setup-token, api-key), then the rest.
            let own = r.isBuiltin ? (AgentImages.credentials(r.id)?.flatMap(\.accountKinds) ?? []) : []
            agents[r.id] = own + k.map(\.rawValue).filter { !own.contains($0) }.sorted()
            sources[r.id] = s
            recipeDefaults[r.id] = AgentCredentials.defaultAccount(for: r.id, anthropic: defaultAccount, openai: openaiDefault,
                                                                   providers: providerDefaults, kinds: kinds)
        }
        for id in ModelSources.ids {
            sourceTitles[id] = ModelSources.title(id)
            if ModelSources.isGateway(id), ModelSources.isPublished(id) { gatewaySources.append(id) }
            if ModelSources.isKeyless(id) { keylessSources.append(id) }
            if let m = ModelSources.defaultModel(id) { sourceModels[id] = m }
        }
        for kind in AgentKind.published where kind != .none {
            guard let r = kind.recipe else { continue }
            agentTitles[r.id] = r.title
            // The built-in three: Claude Code and pi take Anthropic accounts, Codex OpenAI's; a recipe agent its sources.
            let srcs = (AgentCredentials.sources(r.id) ?? (r.id == "codex" ? ["openai"] : ["anthropic"])).filter(ModelSources.isPublished)
            for s in srcs where !ModelSources.isKeyless(s) { providerTools[s, default: []].append(r.id) }
        }
        // 629: a provider is listed when a published tool uses it or a key of it is already here (an unpublished
        // gateway's existing key keeps its card; a new one is not offered).
        let held = Set(accounts.compactMap(\.provider))
        providers = ["anthropic", "openai"] + ModelSources.keyed.filter {
            $0 != "anthropic" && $0 != "openai" && ((ModelSources.isPublished($0) && providerTools[$0] != nil) || held.contains($0))
        }
        // Anthropic's and OpenAI's keys are checked by Dozable itself; another provider's only when providers.json says how.
        uncheckedProviders = ModelSources.keyed.filter { $0 != "anthropic" && $0 != "openai" && KeyProviders.provider($0)?.check == nil }
        let listed = providers
        for kind in AgentKind.allCases where kind != .none {
            guard let r = kind.recipe else { continue }
            let srcs = Set(AgentCredentials.sources(r.id) ?? (r.id == "codex" ? ["openai"] : ["anthropic"]))
            let mine = listed.filter { srcs.contains($0) }
            guard !mine.isEmpty else { continue }
            toolProviders[r.id] = mine
            toolTitles[r.id] = r.title
        }
    }
}

public struct WebMetricsRow: Codable, Equatable, Sendable {
    public var action: String
    public var kind: String
    public var count: Int
    public var failed: Int
    public var medianMs: Double?
    public var p90Ms: Double?
    public var minMs: Double?
    public var maxMs: Double?

    public init(_ r: MetricsSummaryRow) {
        action = r.action
        kind = r.kind.rawValue
        count = r.count
        failed = r.failed
        medianMs = r.medianMs
        p90Ms = r.p90Ms
        minMs = r.minMs
        maxMs = r.maxMs
    }
}

public struct WebMetrics: Codable, Equatable, Sendable {
    public var available: Bool
    public var runs: Int
    public var rows: Int
    public var sessions: Int
    public var networkMinutes: Int
    public var summary: [WebMetricsRow]
}

public struct WebDoctorCheck: Codable, Equatable, Sendable {
    public var check: String
    /// `ok`, `warn`, `fail`.
    public var status: String
    public var detail: String

    public init(check: String, status: String, detail: String) {
        self.check = check
        self.status = status
        self.detail = detail
    }
}

/// One line of the activity feed: a host event (phase, timed step, note, progress) or the UI's own
/// note (the host came or went).
public struct WebActivity: Codable, Equatable, Sendable {
    public var seq: Int
    public var time: Date
    public var kind: String
    public var sandbox: String?
    public var text: String
    public var phase: String?
    public var milliseconds: Double?

    public init(seq: Int, _ e: HostEvent) {
        self.seq = seq
        time = e.time
        kind = e.kind.rawValue
        sandbox = e.sandbox
        // The feed shows the sandbox in its own column: drop `line`'s "name: " prefix.
        let line = e.line
        if let s = e.sandbox, line.hasPrefix(s + ": ") { text = String(line.dropFirst(s.count + 2)) } else { text = line }
        phase = e.phase
        milliseconds = e.milliseconds
    }

    public init(seq: Int, time: Date = Date(), kind: String, text: String) {
        self.seq = seq
        self.time = time
        self.kind = kind
        self.text = text
    }
}

/// `GET /api/v1/session`, and the bootstrap's answer.
/// 605: the event stream's first event. `script`/`style`: this build's hashed page files — a page whose
/// own differ was loaded from an older (or newer) doz ui, and offers a reload.
public struct WebHello: Codable, Equatable, Sendable {
    public var serverRun: String
    public var version: String
    public var script: String?
    public var style: String?
}

public struct WebSessionInfo: Codable, Equatable, Sendable {
    public var csrf: String
    public var expiresAt: Date
    public var serverRun: String
    public var store: String
    public var version: String
    /// 617: the Mac user's home (and its resolved spelling) — the page shows a path under it as `~/…`
    /// (`core/paths.js`; `DisplayPath`). Display only: every path field stays absolute.
    public var homes: [String] = []
    /// 606: doz serve — what this browser is and may do (nil on doz ui).
    public var serve: WebServeSessionInfo? = nil
    /// 611: this build has Dozable's own ChatGPT sign-in (a public build does not: the page never offers it).
    public var chatgptSignIn: Bool = true
    /// 667: this doz can give a sandbox sound (it carries the sound kernel): New sandbox offers Sound.
    public var sound: Bool = false
    /// 611: a newer doz (the banner), or one an automatic update installed that this doz ui is older than.
    public var update: WebUpdateNotice? = nil
    /// This build has the sign-up (an official build): the setup wizard offers Stay in touch. Else the page shows
    /// `signupPage` (the website's form) instead.
    public var signup: Bool = false
    public var signupPage: String = Usage.signupPage
    /// The setup wizard's Usage statistics step — an official build only (nil: the step is not shown; an open build
    /// sends nothing).
    public var usageStats: WebUsageStats? = nil
}

/// The setup wizard's Usage statistics step, projected field by field from `UsageStatsStep`.
public struct WebUsageStats: Codable, Equatable, Sendable {
    /// What applies now — the switch starts here.
    public var on: Bool
    /// Why the page shows it read-only (DO_NOT_TRACK, the variable, doz ui's command line); nil: the person decides.
    public var fixed: String?
    /// The settings key the step saves through `POST /api/v1/settings`.
    public var key: String
    /// The step's text — the same sentence `doz onboard` prints.
    public var summary: String
    public var showCommand: String
    public var privacyPage: String

    public init(_ step: UsageStatsStep) {
        on = step.on
        fixed = step.fixed
        key = SettingKey.sendUsageStats
        summary = UsageStatsStep.summary
        showCommand = UsageStatsStep.showCommand
        privacyPage = Usage.privacyPage
    }
}

/// 611: the dashboard's update banner — from the last check doz ui (or a command) made; never a network call per page.
public struct WebUpdateNotice: Codable, Equatable, Sendable {
    /// "available" (a newer doz: `version`, `command`, `notes`) · "installed" (restart to apply: `command`)
    public var kind: String
    public var version: String
    public var command: String
    public var notes: String?
    public var text: String

    /// 714: the version an update is judged against — the doz INSTALLED now when it is newer than this dashboard's own
    /// (an upgrade this dashboard has not restarted into yet), else its own. So nothing older than or equal to what is
    /// installed is ever offered, and a restart the installed build is waiting for is the dashboard's, not an update's.
    public static func current(own: String, installed: String?) -> String {
        guard let installed, WebVersion.compare(installed, own) == .orderedDescending else { return own }
        return installed
    }
}

/// 647: the sidebar's status card's Check for updates — a check the person asked for (`POST /api/v1/updates/check`):
/// the feed asked now (past the CDN's copy), its verdict, and the banner's notice as it then reads.
public struct WebUpdateCheck: Codable, Equatable, Sendable {
    /// This doz ui's version.
    public var current: String
    /// When it was asked.
    public var checkedAt: Date
    /// Why this doz does not look for updates (a development build, `updates.mode` off …) — then nothing was asked.
    public var disabled: String?
    /// The feed could not be reached (the last one is kept).
    public var offline: Bool
    /// The feed was ignored or had entries that did not verify.
    public var problem: String?
    /// A newer doz, or one an automatic update installed (nil: this doz is the newest on its channel).
    public var update: WebUpdateNotice?

    /// The request body: an empty object, nothing else.
    public static func decodeRequest(_ body: Data) throws {
        guard let obj = try? JSONSerialization.jsonObject(with: body), let d = obj as? [String: Any], d.isEmpty else {
            throw WebAction.Invalid("the body must be {}")
        }
    }
}

/// 606: a doz serve page's own facts: this device, how it arrived, the Mac it is on.
public struct WebServeSessionInfo: Codable, Equatable, Sendable {
    /// remote (always, on doz serve)
    public var exposure: String
    /// The request arrived over https at a trusted proxy.
    public var secure: Bool
    /// Keys and tokens may be typed here (https through a trusted proxy, and ui.allow_secret_entry).
    public var secretsAllowed: Bool
    /// The Mac's name (`<LocalHostName>`), for the page's title.
    public var mac: String?
    public var device: WebDeviceView
}

/// 606: `GET /api/v1/serve` — the dashboard for the other browsers, as the asking page (or the Mac) sees it.
public struct WebServeStatus: Codable, Equatable, Sendable {
    /// running · stopped (doz ui, when no doz serve runs)
    public var state: String
    /// Where browsers reach it: the Mac's names and addresses, and the configured public origins.
    public var origins: [String]
    public var publicOrigins: [String]
    public var port: Int?
    public var bind: String?
    public var devices: Int
    public var openInvites: Int?
    public var advertised: String?
    /// rc.2: the running doz serve's process, since when, its build, whether it was started detached (`--detach`),
    /// its log (detached), and the app macOS attributes it to (Local Network privacy asks on that app's behalf).
    public var pid: Int? = nil
    public var since: Date? = nil
    public var version: String? = nil
    public var detached: Bool? = nil
    public var log: String? = nil
    public var responsibleApp: String? = nil

    public init(state: String, origins: [String], publicOrigins: [String], port: Int?, bind: String?, devices: Int, openInvites: Int?,
                advertised: String?) {
        self.state = state; self.origins = origins; self.publicOrigins = publicOrigins; self.port = port; self.bind = bind
        self.devices = devices; self.openInvites = openInvites; self.advertised = advertised
    }
}

/// 606: `GET /api/v1/serve/devices` — the devices and the recent remote activity.
public struct WebServeDevices: Codable, Equatable, Sendable {
    public var running: Bool
    public var devices: [WebDeviceView]
    public var activity: [WebAuditEntry]

    public init(running: Bool, devices: [WebDeviceView], activity: [WebAuditEntry]) {
        self.running = running; self.devices = devices; self.activity = activity
    }
}

// MARK: workspaces and Agents / Bots — the dashboard's reads (WebWorkspaces.swift)

/// `GET /api/v1/workspaces` and `GET /api/v1/loose`: the workspaces (none for `/loose`) and the loose agents. `hidden`: how
/// many rows placed on this Mac were left out for this browser (another computer while `serve.mac_sessions` is off).
public struct WebWorkspaceListing: Codable, Equatable, Sendable {
    public var workspaces: [WebWorkspaceRow]
    public var loose: [WebLooseAgent]
    public var hidden: Int

    public init(workspaces: [WebWorkspaceRow], loose: [WebLooseAgent], hidden: Int = 0) {
        self.workspaces = workspaces; self.loose = loose; self.hidden = hidden
    }

    public init(_ l: WorkspaceListing) {
        self.init(workspaces: l.workspaces.map(WebWorkspaceRow.init), loose: l.loose.map(WebLooseAgent.init))
    }
}

public struct WebWorkspaceRow: Codable, Equatable, Sendable {
    public var name: String
    /// `WorkspaceState`'s raw value (`setting-up`), and as a person reads it (`setting up`).
    public var state: String
    public var words: String
    public var driver: String
    public var agents: Int
    public var room: String?
    public var manager: WebWorkspaceManager?
    /// The agents working now, by name (nil: not known — no daemon, or left out for this browser).
    public var working: [String]?
    public var folders: [String]
    /// The places of its agents that have not ended (`wsa`, `@mac/wsu`) — a sandbox's or a session's page finds its workspace
    /// here. Another computer that may not see this Mac's sessions gets none of `@mac/…` (`WebWorkspaceReads.forBrowser`).
    public var places: [String]
    /// The space file that made it and whether it is up (nil: made without one) — Home and the sidebar draw its picture
    /// from it (the page reads the file itself, under its own route's rules), or a plain tile with none.
    public var space: WorkspaceRowSpace?
    /// When its log's last line was written (nil: none, or left out for this browser — `WebWorkspaceReads.forBrowser`): the
    /// Workspaces page's "last activity".
    public var lastAt: Date?
    /// 792: its workspace group (the sidebar draws the members under it).
    public var group: String?

    public init(_ r: WorkspaceRow) {
        group = r.group
        name = r.name; state = r.state; words = WorkspaceState(rawValue: r.state)?.words ?? r.state; driver = r.driver; agents = r.agents
        room = r.room; manager = r.manager.map(WebWorkspaceManager.init); working = r.working; folders = r.folders ?? []
        places = r.places ?? []; space = r.space; lastAt = r.lastAt
    }
}

/// A workspace's manager: `mira (fenced)`, or `otto (unfenced · acts as you)` — `actsAsYou` is said wherever it shows.
public struct WebWorkspaceManager: Codable, Equatable, Sendable {
    public var bot: String
    public var isolation: String
    public var actsAsYou: Bool
    public var state: String
    public var words: String

    public init(_ m: WorkspaceManagerRow) {
        bot = m.bot; isolation = m.isolation; actsAsYou = m.actsAsYou; state = m.state; words = m.words
    }
}

/// A sandbox or a session on this Mac in no workspace.
public struct WebLooseAgent: Codable, Equatable, Sendable {
    /// As a person types it: the sandbox's name, or `@mac/SESSION`.
    public var name: String
    /// `sandbox` or `mac`.
    public var kind: String
    public var state: String

    public init(_ a: LooseAgent) { name = a.name; kind = a.kind; state = a.state }
    /// The session's name for one on this Mac (nil: a sandbox).
    public var macSession: String? { kind == "mac" && name.hasPrefix(MacPlace.name + "/") ? String(name.dropFirst(MacPlace.name.count + 1)) : nil }
}

/// `GET /api/v1/workspaces/{w}`: the workspace as `doz workspace show` reads it — never the brief's text.
public struct WebWorkspaceDetail: Codable, Equatable, Sendable {
    public var name: String
    public var state: String
    public var words: String
    public var driver: String
    public var createdAt: Date
    /// The brief's size and its references' count (never its text).
    public var briefBytes: Int
    public var refs: Int
    public var folders: [WebWorkspaceFolder]
    public var rooms: [WebWorkspaceRoom]
    public var agents: [WebWorkspaceAgent]
    public var notes: [String]
    public var finishedAt: Date?
    public var archivedAt: Date?
    /// When the work started (nil: setting up), and the network preset its agents get by default (nil: locked).
    public var startedAt: Date?
    public var network: String?
    /// The sites its agents reach on top of that preset (`defaults.sites` — a space file's `network.allow`; nil: none).
    public var sites: [String]?
    /// New workers' default isolation (`defaults.isolation`; nil: fenced).
    public var workerIsolation: String?
    /// Its No-fence Claude Code workers start with their permissions bypassed (`defaults.workerBypass`; nil: off). Shown,
    /// never changed here: `doz workspace edit W --worker-bypass on|off`. Additive.
    public var workerBypass: Bool?
    /// While it is setting up: what its start would refuse now, each with its fix and the New workspace wizard's step
    /// (`workspace-show`'s `gaps` — a look, never the keychain). nil otherwise.
    public var gaps: [WebWorkspacePlan.Gap]?
    public var hidden: Int
    /// Made by a space file: "Defined by FILE", up or down (its run), and the brief's file — its path shown like a
    /// folder's. Additive; nil for any other workspace.
    public var space: WebWorkspaceSpace?
    /// FEEDS: the last day's critical notices of its feeds (Needs you). Additive; nil when none.
    public var needsYou: [FeedNeedsYou]?

    public init(_ d: WorkspaceDetail) {
        name = d.name; state = d.state; words = WorkspaceState(rawValue: d.state)?.words ?? d.state; driver = d.driver; createdAt = d.createdAt
        briefBytes = d.brief.bytes; refs = d.brief.refs.count
        folders = d.folders.map { WebWorkspaceFolder(path: $0.path, mode: $0.mode, main: $0.main) }
        rooms = d.rooms.map { WebWorkspaceRoom(label: $0.label, room: $0.chatRoom, main: $0.main, owned: $0.owned, goneAt: $0.goneAt) }
        agents = d.agents.map(WebWorkspaceAgent.init)
        notes = d.notes ?? []
        finishedAt = d.flags.finishedAt; archivedAt = d.flags.archivedAt
        startedAt = d.flags.startedAt; network = d.defaults.network; sites = (d.defaults.sites ?? []).isEmpty ? nil : d.defaults.sites
        workerIsolation = d.defaults.isolation
        workerBypass = d.defaults.workerBypass == true ? true : nil
        gaps = d.gaps.map { $0.map { WebWorkspacePlan.Gap(item: $0.item, why: $0.why, fix: $0.fix, step: WebWorkspacePlan.step($0.item)) } }
        hidden = 0
        space = d.space.map(WebWorkspaceSpace.init)
        needsYou = d.needsYou
    }
}

/// A space workspace's line on its page: the file that defines it and whether it is up.
public struct WebWorkspaceSpace: Codable, Equatable, Sendable {
    public var file: String
    public var up: Bool
    public var run: String?
    public var runSince: Date?
    public var brief: String?
    public var briefPath: String?
    public init(_ s: SpaceShown) {
        file = s.file; up = s.up; run = s.run; runSince = s.runSince; brief = s.brief; briefPath = s.briefShownPath
    }
}

public struct WebWorkspaceFolder: Codable, Equatable, Sendable {
    public var path: String
    public var mode: String
    public var main: Bool
}

/// A room of the workspace: its short label (`review`) and the chat server's room (`launch-video-review`).
public struct WebWorkspaceRoom: Codable, Equatable, Sendable {
    public var label: String
    public var room: String
    public var main: Bool
    /// The workspace made it (nil: not recorded yet) and when it was removed for good (its tombstone in the room index).
    public var owned: Bool? = nil
    public var goneAt: Date? = nil
}

public struct WebWorkspaceAgent: Codable, Equatable, Sendable {
    public var name: String
    public var role: String
    /// As a person types it: `wsa`, `@mac/wsu`, or where it runs elsewhere.
    public var place: String
    /// Where it is: `sandbox`, `mac` or `elsewhere`, and the sandbox's or the session's name.
    public var kind: String
    public var sandbox: String?
    public var session: String?
    public var state: String
    public var activity: String?
    public var bot: String?
    public var isolation: String?
    public var actsAsYou: Bool
    public var task: String?
    /// What isolates a worker, as a person reads it (`proxy · placeholders · guard`; nil: not a worker).
    public var control: String?
    /// Who brought it in (`you`, `doz`; nil: an older daemon) and when.
    public var startedBy: String?
    public var startedAt: Date
    /// 790a: kept running — `{state, total, lastExit, lastRestartAt, nextAt, stoppedWhy, …}` (nil: not kept).
    public var keep: MacKeepRow?
    /// 790b: left in an older login; its start-at-login consent.
    public var oldLogin: Bool?
    public var consentNeeded: Bool?
    public var consent: StartConsent.Record?
    public var consentQuestion: String?
    public var consentCommand: String?
    /// Its session's own command line bypasses its permissions (an agent on this Mac) — marked as on This Mac. Additive.
    public var bypassed: Bool?

    public init(_ a: WorkspaceAgentRow) {
        keep = a.keep
        bypassed = a.bypassed
        oldLogin = a.oldLogin; consentNeeded = a.consentNeeded; consent = a.consent
        consentQuestion = a.consentQuestion; consentCommand = a.consentCommand
        name = a.name; role = a.role; place = a.place; state = a.state; activity = a.activity; bot = a.bot; isolation = a.isolation
        actsAsYou = a.actsAsYou == true; task = a.task; control = a.control; startedBy = a.startedBy; startedAt = a.startedAt
        if a.place.hasPrefix(MacPlace.name + "/") {
            kind = "mac"; session = String(a.place.dropFirst(MacPlace.name.count + 1))
        } else if a.state == "elsewhere" || !WebRoute.isSandboxName(a.place) {
            kind = "elsewhere"
        } else {
            // A worker sharing a sandbox runs in a session of its own there.
            kind = "sandbox"; sandbox = a.place; session = a.session.flatMap { WebRoute.isSessionName($0) ? $0 : nil }
        }
    }
}

/// `GET /api/v1/workspaces/{w}/brief`: the brief as `doz workspace show W --brief` gives it — its text, references, size,
/// when it was last edited, and its sha256 (what an edit sends back as `ifBrief`, so a change since is refused).
public struct WebWorkspaceBrief: Codable, Equatable, Sendable {
    public var text: String
    public var refs: [String]
    public var bytes: Int
    public var updatedAt: Date
    public var sha256: String
    /// A space workspace's brief is its file (`BRIEF.md`, from the space file): its name and where an edit is saved. Additive.
    public var file: String?
    public var savesTo: String?

    public init(_ d: WorkspaceDetail) {
        text = d.briefText ?? ""; refs = d.brief.refs; bytes = d.brief.bytes; updatedAt = d.brief.updatedAt; sha256 = d.brief.sha256
        file = d.space?.brief; savesTo = d.space?.briefShownPath
    }
}

/// `GET /api/v1/workspaces/{w}/log`: the workspace's log as a person reads it — each line's words are the CLI's
/// (`WorkspaceLogEntry.sentence`). Never a hash, a fingerprint, a place key or a size field; at most the newest 500
/// (`more`: older ones were left out); `hidden`: lines about this Mac's sessions left out for this browser.
public struct WebWorkspaceLog: Codable, Equatable, Sendable {
    public var lines: [WebWorkspaceLogLine]
    public var more: Bool
    public var hidden: Int

    public static let maximumLines = 500

    public init(lines: [WebWorkspaceLogLine], more: Bool, hidden: Int) { self.lines = lines; self.more = more; self.hidden = hidden }

    /// The projection: `macAllowed` false (another computer while `serve.mac_sessions` is off) leaves out every line about
    /// a session on this Mac and counts it.
    public init(_ entries: [WorkspaceLogEntry], macAllowed: Bool) {
        var kept = entries
        var hidden = 0
        if !macAllowed {
            kept = entries.filter { !Self.aboutThisMac($0) }
            hidden = entries.count - kept.count
        }
        let more = kept.count > Self.maximumLines
        self.init(lines: kept.suffix(Self.maximumLines).map(WebWorkspaceLogLine.init), more: more, hidden: hidden)
    }

    static func aboutThisMac(_ e: WorkspaceLogEntry) -> Bool {
        e.place?.hasPrefix("mac:") == true || e.sentence.contains(MacPlace.name) || e.sentence.contains("mac:")
    }
}

public struct WebWorkspaceLogLine: Codable, Equatable, Sendable {
    public var at: Date
    /// `you` or `doz` (the page shows "you" as the person's chat name).
    public var by: String
    public var action: String
    /// The room it belongs to (nil: the main room's), and the agent it is about.
    public var room: String?
    public var agent: String?
    public var text: String

    public init(_ e: WorkspaceLogEntry) {
        at = e.at; by = e.by; action = e.action; room = e.room; agent = e.agent; text = e.sentence
    }
}

/// `GET /api/v1/bots`: the Agents / Bots, as `doz bot ls` lists them.
public struct WebBotListing: Codable, Equatable, Sendable {
    public var bots: [WebBotRow]
    public init(_ l: BotListing) { bots = l.bots.map(WebBotRow.init) }
}

public struct WebBotRow: Codable, Equatable, Sendable {
    public var name: String
    /// The agent program (`claude-code`, `codex`, …) and its model.
    public var agent: String
    public var model: String?
    public var isolation: String
    public var kind: String
    /// How the chat server reaches it: `inbox`, `poll` or `webhook`.
    public var deliver: String
    public var inChat: Bool
    public var manages: [String]
    public var running: String?
    public var worksIn: String?
    public var retiredAt: Date?
    /// Its avatar and account (additive; nil from an older daemon).
    public var avatar: String?
    public var account: String?
    /// Who keeps its token — `dozable`, `elsewhere` or `none` (nil from an older daemon). Never a fingerprint here, never the
    /// token.
    public var keeper: String?

    public init(_ b: BotRow) {
        name = b.name; agent = b.agent; model = b.model; isolation = b.isolation; kind = b.kind; deliver = b.deliver; inChat = b.inChat
        manages = b.manages; running = b.running; worksIn = b.worksIn; retiredAt = b.retiredAt
        avatar = b.avatar; account = b.account; keeper = b.tokenKeeper.flatMap { BotTokenState.keepers.contains($0) ? $0 : nil }
    }
}

/// `GET /api/v1/bots/{name}`: one Agent / Bot, as `doz bot show NAME --instructions` says it — field by field. Who (its name,
/// avatar, when made, its origin and kind in chat), what (agent program, model, account, skills, the instructions' text and
/// size), where (isolation, its ceiling read only, "acts as you", the workspaces it manages or works in, where it runs now),
/// how (delivery and its webhook entry's name) and its key's state: who keeps it and a fingerprint of at most 12 hex — never
/// the token, never a hash of the instructions.
public struct WebBotDetail: Codable, Equatable, Sendable {
    // who
    public var name: String
    public var avatar: String?
    public var createdAt: Date
    /// `new` or `adopted`.
    public var origin: String
    /// Its kind in chat (`claude-session`, `agent`, …) and whether it is a participant now.
    public var kind: String
    public var inChat: Bool
    // what
    public var agent: String
    public var model: String?
    public var account: String?
    public var skills: [String]
    /// The instructions' text (your prose, shown to every browser that may read) and size; nil: none.
    public var instructions: String?
    public var instructionsBytes: Int?
    public var instructionsUpdatedAt: Date?
    // where
    public var isolation: String
    /// Its isolation ceiling (`fenced` or `vm`: never unfenced), read only.
    public var ceiling: String?
    /// Its ceiling, per permission (`ask` or `never`; `doz bot ceiling`), and its role in each workspace (the workspace's
    /// record gives it) — read only.
    public var ceilingAnswers: [String: String]
    public var roles: [String: String]
    public var actsAsYou: Bool
    public var workspaces: [String]
    public var manages: [String]
    public var running: String?
    public var worksIn: String?
    // how
    public var deliver: String
    public var webhookEntry: String?
    /// The Claude Code session an inbox reaches (a session on this Mac — `WebBotReads.forBrowser`).
    public var session: String?
    // its key
    /// `dozable`, `elsewhere` or `none`.
    public var keeper: String
    /// 12 hex of its SHA-256 at most (nil: none, or not that shape).
    public var fingerprint: String?
    public var keptSince: Date
    public var retiredAt: Date?
    public var notes: [String]

    public init(_ d: BotDetail) {
        name = d.name; avatar = d.avatar; createdAt = d.createdAt; origin = d.origin; kind = d.kind; inChat = d.inChat
        agent = d.agent; model = d.model; account = d.account; skills = d.skills
        instructions = d.instructions == nil ? nil : d.instructionsText
        instructionsBytes = d.instructions?.bytes; instructionsUpdatedAt = d.instructions?.updatedAt
        isolation = d.isolation.default; ceiling = d.isolation.ceiling; actsAsYou = d.isolation.default == "unfenced"
        ceilingAnswers = (d.ceilingAnswers ?? [:]).filter { GrantPermissions.isKnown($0.key) && ($0.value == "ask" || $0.value == "never") }
        roles = d.roles ?? [:]
        workspaces = d.workspaces; manages = d.manages; running = d.running; worksIn = d.worksIn
        deliver = d.deliver; webhookEntry = d.webhookEntry; session = d.session
        keeper = BotTokenState.keepers.contains(d.token.keeper) ? d.token.keeper : "none"
        fingerprint = d.token.fingerprint.flatMap(Self.fingerprint)
        keptSince = d.token.at; retiredAt = d.retiredAt; notes = d.notes ?? []
    }

    /// A fingerprint as shown: 1–12 lower-case hex, else nothing.
    static func fingerprint(_ s: String) -> String? {
        (1...12).contains(s.count) && s.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) ? s : nil
    }
}
