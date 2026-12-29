import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost
import DozableTUI

/// `doz` — Dozable's command-line tool: pausable Linux sandboxes on a Mac (585). Every command is a thin client of the store's
/// host (`doz host`), which the first command that needs it starts and which exits when nothing
/// has run for a while; read-only commands answer from the store when no host is running.
public struct DozableCommand: AsyncParsableCommand {
    /// The release this build ships as — the package's semver tag. 598: a release build (`make
    /// release`, what Homebrew installs) carries it as `libexec/doz/VERSION` beside the executable,
    /// written from the tag it is built for, so it can never drift from the tag again (this constant
    /// was left behind at 0.5.0 through v0.7.0, and at 0.10.0 through v0.11.0). A build without that
    /// file reports `builtVersion` — since 602 only `swift build`/`swift run` and the tests do: `make cli` and
    /// `make install-cli` stamp the repo's `VERSION` beside the binary as a release does. The host and `doctor`
    /// compare it to the running host's.
    public static let builtVersion = "0.23.1"
    public static let version: String = testVersion(ProcessInfo.processInfo.environment["DOZ_TEST_VERSION"])
        ?? ReleaseStamp.read() ?? builtVersion

    /// 594 W18: a TEST seam — `DOZ_TEST_VERSION` stamps this process (and the host it starts, which
    /// inherits the environment) as another build, so the host-watch probe can put "a host of another
    /// build" in front of a page. Only a plain version string (≤ 40 of `0-9A-Za-z.+-`); anything else
    /// is ignored.
    static func testVersion(_ v: String?) -> String? {
        guard let v, !v.isEmpty, v.count <= 40,
              v.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || ".+-".unicodeScalars.contains($0) }) else { return nil }
        return v
    }

    public static let configuration = CommandConfiguration(
        commandName: "doz",
        abstract: "Dozable — fast, suspendable micro-VMs for your Mac: pause in a millisecond, hibernate to disk, wake in a third of a second.",
        discussion: """
        Start here — make a workspace (agents working on a brief, in your folders):
          doz workspace new NAME --brief "…" --folder PATH [--worker "TASK"]
          doz workspace state NAME                 see it: each agent's condition
          doz worker add NAME --task "TASK"        add a helper to a started workspace
        One sandbox on its own (a small Linux machine): doz create NAME, or doz new.

        A coding agent running doz for someone: doz skill show doz (the skill to load), and this version's manual, \
        carried inside doz — doz docs (offline; doz docs letting-another-agent-drive: --json, exit codes, --yes, and what \
        to ask the person first). Online, this version's only: \(EmbeddedManual.url(version: version))

        Lifecycle (aliases in brackets): start [cold-boot] · pause [suspend] · resume · sleep · \
        hibernate · wake · shutdown · reset · rm. `doz new` makes a sandbox with every default \
        and attaches; `doz up NAME` creates, starts or wakes, and attaches. Every command takes --json and --store (or $DOZ_STORE).

        Exit codes: 0 ok · 1 failed · 2 not found (only that) · 3 not possible now · 4 already exists · \
        5 not confirmed · 6 daemon unavailable · 7 not implemented yet · 8 limited · 9 not permitted (an agent's request) · \
        64 usage · 65 an invalid document or value · 75 partly done · 124 timed out. exec, run and attach exit with the \
        program's own code, and 125 when doz itself fails. The table, with the error codes --json carries: doz help exit-codes [--json].
        """,
        version: version,
        subcommands: setup + [
            New.self] + tryCommands + [SearchCommand.self, RecipeCommand.self, ModelsCommand.self, GuideCommand.self, Create.self, Up.self, Down.self, Start.self, Pause.self, Resume.self, SleepCommand.self, Hibernate.self, Wake.self,
            Shutdown.self, Reset.self, Remove.self, Rename.self,
            List.self, Inspect.self, Sessions.self, Attach.self, Run.self, Hold.self, Unhold.self, Exec.self, GetCommand.self, PutCommand.self, CpCommand.self, FilesCommand.self,
            ImageCommand.self, BaseCommand.self, BuilderCommand.self, ResourcesCommand.self, TemplateCommand.self, Duplicate.self, PointCommand.self, NetCommand.self, KeyCommand.self, AccountCommand.self, AccessCommand.self, ToolsCommand.self, DotfilesCommand.self, IgnoreCommand.self, PortsCommand.self, OpenCommand.self,
            MetricsCommand.self, TimelineCommand.self, Doctor.self, HostCommand.self, Events.self, Console.self, UICommand.self, ServeCommand.self, ConfigCommand.self,
            TelemetryCommand.self, SignupCommand.self, UpdateCommand.self, AppCommand.self, Uninstall.self, Nuke.self, Inventory.self,
            ChatCommand.self, WorkspaceCommand.self, WorkspaceGroupCommand.self, HelperCommand.self, SpaceCommand.self, ServiceCommand.self, ScheduleCommand.self, BotCommand.self, WorkerCommand.self, SkillCommand.self, DocsCommand.self, PermissionsCommand.self, WhyCommand.self, GrantCommand.self,
            DebugCommand.self,
        ]
    )

    /// 675: the setup wizards (`doz onboard`, `doz init`) and `doz try` — not compiled into the helper build, which an app
    /// drives over host.sock (`HelperBuild.swift` answers those names with what the build leaves out).
    #if DOZ_HELPER_BUILD
    static let setup: [any ParsableCommand.Type] = [HelperLeftOut.Onboard.self, HelperLeftOut.Init.self]
    static let tryCommands: [any ParsableCommand.Type] = [HelperLeftOut.Try.self]
    #else
    static let setup: [any ParsableCommand.Type] = [Onboard.self, Init.self]
    static let tryCommands: [any ParsableCommand.Type] = [TryCommand.self]
    #endif

    public init() {}
}

