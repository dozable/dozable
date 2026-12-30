import ArgumentParser
import Darwin
import DozableHost
import DozableKit
import Foundation

// 611 — `doz upgrade [-y] [--check] [--channel X]` (`doz update`, its first name, still works), the after-command
// notice/auto-update, and `doz host restart`.

struct UpdateCommand: AsyncParsableCommand {
    // Owner, 2026-10-09: "i think it should be called `doz upgrade -y`" — `update` reads as "refresh the list" (what it
    // means to Homebrew); this installs. `update` stays as an alias (a note, then as before: no question).
    static let configuration = CommandConfiguration(commandName: "upgrade",
        abstract: "Look for a newer doz on your channel and install it (Homebrew: brew upgrade; a tarball install: the signed download) — asks first; -y does not. --check only looks; --channel switches channel.",
        discussion: """
        The feed is signed with Dozable's own key, and doz installs only what verifies — never an older build. \
        Channels: stable, beta (beta and stable releases), canary (every build first). A Homebrew install has one \
        formula per channel (doz, doz-beta, doz-canary): --channel switches formulas — Homebrew uninstalls one and \
        installs the other; your store, sandboxes and settings stay. A running daemon keeps its build until \
        doz daemon restart. Homebrew's own output is kept in brew.log in the settings folder and shown when brew fails; \
        -v shows it as it runs. The setting updates.mode decides what doz does by itself: notify (default), auto or off. \
        Exit codes: 0 · 10 with --check when an update is available.
        """,
        aliases: ["update"])

    @OptionGroup var g: GlobalOptions
    @Flag(name: .long, help: "Only look: say whether a newer doz is available (exit 10 when it is).") var check = false
    @Option(name: .long, help: "Switch to this channel: stable, beta or canary (asks first; --yes skips the question).") var channel: String?
    @Flag(name: [.short, .long], help: "Do not ask (needed off a terminal).") var yes = false
    /// 626: the global -v/--verbose also shows Homebrew's own output as it runs (otherwise it is kept in brew.log in the
    /// settings folder, and shown only when brew fails).
    var verbose: Bool { g.verbose }

    /// Run as `doz update` (the first name): said once, and it never asks — as it did.
    var asUpdate: Bool {
        CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") }) == "update"
    }

    struct Answer: Encodable {
        var current: String
        var channel: String
        var mode: String
        var install: String
        var available: UpdateEntry?
        var upToDate: Bool
        var disabled: String?
        var problem: String?
        var installed: String?
        var note: String?
    }

    func validate() throws {
        if let c = channel, UpdateChannel(rawValue: c) == nil { throw ValidationError("--channel: stable, beta or canary") }
        if check && channel != nil { throw ValidationError("--check only looks; --channel switches — one at a time") }
    }

    func run() async throws {
        // 675: the helper build refuses before anything — no feed is asked, no setting is written (--channel).
        if case .helper(let app) = InstallMethod.detect(executable: HostLauncher.executablePath) {
            throw fail(HostError(.failed, BuildFlavor.helperUpdates(app: app)), g)
        }
        if let c = channel.flatMap(UpdateChannel.init(rawValue:)) { return try await switchChannel(c) }
        let ctx = UpdateContext.current(version: DozableCommand.version, executable: HostLauncher.executablePath)
        let r = await UpdateChecker.check(ctx, manual: true)
        var a = Answer(current: ctx.current, channel: ctx.channel.rawValue, mode: ctx.mode.rawValue, install: UpdateHook.describe(ctx.method),
                       available: r.available, upToDate: r.available == nil && r.disabled == nil && !r.offline, disabled: r.disabled, problem: r.problem)
        if let d = r.disabled {
            if g.json { Out.json(a) } else { Out.stdout("doz \(ctx.current): updates — \(d)\n") }
            return
        }
        if let p = r.problem, !g.json { Out.stderr("doz: \(p)\n") }
        if r.offline && r.available == nil {
            a.note = "the update feed could not be reached"
            if g.json { Out.json(a) } else { Out.stdout("doz \(ctx.current): the update feed could not be reached (\(ctx.feedURL.absoluteString)) — try again later\n") }
            return
        }
        guard let e = r.available else {
            if g.json { Out.json(a) } else { Out.stdout("doz \(ctx.current) is the newest on the \(ctx.channel.rawValue) channel\n") }
            return
        }
        if check {
            if g.json { Out.json(a) } else { Out.stdout(UpdateChecker.noticeLine(e, ctx) + "\n") }
            throw ExitCode(10)
        }
        if asUpdate, !g.json, !g.quiet { Out.stderr("note: doz update is now doz upgrade (doz upgrade -y does not ask)\n") }
        try confirm("Upgrade doz \(ctx.current) → \(e.version) (\(ctx.channel.rawValue))? Notes: \(e.notes ?? "on the release page")",
                    yes: yes || asUpdate, g)
        do {
            let line = try await UpdateHook.install(e, ctx, store: g.dozableStore, quiet: g.json, verbose: verbose)
            a.installed = e.version
            if g.json { Out.json(a) } else { Out.stdout(line + "\n") }
        } catch {
            throw fail(HostError(.failed, "\(error)"), g)
        }
        offerHostRestart(e.version)
    }

