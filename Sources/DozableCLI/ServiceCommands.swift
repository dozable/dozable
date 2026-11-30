import ArgumentParser
import Foundation
import DozableKit
import DozableHost

/// `doz service`: programs on this Mac the daemon holds for a workspace or for the Mac — started from a folder of their
/// owner, Fenced unless named otherwise, kept running, their health probed, their port recorded.
struct ServiceCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "service",
        abstract: "Services: programs on this Mac the daemon keeps running for a workspace or for this Mac (a web server, a bridge, a logger).",
        discussion: """
            A service runs from a folder of its owner (a workspace's folder or its own folder, or any of yours for this Mac), \
            Fenced unless you name No fence, and is kept running: it is restarted when it dies (the backoff and the cap of a \
            kept agent), never because it is quiet, and outlives the session that added it and a restart of the daemon. Its \
            health (--health) is checked every 15 s; three failures in a row restart it. A person's stop is never a crash; a \
            deploy window (pause --for) lets you stop, rebuild and start it. A program launchd already runs is added with \
            --launchd LABEL: shown as managed elsewhere, never started or stopped. A secret is a file: --secret-file F (the \
            program reads it; its fence is opened to it) or --env-file VAR=F (its value goes to the program's environment); \
            Dozable never stores, logs or shows a secret's value.
            """,
        subcommands: [ServiceAdd.self, ServiceList.self, ServiceShow.self, ServiceLogs.self, ServiceStart.self, ServiceStop.self, ServicePause.self, ServiceRemove.self])
}

/// The request for service `name`.
func serviceRequest(_ op: HostOp, _ name: String) -> HostRequest {
    var r = HostRequest(op)
    r.service = ServiceSpec(name: name)
    r.v = HostProtocol.keepVersion
    return r
}

func printServiceDone(_ d: ServiceDone, _ verb: String, _ g: GlobalOptions) {
    if g.json { Out.json(d); return }
    if let s = d.service { Out.stdout(ServicePolicy.line(s) + "\n") } else { Out.stdout("\(verb)\n") }
    if let n = d.notice, d.service != nil { Out.stdout(n + "\n") }
}