/// 593: `--progress auto|plain`.
public enum ProgressFlag: String, ExpressibleByArgument, Sendable {
    case auto, plain
}

/// 637: `--color auto|always|never`.
extension ColourMode: ExpressibleByArgument {}

/// Options every command takes.
public struct GlobalOptions: ParsableArguments {
    @Option(name: .long, help: "The store directory (default $DOZ_STORE, else the settings' store.path, else ~/Library/Application Support/doz).")
    public var store: String?

    @Flag(name: .long, help: "Machine-readable output (JSON on stdout).")
    public var json = false

    @Flag(name: [.short, .long], help: "Print every progress step (by default an operation slower than a second shows only its main steps — downloading, unpacking, installing the agent, starting — and anything that fails).")
    public var verbose = false

    @Flag(name: [.short, .long], help: "Print no progress.")
    public var quiet = false

    @Option(name: .long, help: "How progress shows on a terminal: auto (animated: a spinner, download bars) or plain (one line per step). Default $DOZ_PROGRESS, else the settings' ui.progress. Not a terminal, --json or no colour: always plain.")
    public var progress: ProgressFlag?

    /// 637: colour — this command's; the lasting switch is the setting ui.color.
    @Option(name: .long, help: "Colour in the output: auto (on a terminal, unless NO_COLOR is set), always, or never. Default $DOZ_COLOR, else the settings' ui.color.")
    public var color: ColourMode?

    @Flag(name: .customLong("no-color"), help: "No colour (the same as --color never).")
    public var noColor = false

    /// dbt's spelling: this command only (the setting telemetry.send_anonymous_usage_stats is the lasting switch). Read
    /// by `DozableEntry` from the command line itself — before the command runs — and also accepted before the command.
    @Flag(name: .customLong("send-anonymous-usage-stats"), inversion: .prefixedNo,
          help: "Official builds: send anonymous usage statistics for this command, or not (--no-…). The lasting switch: the setting telemetry.send_anonymous_usage_stats; DO_NOT_TRACK=1 always turns them off. Builds from the open-source repository send nothing.")
    public var sendAnonymousUsageStats: Bool?

    public init() {}