    /// `--channel X`: the setting, and for a Homebrew install the formula of that channel — never an older build.
    func switchChannel(_ c: UpdateChannel) async throws {
        let before = UpdateContext.current(version: DozableCommand.version, executable: HostLauncher.executablePath)
        try confirm("Switch doz to the \(c.rawValue) channel?", yes: yes, g)
        do { try DozableSettings.load().writing(SettingKey.updatesChannel, .string(c.rawValue)) } catch {
            throw fail(HostError(.failed, "could not save updates.channel: \(error)"), g)
        }
        var ctx = before
        ctx.channel = c
        guard case .homebrew(let formula) = before.method, formula != c.formula else {
            let r = await UpdateChecker.check(ctx, manual: true)
            let tail = r.available.map { " — " + UpdateChecker.noticeLine($0, ctx) } ?? ""
            if g.json { Out.json(["channel": c.rawValue]) } else { Out.stdout("updates.channel = \(c.rawValue)\(tail)\n") }
            return
        }
        // The newest build of the new channel must not be older than this doz (never a downgrade).
        let r = await UpdateChecker.check(ctx, manual: true)
        let newest = r.available?.version
        if newest == nil {
            Out.stdout("updates.channel = \(c.rawValue). The \(c.rawValue) channel has nothing newer than doz \(before.current), so "
                       + "\(formula) stays installed for now (doz never installs an older build); doz offers the switch "
                       + "(doz upgrade --channel \(c.rawValue)) once \(c.rawValue) passes \(before.current).\n")
            return
        }
        guard let brew = UpdateInstaller.brew() else { throw fail(HostError(.failed, "Homebrew's brew was not found"), g) }
        if let busy = UpdateInstaller.busyReason(store: g.dozableStore) {
            Out.stderr("note: \(busy) — they keep running on doz \(before.current) until doz daemon restart\n")
        }
        Out.stderr("switching Homebrew formulas: \(formula) → \(c.formula) (\(Distribution.tap)/\(c.formula)); your store and settings stay…\n")
        let log = UpdateHook.brewLog(ctx, verbose: verbose)
        do {
            try UpdateInstaller.switchFormula(from: formula, to: c.formula, brew: brew) { text in
                if let log { log.append(text) } else { Out.stderr(text) }
            }
        } catch {
            throw fail(HostError(.failed, "\(error)" + (log?.failureNote() ?? "")), g)
        }
        UpdateHook.recordInstalled(newest!, ctx)
        Out.stdout("doz is now \(c.formula) (\(c.rawValue)) — \(UpdateHook.afterInstallLine(newest!, store: g.dozableStore))\n")
        offerHostRestart(newest!)
    }