struct ServiceAdd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add",
        abstract: "Add a service and start it (\(CommandName.current) service add NAME --in W --folder DIR --port N -- COMMAND …).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(name: .customLong("in"), help: "The workspace it belongs to.") var workspace: String?
    @Flag(name: .customLong("mac"), help: "This Mac's own service, not a workspace's.") var mac = false
    @Option(name: .long, help: "A workspace group's service: it runs from the group's own folder or a member's, and outlives any member.") var group: String?
    @Option(help: "The folder it runs from: a folder of its owner. A relative program (./serve.sh) is found from where it starts.") var folder: String?
    @Option(help: "Start it in this folder inside --folder (its fence still reads --folder).") var cwd: String?
    @Option(help: "The port it listens on (refused when another program or service holds it).") var port: Int?
    @Option(help: "Its health: http:/PATH, tcp or command:CMD (none: the process alone).") var health: String?
    @Option(help: "Map it on Dozable's tailnet node at this HTTPS port.") var tailnet: Int?
    @Flag(name: .customLong("no-fence"), help: "Run it with No fence: it acts as you (confirmed).") var noFence = false
    @Flag(help: "Confirm without asking.") var yes = false
    @Option(name: .customLong("secret-file"), help: "A file its program reads (0600, outside its folder) — its fence may read it; Dozable never reads it.") var secretFiles: [String] = []
    @Option(name: .customLong("env-file"), help: "VAR=FILE: the file's content in its environment as VAR (0600, outside its folder).") var envFiles: [String] = []
    @Option(help: "A program launchd already runs (its job's label): shown as managed elsewhere, never started or stopped.") var launchd: String?
    @Flag(name: .customLong("no-start"), help: "Record it; do not start it now.") var noStart = false
    @Argument(parsing: .postTerminator, help: "What it runs.") var command: [String] = []

    func run() async throws {
        if [mac, workspace != nil, group != nil].filter({ $0 }).count > 1 { throw fail(HostError(.usage, "one of --in W, --group G or --mac"), g) }
        if !mac && workspace == nil && group == nil { throw fail(HostError(.usage, "whose service? --in W (a workspace's), --group G (a group's) or --mac (this Mac's)"), g) }
        var q = ServiceSpec(name: name)
        q.workspace = workspace
        q.group = group
        q.command = command.isEmpty ? nil : command
        q.folder = folder.map { ($0 as NSString).expandingTildeInPath }.map { $0.hasPrefix("/") ? $0 : FileManager.default.currentDirectoryPath + "/" + $0 }
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        q.cwd = cwd.map { ($0 as NSString).expandingTildeInPath }
        q.port = port
        q.health = health
        q.tailnet = tailnet
        q.launchd = launchd
        q.start = noStart ? false : nil
        // A secret's path as the file system has it (no link: /tmp is /private/tmp) — the fence and the read refuse a link.
        func real(_ p: String) -> String { URL(fileURLWithPath: (p as NSString).expandingTildeInPath).resolvingSymlinksInPath().path }
        q.secretFiles = secretFiles.isEmpty ? nil : secretFiles.map(real)
        var envs: [ServiceRecord.EnvFile] = []
        for e in envFiles {
            guard let eq = e.firstIndex(of: "="), eq != e.startIndex else { throw fail(HostError(.usage, "--env-file \(e): VAR=FILE"), g) }
            envs.append(.init(variable: String(e[..<eq]), path: real(String(e[e.index(after: eq)...]))))
        }
        q.envFiles = envs.isEmpty ? nil : envs
        if noFence {
            q.isolation = "unfenced"
            if !yes {
                guard isatty(0) == 1 else { throw fail(HostError(.usage, "\(name) with No fence acts as you — confirm it at a terminal, or --yes"), g) }
                FileHandle.standardError.write(Data("\(name) with No fence acts as you, with your files and your logins. Run it? [y/N] ".utf8))
                guard let a = readLine(), ["y", "yes"].contains(a.lowercased()) else { throw fail(HostError(.usage, "not added"), g) }
            }
            q.confirmed = true
        }
        var r = HostRequest(.serviceAdd)
        r.service = q
        r.v = HostProtocol.keepVersion
        printServiceDone(try decode(try call(r, g), ServiceDone.self, g), "added", g)
    }
}

struct ServiceList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls",
        abstract: "List the services: owner, state, port, health, the folder each runs from.")
    @OptionGroup var g: GlobalOptions
    @Option(name: .customLong("in"), help: "Only this workspace's.") var workspace: String?
    @Option(name: .long, help: "Only this group's.") var group: String?
    func run() async throws {
        var r = serviceRequest(.serviceList, "")
        r.service?.workspace = workspace
        r.service?.group = group
        let l = try decode(try call(r, g, autostart: false), DozableHost.ServiceList.self, g)
        if g.json { Out.json(l); return }
        if l.services.isEmpty { Out.stdout("no services\n"); return }
        for s in l.services { Out.stdout(ServicePolicy.line(s) + "\n") }
    }
}

struct ServiceShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "One service in full.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws {
        let l = try decode(try call(serviceRequest(.serviceList, name), g, autostart: false), DozableHost.ServiceList.self, g)
        guard let s = l.services.first else { throw fail(HostError(.notFound, "no service \(name) (\(CommandName.current) service ls)"), g) }
        if g.json { Out.json(s); return }
        var t = ServicePolicy.line(s) + "\n"
        t += "  runs: \(s.command.isEmpty ? "(launchd's)" : s.command.joined(separator: " "))\n"
        if let e = s.environment { t += "  environment from files: \(e.joined(separator: ", "))\n" }
        t += "  folder: \(DisplayPath.tilde(s.folder))\n"
        if let c = s.cwd { t += "  starts in: \(DisplayPath.tilde(c))\n" }
        t += "  session: @mac \(s.session)\n"
        if let k = s.keep { t += "  \(k)\n" }
        if s.launchd == nil { t += "  its output: \(CommandName.current) service logs \(s.name) (--follow)\n" }
        Out.stdout(t)
    }
}