    /// 637: the colour decision is made here, once, before the command runs (ArgumentParser validates an option group
    /// as it decodes it): `Terminal.current` is what every component and colour site reads.
    public func validate() throws {
        if noColor, let c = color, c != .never { throw ValidationError("--no-color and --color \(c.rawValue): one of them") }
        Terminal.configure(colour: colourMode(), json: json, quiet: quiet)
    }

    /// The terminal an attach draws its own screens on — the Ctrl-] menu, the frame, the not-running panel, the session
    /// picker: as `validate()` decides, except that `-q` silences only the attach's notes, never these screens' colours
    /// (Deckosaurus attaches its held tabs with `-q`, and every Dozable screen in them was drawn without colour).
    /// `--json`, `--color` / `--no-color`, `$DOZ_COLOR`, ui.color, `NO_COLOR` and `TERM=dumb` still decide.
    public func screenTerminal(_ settings: DozableSettings = DozableSettings.load(),
                               environment: [String: String] = ProcessInfo.processInfo.environment,
                               stdinTTY: Bool = isatty(STDIN_FILENO) == 1, stdoutTTY: Bool = isatty(STDOUT_FILENO) == 1) -> Terminal {
        Terminal.make(colour: colourMode(settings), json: json, quiet: false, environment: environment, stdinTTY: stdinTTY, stdoutTTY: stdoutTTY)
    }

    /// Before an attach takes the terminal: its screens' colours as `screenTerminal` says (a change only with `-q`).
    public func useScreenColours() {
        if quiet { Terminal.current = screenTerminal() }
    }

    /// `--no-color` / `--color`, else `$DOZ_COLOR`, else the setting ui.color, else auto (`NO_COLOR` then turns auto off).
    public func colourMode(_ settings: DozableSettings = DozableSettings.load()) -> ColourMode {
        let flag: TOMLValue? = noColor ? .string("never") : color.map { .string($0.rawValue) }
        if case .string(let s) = settings.resolve(SettingKey.color, flag: flag).value, let m = ColourMode(rawValue: s) { return m }
        return .auto
    }

    /// The progress rendering this command uses on stderr: animated only on a terminal, without --json, and with colour
    /// (the animation is drawn in it) — 637: colour as `Terminal` decides it for stderr, which NO_COLOR, --no-color and
    /// ui.color all turn off.
    public var progressMode: ProgressMode {
        guard isatty(STDERR_FILENO) == 1, !json, Terminal.current.colour(fd: STDERR_FILENO) else { return .plain }
        return DozableSettings.load().progressMode(flag: progress?.rawValue)
    }

    public var dozableStore: DozableStore {
        let s = DozableStore.resolve(store)
        TestSafety.checkStore(s.root)              // 611: a guarded test run never reaches the default store
        return s
    }
}

/// The CLI's exit codes: names for `ExitCodes` (DozableHost), the one published table — never a number of its own.
public enum DozableExit {
    public static let failed = ExitCodes.failed
    public static let notFound = ExitCodes.notFound
    public static let invalidPhase = ExitCodes.notPossibleNow
    public static let exists = ExitCodes.alreadyExists
    public static let declined = ExitCodes.notConfirmed
    public static let unavailable = ExitCodes.daemonUnavailable
    public static let notImplemented = ExitCodes.notImplemented
    /// `doz search` — supported, but not with what was asked (`--base alpine`).
    public static let limited = ExitCodes.limited
    /// A request made as an agent (`--as W/AGENT`) that its permissions do not allow. Never the owner's own.
    public static let notPermitted = ExitCodes.notPermitted
    public static let usage = ExitCodes.usage
    /// An invalid document or value (EX_DATAERR) — every `invalid` error.
    public static let invalid = ExitCodes.invalid
    /// Partly done: a retry does the rest.
    public static let partial = ExitCodes.partial
    /// exec — its --timeout passed (counted from when doz started), as GNU timeout's. A program's own 124 looks the
    /// same; `--json`'s `timedOut` tells them apart.
    public static let timedOut = ExitCodes.timedOut
    /// exec / run / attach: doz itself failed (the program's own codes pass through).
    public static let dozableFailed = ExitCodes.dozableFailed