    /// 626 (owner: one next step at the end): a person at a terminal, a host of the previous build running, no -y —
    /// offer the restart now, run by the NEW doz (this process is the old build, and Homebrew's cleanup may already
    /// have removed its keg): `<Homebrew's bin>/doz host restart`. No (the default), or nothing to run: the line
    /// already said how.
    func offerHostRestart(_ version: String) {
        let store = g.dozableStore
        guard !yes, !asUpdate, !g.json, !g.quiet, store.hostIsRunning(),
              isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
              let brew = UpdateInstaller.brew() else { return }
        let doz = URL(fileURLWithPath: brew).deletingLastPathComponent().appendingPathComponent("doz").path
        guard FileManager.default.isExecutableFile(atPath: doz),
              (try? confirm("Restart the doz daemon now? Running sandboxes hibernate and wake on \(version)", yes: false, g)) != nil
        else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: doz)
        p.arguments = ["daemon", "restart", "--store", store.root.path]
        do { try p.run(); p.waitUntilExit() } catch { Out.stderr("doz: could not run \(doz) daemon restart: \(error.localizedDescription)\n") }
    }
}

/// The checks and installs every command shares.
enum UpdateHook {
    static func describe(_ m: InstallMethod) -> String {
        switch m {
        case .homebrew(let f): "homebrew (\(f))"
        case .tarball(let p): "tarball (\(p.path))"
        case .development: "development build"
        case .helper(let app): "helper build" + (app.map { " (\($0))" } ?? "")
        }
    }

    /// Where brew's output goes (626): the log beside updates.json — or, `--verbose`, through to the screen as before.
    static func brewLog(_ ctx: UpdateContext, verbose: Bool) -> UpdateInstaller.BrewLog? {
        if verbose { return nil }
        let folder: URL = ctx.stateURL?.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory
        return UpdateInstaller.BrewLog(folder.appendingPathComponent("brew.log"))
    }

    /// Install `e` the way this doz was installed. Returns the line to show.
    static func install(_ e: UpdateEntry, _ ctx: UpdateContext, store: DozableStore, quiet: Bool, verbose: Bool = false) async throws -> String {
        let say: @Sendable (String) -> Void = { text in if !quiet { Out.stderr(text) } }
        switch ctx.method {
        case .development:
            throw UpdateInstaller.Failure("this doz is a development build — it is not updated (a release install is: Homebrew, or the release tarball)")
        case .helper(let app):
            throw UpdateInstaller.Failure(BuildFlavor.helperUpdates(app: app))
        case .homebrew(let formula):
            if let f = ctx.method.formulaChannel, f != ctx.channel {
                throw UpdateInstaller.Failure("this doz is the \(f.rawValue) formula (\(formula)) and updates.channel is \(ctx.channel.rawValue) — doz upgrade --channel \(ctx.channel.rawValue) switches")
            }
            guard let brew = UpdateInstaller.brew() else { throw UpdateInstaller.Failure("Homebrew's brew was not found — upgrade with: brew upgrade \(formula)") }
            let log = brewLog(ctx, verbose: verbose)
            let brewOut: @Sendable (String) -> Void = { text in if let log { log.append(text) } else { say(text) } }
            say("upgrading doz \(ctx.current) → \(e.version) with Homebrew (brew upgrade \(formula))…\n")
            UpdateInstaller.refreshTap(brew: brew, output: say)
            UpdateInstaller.trustTap(brew: brew, output: say)
            guard UpdateInstaller.runBrew(brew, ["upgrade", formula], output: brewOut) == 0 else {
                throw UpdateInstaller.Failure("brew upgrade \(formula) failed — doz \(ctx.current) is unchanged" + (log?.failureNote() ?? ""))
            }
        case .tarball(let prefix):
            say("updating doz to \(e.version): downloading \(e.archiveName) (\(e.size / 1_048_576) MiB) — checked against its signature before anything changes\n")
            let env = ProcessInfo.processInfo.environment
            let adhoc = env["DOZ_TEST_UPDATE_ALLOW_ADHOC"] == "1" && TestSafety.guarded(env)
            _ = try await UpdateInstaller.installTarball(e, prefix: prefix, allowAdhoc: adhoc, download: UpdateInstaller.urlSessionDownload)
        }
        recordInstalled(e.version, ctx)
        return afterInstallLine(e.version, store: store)
    }