/// 792 (SV-F4): what a service printed — its session's screen (the rows its program left), the last N lines; --follow
/// keeps printing what is new. Looking never starts the daemon.
struct ServiceLogs: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "logs",
        abstract: "What a service printed: the last lines on its screen (-n N), and with --follow what it prints next.",
        discussion: "Its program's own screen (as \(CommandName.current) sessions screen @mac svc-NAME shows it); after it ended, its last screen. Ctrl-C ends --follow.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Flag(name: [.short, .long], help: "Keep printing what it prints next.") var follow = false
    @Option(name: [.customShort("n"), .long], help: "How many of its last lines (default 40).") var lines: Int = 40

    func screen() async throws -> SessionLive {
        var r = HostRequest(.sessionLive, name: MacPlace.name)
        r.session = ServicePolicy.sessionName(name)
        return try decode(try await query(r, g), SessionLive.self, g)
    }

    static func rows(_ s: SessionLive) -> [String] {
        var l = s.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = l.last, last.trimmingCharacters(in: .whitespaces).isEmpty { l.removeLast() }
        return l
    }

    func run() async throws {
        guard lines > 0 else { throw fail(HostError(.usage, "-n \(lines): at least 1"), g) }
        let l = try decode(try await query(serviceRequest(.serviceList, name), g), DozableHost.ServiceList.self, g)
        guard let svc = l.services.first else { throw fail(HostError(.notFound, "no service \(name) (\(CommandName.current) service ls)"), g) }
        if let label = svc.launchd { throw fail(HostError(.invalid, "\(name) runs under launchd (\(label)): its output is launchd's, not Dozable's"), g) }
        let s = try await screen()
        var shown = Self.rows(s)
        if g.json && !follow { Out.json(["service": name, "live": s.live ? "yes" : "no", "lines": shown.suffix(lines).joined(separator: "\n")]); return }
        if !s.live { Out.stderr("\(name) is not running — its last screen\n") }
        for line in shown.suffix(lines) { Out.stdout(line + "\n") }
        guard follow else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard let now = try? await screen() else { continue }
            let rows = Self.rows(now)
            for line in ServicePolicy.newLines(previous: shown, now: rows) { Out.stdout(line + "\n") }
            shown = rows
        }
    }
}

struct ServiceStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "start", abstract: "Start a service (a person's start: the restart count starts again).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws { printServiceDone(try decode(try call(serviceRequest(.serviceStart, name), g), ServiceDone.self, g), "started", g) }
}

struct ServiceStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "stop", abstract: "Stop a service: never a crash — not restarted until you start it.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws { printServiceDone(try decode(try call(serviceRequest(.serviceStop, name), g), ServiceDone.self, g), "stopped", g) }
}

struct ServicePause: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "pause",
        abstract: "A deploy window: nothing restarts the service for this long; after it, Dozable starts it if it is not running (--for 10m).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(name: .customLong("for"), help: "How long: 90s, 10m, 2h (at most a day).") var duration: String
    func run() async throws {
        guard let secs = ServicePolicy.pauseSeconds(duration) else { throw fail(HostError(.usage, "--for \(duration): 90s, 10m, 2h — at most a day"), g) }
        var r = serviceRequest(.servicePause, name)
        r.service?.forSeconds = secs
        printServiceDone(try decode(try call(r, g), ServiceDone.self, g), "paused", g)
    }
}

struct ServiceRemove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm", abstract: "Stop a service, clear its tailnet mapping and forget it.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Flag(help: "Accepted for scripts: rm asks nothing.") var yes = false
    func run() async throws { printServiceDone(try decode(try call(serviceRequest(.serviceRemove, name), g), ServiceDone.self, g), "removed", g) }
}