    public static func code(for e: HostError) -> Int32 { ExitCodes.exit(for: e) }
    public static func code(forCode raw: String) -> Int32 { ExitCodes.exit(forCode: raw) }
}

// MARK: output

enum Out {
    static func stdout(_ s: String) { FileHandle.standardOutput.write(Data(s.utf8)) }
    static func stderr(_ s: String) { FileHandle.standardError.write(Data(s.utf8)) }

    static func json<T: Encodable>(_ v: T) {
        guard let d = try? HostWire.prettyEncoder.encode(v) else { return }
        FileHandle.standardOutput.write(d)
        stdout("\n")
    }

    static func jsonLine<T: Encodable>(_ v: T) {
        guard let d = try? HostWire.encoder.encode(v) else { return }
        FileHandle.standardOutput.write(d)
        stdout("\n")
    }

    /// An aligned table (the first row is the header).
    static func table(_ rows: [[String]], rightAligned: Set<Int> = []) -> String {
        guard let header = rows.first else { return "" }
        let widths = header.indices.map { c in rows.map { c < $0.count ? $0[c].count : 0 }.max() ?? 0 }
        var out = ""
        for row in rows {
            let cells = row.enumerated().map { c, s in
                rightAligned.contains(c) ? String(repeating: " ", count: widths[c] - s.count) + s
                                         : s.padding(toLength: widths[c], withPad: " ", startingAt: 0)
            }
            out += cells.joined(separator: "  ").replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) + "\n"
        }
        return out
    }

    static func phaseLabel(_ raw: String) -> String { Phase(rawValue: raw).map(PhaseName.label) ?? raw }

    /// "just now", "7 min ago", "2 h ago", "3 d ago".
    static func ago(_ d: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(d))
        if s < 45 { return "just now" }
        if s < 3600 { return "\(Int((s / 60).rounded())) min ago" }
        if s < 86_400 { return "\(Int((s / 3600).rounded())) h ago" }
        return "\(Int((s / 86_400).rounded())) d ago"
    }

    static func mib(_ m: UInt64) -> String { m == 0 ? "—" : m >= 1024 && m % 1024 == 0 ? "\(m / 1024) GiB" : "\(m) MiB" }
}

/// Fail the command: the message on stderr (or as JSON on stdout with --json), then the exit code.
func fail(_ e: HostError, _ g: GlobalOptions, code: Int32? = nil, fix: [String]? = nil) -> ExitCode {
    if g.json {
        Out.json(ErrorAnswer(e, exit: code, fix: fix))
    } else {
        Out.stderr("doz: \(e.message)\n" + (fix.map { "fix: \($0.joined(separator: " "))\n" } ?? ""))
    }
    return ExitCode(code ?? DozableExit.code(for: e))
}

/// Progress lines on stderr: held back for the first second, so a quick operation prints nothing
/// but its result; `-v` prints them all, `-q` none.
///
/// 593: on a terminal (and `ui.progress` animated) the same view as the web UI's boot view —
/// `ProgressTerminal`: a spinner on the step under way, a transfer's bar, the output's last lines,
/// finished lines above — ticking on its own timer while the request blocks. Elsewhere plain lines,
/// as before, plus each transfer's summary; the host's own lines (notes, phases) are kept as they were.
///
/// The hold ends at ONE second by the clock (`holdTimer`), not at the first event after it: a first
/// `doz exec` on an image never prepared printed nothing for 18 s and then everything at once — the
/// host's "not prepared" note and the first steps came in the first second and were held, and the
/// next event only came when the (then silent) image pull ended. `ProgressHoldTests` keeps it.
final class Progress: @unchecked Sendable {
    let verbose: Bool, quiet: Bool
    let started = Date()
    private let lock = NSLock()
    private var held: [String] = []
    private var flowing = false
    private var received = false
    private let view: ProgressTerminal
    private var timer: DispatchSourceTimer?
    private var holdTimer: DispatchSourceTimer?
    private var finished = false
    private let hold: TimeInterval
    private let write: @Sendable (String) -> Void
    private let measureWidth: Bool