    static func recordInstalled(_ version: String, _ ctx: UpdateContext) {
        var s = UpdateState.load(ctx.stateURL)
        s.installed = version
        s.installedAt = Date()
        s.save(ctx.stateURL)
    }

    /// "Updated to X — restart to apply: doz host restart" while a host (of the previous build) runs; else just done.
    static func afterInstallLine(_ version: String, store: DozableStore) -> String {
        store.hostIsRunning() ? UpdateChecker.installedLine(version) : "Updated to \(version) — the next doz command runs it"
    }

    /// The command words (the first ones that are not options).
    static func words(_ args: [String]) -> [String] {
        var out: [String] = []
        var skip = false
        for a in args {
            if skip { skip = false; continue }
            if ["--store", "--progress"].contains(a) { skip = true; continue }
            if a.hasPrefix("-") { continue }
            out.append(a)
        }
        return out
    }

    /// Whether a command's run may be followed by the update check: a person at a terminal (stdout AND stderr),
    /// never --json or -q, never the commands that are about doz itself or run unattended.
    static func applies(_ args: [String], env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if args.contains(where: { ["--json", "-q", "--quiet", "--help", "-h", "--version"].contains($0) }) { return false }
        let tty = env["DOZ_TEST_UPDATE_TTY"] == "1" || (isatty(STDOUT_FILENO) == 1 && isatty(STDERR_FILENO) == 1)
        guard tty else { return false }
        let first = words(args).first ?? ""
        return !["upgrade", "update", "daemon", "serve", "uninstall", "help", "config", "telemetry", "docs"].contains(first)   // docs: offline
    }

    /// After a command: the daily check, and what its mode says to do — one line (notify), or an install when
    /// nothing would be disturbed (auto; else the line, with why). Never fails the command; offline is silent.
    static func afterCommand(_ args: [String]) async {
        guard applies(args) else { return }
        let ctx = UpdateContext.current(version: DozableCommand.version, executable: HostLauncher.executablePath)
        menuBarAppNotice(ctx)
        guard ctx.disabledReason(manual: false) == nil else { return }
        let r = await UpdateChecker.check(ctx)
        if let p = r.problem, r.reportNow { Out.stderr("doz: \(p)\n") }
        guard let e = r.available else { return }
        if ctx.mode == .auto {
            guard UpdateChecker.shouldNotify(e, ctx) || r.fetched else { return }
            let store = storeOf(args)
            if let busy = UpdateInstaller.busyReason(store: store) {
                Out.stderr(UpdateChecker.noticeLine(e, ctx) + " — not installed automatically now: \(busy)\n")
                return
            }
            do { Out.stderr(try await install(e, ctx, store: store, quiet: false) + "\n") } catch {
                Out.stderr("doz: the automatic update to \(e.version) did not happen: \(error)\n")
            }
            return
        }
        guard UpdateChecker.shouldNotify(e, ctx) else { return }
        Out.stderr(UpdateChecker.noticeLine(e, ctx) + "\n")
    }

    /// 792 (U-F2): after an upgrade, the first command at a terminal says once (per doz version) when the installed menu bar
    /// app is older than the copy that came with this doz — Homebrew never touches /Applications. `doz app status` and
    /// `doz doctor` say it every time. Updating it stays the person's command: it quits and reopens their app.
    static func menuBarAppNotice(_ ctx: UpdateContext) {
        var s = UpdateState.load(ctx.stateURL)
        guard s.menuBarAppNoticeFor != ctx.current, let line = MenuBarAppInstall.staleLineNow() else { return }
        Out.stderr("doz: \(line)\n")
        s.menuBarAppNoticeFor = ctx.current
        s.save(ctx.stateURL)
    }

    /// The store a command used (`--store S`, else the environment and settings).
    static func storeOf(_ args: [String]) -> DozableStore {
        var prev = ""
        for a in args {
            if prev == "--store" { return DozableStore.resolve(a) }
            prev = a
        }
        return DozableStore.resolve(nil)
    }
}

struct HostRestart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "restart",
        abstract: "Stop the daemon (running sandboxes hibernate) and start it again — on this doz's build (after an update).")
    @OptionGroup var g: GlobalOptions

    func run() async throws {
        let store = g.dozableStore
        if store.hostIsRunning() {
            // 694 (decision 8): from a session where the login keychain is locked (ssh), never replace a daemon that CAN read
            // it (started from the desktop) — unless a loaded login item will start the new one there.
            if let e = Self.lockedRefusal(store) { throw fail(e, g) }
            switch try stopHostShowingProgress(store, g) {
            case .done(let r): if !g.json { Out.stdout(HostStopView.summary(r) + "\n") }
            case .older: break
            case .exited(let seen): throw fail(HostError(.failed, HostStopView.seen(seen)), g)
            }
        }
        do { _ = try DaemonStarter.start(store: store) } catch let e as HostError { throw fail(e, g) }
        guard HostClient.waitForHost(store: store) else {
            throw fail(HostError(.unavailable, "the daemon did not start — see \(store.logFile.path)"), g)
        }
        let st = withLoginItem(try decode(try call(HostRequest(.ping), g, autostart: false), HostStatus.self, g), store)
        if g.json { Out.json(st) } else {
            Out.stdout(describe(st) + "sandboxes that were running are hibernated: doz wake NAME (or use them) brings each back\n")
            // 942: the held sessions still on the doz they started with.
            if let line = outdatedLine(st) { Out.stdout(line + "\n") }
        }
    }

    /// 694: why a restart from this session is refused (nil: it may go on) — this session cannot read the login keychain,
    /// the running daemon can, and no login item is loaded that would start the new one in the desktop session.
    static func lockedRefusal(_ store: DozableStore) -> HostError? {
        guard let why = HostSessionKind.lockedReason() else { return nil }
        guard let m = try? HostClient.request(HostRequest(.ping), store: store, autostart: false), m.ok == true,
              let st = try? m.result?.decode(HostStatus.self), st.keychainLocked == nil else { return nil }
        guard DaemonStarter.loadedItem(store) == nil else { return nil }
        // 795 (D-F8): a login item written but not loaded is loaded into the desktop login now — then the new one starts there.
        guard DaemonStarter.bootstrappedItem(store, launchctl: Launchctl.forLooking(), folder: LaunchAgentsFolder.forLooking()) == nil else { return nil }
        return HostError(.invalid, "the running daemon was started from your desktop session and can read the login Keychain; one started here (\(why)) could not — not restarted. "
                         + "Run it from Terminal on the Mac, or doz daemon login-item on (then a restart from here starts it there)")
    }
}

/// 775: a usage error the parser found, as `--json` says it — `{"error":{"code":"usage",…}}`, exit 64. nil: no `--json` on
/// the line, or not a usage error (help and `--version` exit 0; a command's own `ExitCode` has said its error already).
enum UsageJSON {
    static func error(_ error: Error, args: [String]) -> HostError? {
        guard args.contains("--json"), !(error is ExitCode) else { return nil }
        guard DozableCommand.exitCode(for: error).rawValue == ExitCodes.usage else { return nil }
        let message = DozableCommand.message(for: error)
        var first = (message.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? message)
            .trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("Error: ") { first.removeFirst("Error: ".count) }
        if let hint = RenamedNames.optionHint(first) { first += " (\(hint).)" }
        first = OptionSuggestion.corrected(first, args: SessionsSend.normalized(UsageHook.parserArguments(args)))
        return HostError(.usage, first.isEmpty ? "usage: see doz help" : first)
    }
}

/// An unknown option's "Did you mean …?" when the parser's own nearest name is the wrong one: ArgumentParser suggests by
/// spelling, so `doz workspace new --path` was told `--site`. An option a person reaches for by meaning (`--path` for a
/// folder) is suggested as the option that means it, when the command takes it. The message is otherwise unchanged.
enum OptionSuggestion {
    /// The option typed → the one that means it.
    static let meanings: [String: String] = ["--path": "--folder"]