    /// 594 W22: plain lines from the board (the view's own finished lines) rather than the host's
    /// per-event line, and nothing held back — `doz host stop`'s per-sandbox lines.
    private let boardLines: Bool

    convenience init(_ g: GlobalOptions, immediate: Bool = false) {
        self.init(mode: g.progressMode, verbose: g.verbose || immediate, quiet: g.quiet, boardLines: immediate)
    }

    /// `write` receives everything the view prints (stderr; a test's buffer), `hold` the seconds a
    /// quick operation stays silent.
    init(mode: ProgressMode, verbose: Bool, quiet: Bool, boardLines: Bool = false, hold: TimeInterval = 1,
         width: Int? = nil, write: @escaping @Sendable (String) -> Void = { Out.stderr($0) }) {
        self.verbose = verbose
        self.quiet = quiet
        self.boardLines = boardLines
        self.hold = hold
        self.write = write
        measureWidth = width == nil
        view = ProgressTerminal(mode: mode, color: true, plainPrefix: "  · ")
        // 617: the few steps a person cares about by default; every step with -v (plain mode shows them all).
        view.verbose = verbose
        if let width { view.width = width }
        guard !quiet, !verbose else { return }
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + hold)
        t.setEventHandler { [weak self] in self?.holdEnded() }
        t.resume()
        holdTimer = t
    }

    func handle(_ e: HostEvent) {
        guard !quiet else { return }
        lock.withLock {
            guard !finished else { return }
            received = true
            if measureWidth { view.width = Self.terminalWidth() }
            if view.mode == .animated { animated(e) } else { plain(e) }
        }
    }

    /// The first second is over: what was held is shown now, and an animated view starts ticking
    /// (a step under way gets its spinner) — whether or not another event has come.
    private func holdEnded() {
        lock.withLock {
            holdTimer = nil
            guard !finished, !flowing, received else { return }
            if measureWidth { view.width = Self.terminalWidth() }
            startFlowing()
        }
    }

    /// (lock held) Show what was held and, animated, start the tick.
    private func startFlowing() {
        flowing = true
        if view.mode == .animated {
            write(view.write(held.map { .raw($0) }))
            startTimer()
        } else {
            for l in held { write(l + "\n") }
        }
        held = []
    }

    private var holding: Bool { !(verbose || flowing || Date().timeIntervalSince(started) > hold) }

    /// stderr's width in columns (80 when it is not a terminal or does not say).
    static func terminalWidth() -> Int {
        var w = winsize()
        return ioctl(STDERR_FILENO, TIOCGWINSZ, &w) == 0 && w.ws_col > 0 ? Int(w.ws_col) : 80
    }

    /// Plain: the host's line per event as before; a started step, output and transfer ticks say
    /// nothing; a finished transfer says its summary.
    private func plain(_ e: HostEvent) {
        let finals = view.board.apply(e)
        if boardLines {
            emitLines(finals.map { view.format($0) })
            return
        }
        var lines: [String] = []
        switch e.kind {
        case .started, .output, .progress: break
        default: lines.append("  · " + e.line)
        }
        for f in finals { if case .transferDone = f { lines.append(view.format(f).replacingOccurrences(of: "\r\n", with: "")) } }
        emitLines(lines)
    }

    private func emitLines(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        if verbose || flowing { for l in lines { write(l + "\n") }; return }
        held += lines
        if !holding { startFlowing() }
    }

    /// Animated: nothing for the first second (a quick operation prints nothing but its result),
    /// then the view — finished lines and the live block — and a tick every 100 ms.
    private func animated(_ e: HostEvent) {
        let finals = view.board.apply(e)
        let host: [ProgressFinal] = switch e.kind {
        case .phase: [.raw("  · " + e.line)]
        default: []
        }
        let out = finals + host
        guard !holding else {
            held += out.map { view.format($0) }
            return
        }
        if !flowing { startFlowing() }
        write(view.write(out))
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .global())
        t.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard !self.finished else { return }
                if self.measureWidth { self.view.width = Self.terminalWidth() }
                self.write(self.view.tick())
            }
        }
        t.resume()
        timer = t
    }

    /// The request ended: nothing stays live on the terminal.
    func finish() {
        lock.withLock {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            holdTimer?.cancel()
            holdTimer = nil
            guard !quiet else { return }
            if view.mode == .animated, flowing { write(view.finish()) }
            else if view.mode == .plain {
                let s = view.finish()
                if !s.isEmpty, flowing || verbose { write(s.replacingOccurrences(of: "\r\n", with: "\n")) }
            }
        }
    }
}