    /// `message` with the suggestion corrected. `takes(typed, meant)`: whether the command on the line takes `meant`.
    static func corrected(_ message: String, takes: (_ typed: String, _ meant: String) -> Bool) -> String {
        for (typed, meant) in meanings.sorted(by: { $0.key < $1.key }) {
            let unknown = "Unknown option '\(typed)'"
            guard message.contains(unknown), takes(typed, meant) else { continue }
            var lines = message.components(separatedBy: "\n")
            guard let i = lines.firstIndex(where: { $0.contains(unknown) }) else { continue }
            if let r = lines[i].range(of: ". Did you mean '") {
                lines[i] = String(lines[i][..<r.lowerBound])
            }
            lines[i] += ". Did you mean '\(meant)'?"
            return lines.joined(separator: "\n")
        }
        return message
    }

    /// Whether the command on `args` takes `option`: the line parsed again with the unknown option's name replaced — any
    /// failure but "Unknown option '<option>'" means it does.
    static func commandTakes(_ option: String, args: [String], typed: String, parse: ([String]) throws -> Void) -> Bool {
        let swapped = args.map { a -> String in
            if a == typed { return option }
            if a.hasPrefix(typed + "=") { return option + a.dropFirst(typed.count) }
            return a
        }
        do { try parse(swapped); return true } catch {
            return !DozableCommand.fullMessage(for: error).contains("Unknown option '\(option)'")
        }
    }

    /// The correction for doz's own command line (`args` as the parser read them).
    static func corrected(_ message: String, args: [String]) -> String {
        corrected(message) { typed, meant in
            commandTakes(meant, args: args, typed: typed) { _ = try DozableCommand.parseAsRoot($0) }
        }
    }
}