/// The hidden `--as W/AGENT`: every request this command sends is made as that agent of workspace W would make it — it only
/// NARROWS (the daemon's gate decides each by the agent's permissions; an agent's request is never answered in-process). A
/// preview and test path on your own socket, never a boundary. Taken off the command line before it is parsed, and only with
/// a value naming a workspace and an agent (`W/AGENT`): `doz workspace adopt … --as NAME` keeps its own `--as`.
public enum ActAs {
    nonisolated(unsafe) public static var value: String? {
        didSet { HostClient.narrowTo = value }
    }

    /// `args` without `--as W/AGENT` (or `--as=W/AGENT`); the value is kept in `value`.
    public static func take(_ args: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--" { out += args[i...]; break }
            if a == "--as", i + 1 < args.count, args[i + 1].contains("/") { value = args[i + 1]; i += 2; continue }
            if a.hasPrefix("--as="), a.dropFirst(5).contains("/") { value = String(a.dropFirst(5)); i += 1; continue }
            out.append(a)
            i += 1
        }
        return out
    }
}

/// Send one request to the host (starting it when needed) and return the result.
func call(_ r: HostRequest, _ g: GlobalOptions, autostart: Bool = true) throws -> JSONValue {
    let m = try rawCall(r, g, autostart: autostart)
    if m.ok == true { return m.result ?? .null }
    throw fail(m.error ?? HostError(.failed, "the daemon gave no reason"), g)
}

/// W33 (owner, after an upgrade: `doz image ls` printed no STATUS — the host answering was still the
/// previous build): when this command talks to a host of ANOTHER build, say so once, on stderr, before
/// the answer — never on stdout (scripts read it), never with -q. The web UI says the same in a banner.
nonisolated(unsafe) private var hostBuildNoted = false
func noteHostBuild(_ g: GlobalOptions) {
    guard !hostBuildNoted, !g.quiet else { return }
    hostBuildNoted = true
    let store = g.dozableStore
    guard store.hostIsRunning(),
          let m = try? HostClient.request(.briefPing, store: store, autostart: false), m.ok == true,
          let st = try? (m.result ?? .null).decode(HostStatus.self), let line = hostBuildNote(host: st.version, this: DozableCommand.version)
    else { return }
    FileHandle.standardError.write(Data("note: \(line)\n".utf8))
}

/// The note for a host of `host`'s build seen by a doz of `this` build (nil: the same build).
func hostBuildNote(host: String, this: String) -> String? {
    guard host != this else { return nil }
    if SemVer.compare(host, this) == .orderedDescending {
        return "the doz daemon is \(host), newer than this doz (\(this)) — upgrade this doz (brew upgrade doz), or `doz daemon stop` "
            + "switches to \(this); sandboxes hibernate and wake"
    }
    return "the doz daemon is \(host) (this doz is \(this)) — `doz daemon stop` switches to \(this); sandboxes hibernate and wake"
}