/// The program's entry (`doz`): ArgumentParser's own parse-and-run, then the update hook after a command that
/// finished normally. Around it, the usage statistics' hook (`UsageHook` — an official build only; a build from
/// the repository records and sends nothing): the command counted before it runs, a failure's exit code and
/// whatever is due handed over after it.
public enum DozableEntry {
    public static func main() async -> Never {
        // TEMPORARY: the host→daemon migration's one call (its file says how to delete it).
        // The hidden `--as W/AGENT` (a request narrowed to an agent's permissions) is taken off before anything parses.
        let args = ActAs.take(HostToDaemon.begin(Array(CommandLine.arguments.dropFirst())))
        // 683 M4: inside a fenced session (ssh's ProxyCommand) — before anything of doz is read or made.
        if args.first == "fence-connect" { exit(FenceConnect.run(Array(args.dropFirst()), environment: ProcessInfo.processInfo.environment)) }
        // 749: the stub agent (a test hook, guarded runs only) — it runs where an agent would, inside a fence too: before
        // anything of doz is read or made.
        if Array(args.prefix(2)) == StubAgent.words {
            exit(StubAgentRunner.run(Array(args.dropFirst(2)), environment: ProcessInfo.processInfo.environment))
        }
        // The chat server (hidden): before anything of doz is read or made — no settings, store, daemon or Keychain.
        // Only the server's own two (`chat serve`, `chat status … --data-dir`); every other `doz chat …` is a command below.
        if args.first == "chat", ChatCommandLine.isServerCommand(Array(args.dropFirst())) {
            exit(await ChatCommandLine.run(Array(args.dropFirst()), release: DozableCommand.version))
        }
        // 678: `doz exec`'s deadline counts from the process's start — its watchdog is armed before anything else.
        ExecDeadline.arm(args)
        // 678: a guarded test run can ask which lazy parts this process builds (`make test-cli-startup`).
        let env = ProcessInfo.processInfo.environment
        if env["DOZ_TEST_STARTUP_TRACE"] == "1", TestSafety.guarded(env) {
            StartupTrace.install { Out.stderr("doz-startup-trace: \($0)\n") }
        }
        // The recipes this process uses — chosen ONCE, before anything reads one (the embedded set, or a verified
        // recipe catalogue; RecipeCatalogueClient.swift). Never swapped afterwards.
        // 653: then the recipes that are not Dozable's — yours and the community catalogues you added (the snapshot the last
        // host start chose; a host's own start chooses it anew — RecipeExtras.swift).
        // 678: outside the host's start, the catalogue's merge and checks run at the first read of a recipe; a refusal
        // found then is said the same way.
        let saysRecipeProblems = !args.contains(where: { ["--json", "-q", "--quiet"].contains($0) }) && isatty(STDERR_FILENO) == 1
        let recipes = RecipeCatalogueSelection.chooseAtStart(args: args, version: DozableCommand.version, executable: HostLauncher.executablePath, extras: {
            RecipeExtras.chooseAtStart(args: args, version: DozableCommand.version, compile: RecipeSource.compile)
        }, report: { p in
            if saysRecipeProblems { Out.stderr("doz: \(p) — using \(RecipeCatalogue.source.describe(dozVersion: DozableCommand.version))\n") }
        })
        if let p = recipes.problem, recipes.reportNow, saysRecipeProblems {
            Out.stderr("doz: \(p) — using \(recipes.source.describe(dozVersion: DozableCommand.version))\n")
        }
        let usage = UsageHook(args)
        usage.before()
        do {
            // `doz help exit-codes [--json]`: ArgumentParser owns the word `help` (help for a command), so this one topic is
            // taken here, before it parses.
            var command: ParsableCommand = HelpExitCodes.isAsked(args)
                ? try HelpExitCodes.parseAsRoot(Array(args.dropFirst(2)))
                : try DozableCommand.parseAsRoot(SessionsSend.normalized(UsageHook.parserArguments(args)))
            // @mac is this Mac, not a sandbox: only the session commands take it — every other says so, once.
            if let refusal = MacCLI.refusal(command, args: args) {
                let e = HostError(.usage, refusal.message)     // an argument this command does not take: usage (64)
                if args.contains("--json") { Out.json(ErrorAnswer(e)) } else { Out.stderr("doz: \(e.message)\n") }
                throw ExitCode(DozableExit.code(for: e))
            }
            // 0.51: a doz.toml line under a name renamed for the folder is never read — every command says so (doz config
            // says it with the file's other warnings), so a setting the person made is never silently lost.
            if args.first != "config", !args.contains(where: { ["-q", "--quiet"].contains($0) }) {
                for l in DozableSettings.load().renamedLines { Out.stderr("doz: \(DozableSettings.fileName): \(l)\n") }
            }
            if var a = command as? AsyncParsableCommand { try await a.run() } else { try command.run() }
            await UpdateHook.afterCommand(args)
            LoginItemNotice.afterCommand(args)          // 694: once, after the upgrade that made the daemon stay running
            usage.after(exitCode: 0)
            DozableCommand.exit()
        } catch let e as HostError {
            // An error no command caught: said, and its exit from the one table (never ArgumentParser's generic 1).
            let code = DozableExit.code(for: e)
            usage.after(exitCode: code)
            if args.contains("--json") { Out.json(ErrorAnswer(e)) } else { Out.stderr("doz: \(e.message)\n") }
            exit(code)
        } catch {
            usage.after(exitCode: DozableCommand.exitCode(for: error).rawValue)
            // 775: under --json (anywhere on the line), a usage error the parser found — an unknown option, a missing argument
            // — is the JSON error every other failure is, on stdout, exit 64. Never help (exit 0) or a command's own exit.
            if let e = UsageJSON.error(error, args: args) {
                Out.json(ErrorAnswer(e))
                exit(ExitCodes.usage)
            }
            // 0.51: an option renamed for the folder still fails as unknown; one hint says its new name (RenamedNames).
            let message = DozableCommand.fullMessage(for: error)
            if RenamedNames.optionHint(message) != nil {
                Out.stderr(RenamedNames.withOptionHint(message) + "\n")
                exit(DozableCommand.exitCode(for: error).rawValue)
            }
            // An unknown option whose nearest spelling is not what was meant (`--path` → `--folder`, not `--site`).
            let corrected = OptionSuggestion.corrected(message, args: SessionsSend.normalized(UsageHook.parserArguments(args)))
            if corrected != message {
                Out.stderr(corrected + "\n")
                exit(DozableCommand.exitCode(for: error).rawValue)
            }
            DozableCommand.exit(withError: error)
        }
    }
}