/// The host's final message, whatever it says (a failure to REACH the host is thrown, printed).
func rawCall(_ r: HostRequest, _ g: GlobalOptions, autostart: Bool = true) throws -> HostMessage {
    // W33: a host of another build answers this command — said once, before the answer.
    if ![.ping, .hostStop].contains(r.op) { noteHostBuild(g) }
    let progress = Progress(g)
    defer { progress.finish() }
    do {
        var m = try HostClient.request(r, store: g.dozableStore, autostart: autostart) { progress.handle($0) }
        // A daemon of another protocol (before or after the folder rename) refuses the request: say which build runs and
        // what to do. `ping` is answered whatever the protocol, so the daemon's own version can be named.
        if m.ok != true, m.error?.code == .version {
            let running = (try? HostClient.request(.briefPing, store: g.dozableStore, autostart: false))
                .flatMap { try? ($0.result ?? .null).decode(HostStatus.self) }?.version
            m.error = HostError(.version, HostProtocol.skewMessage(daemon: running, this: DozableCommand.version))
        }
        return m
    } catch let e as HostError {
        throw fail(e, g)
    } catch {
        throw fail(HostError(.unavailable, error.localizedDescription), g)
    }
}

/// A read-only request: through the host when one runs (or when the store needs the recovery only
/// a host does), else answered from the store in this process — so looking never starts a daemon.
func query(_ r: HostRequest, _ g: GlobalOptions) async throws -> JSONValue {
    let m = try await queryMessage(r, g)
    if m.ok == true { return m.result ?? .null }
    throw fail(m.error ?? HostError(.failed, "no reason"), g)
}

/// `query`'s answer as it came — a refusal not yet printed, for a command that words its own (`doz agent show`).
func queryMessage(_ r: HostRequest, _ g: GlobalOptions) async throws -> HostMessage {
    let store = g.dozableStore
    // An agent's request is decided by the daemon only (`--as`).
    if store.hostIsRunning() || !store.needsRecovery().isEmpty || ActAs.value != nil {
        return try rawCall(r, g)
    }
    let core = HostCore(store: store, readOnly: true, version: DozableCommand.version)
    await core.load()
    return await core.handle(r)
}

func decode<T: Decodable>(_ v: JSONValue, _ t: T.Type, _ g: GlobalOptions) throws -> T {
    do { return try v.decode(T.self) } catch {
        throw fail(HostError(.failed, "an answer this CLI cannot read: \(error.localizedDescription)"), g)
    }
}

/// Ask on the terminal (never stdin, which may carry data). No terminal and no --yes: refuse.
func confirm(_ question: String, yes: Bool, _ g: GlobalOptions, fix: [String]? = nil) throws {
    if yes { return }
    let fd = open("/dev/tty", O_RDWR)
    guard fd >= 0 else {
        throw fail(HostError(.needsConfirmation, "\(question) — there is no terminal to ask; pass --yes"), g, fix: fix)
    }
    defer { close(fd) }
    let prompt = "\(question) [y/N] "
    _ = prompt.withCString { write(fd, $0, strlen($0)) }
    var buf = [UInt8](repeating: 0, count: 64)
    let n = read(fd, &buf, buf.count)
    let answer = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : ""
    guard answer == "y" || answer == "yes" else {
        throw fail(HostError(.needsConfirmation, "not confirmed — nothing done"), g)
    }
}

/// The current terminal's size (80×24 when stdin is not a terminal).
func terminalSize() -> TermSize {
    var ws = winsize()
    for fd in [STDIN_FILENO, STDOUT_FILENO] where ioctl(fd, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0 && ws.ws_row > 0 {
        return TermSize(cols: ws.ws_col, rows: ws.ws_row)
    }
    return TermSize(cols: 80, rows: 24)
}
/// The size a session STARTS at: this terminal's, or — with no terminal (a script, `doz run -d` from an agent) —
/// `TermSize.unattached`, the dashboard's widest, so a session watched there first is not drawn 80 columns wide.
func startSize() -> TermSize {
    var ws = winsize()
    for fd in [STDIN_FILENO, STDOUT_FILENO] where ioctl(fd, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0 && ws.ws_row > 0 {
        return TermSize(cols: ws.ws_col, rows: ws.ws_row)
    }
    return .unattached
}
