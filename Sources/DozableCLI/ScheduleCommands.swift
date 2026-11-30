import ArgumentParser
import Foundation
import DozableKit
import DozableHost

/// `doz schedule`: a prompt the daemon types into an agent on a timer, for a workspace or for this Mac — only when the
/// agent is idle, never a queue, quiet hours in its zone, kept by the daemon (never by the session that added it).
struct ScheduleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "schedule",
        abstract: "Schedules: a prompt typed into an agent on a timer (every 15m, or at :04,:34 or 09:00), for a workspace or for this Mac.",
        discussion: """
            A schedule belongs to its workspace (--in W) or to this Mac (--mac), not to the session that added it: it outlives \
            the agent's restart and the daemon's, and never expires. When it is due, its prompt is typed into the agent only \
            when the agent is idle (an empty prompt, no spinner, nothing unsent). Sends due while the agent works collapse to \
            one: it is typed once when the agent is idle again, never a queue. While the agent is stopped a send is skipped \
            and said. Quiet hours (--quiet-hours 20:00-06:00) hold in its zone (--zone, else this Mac's); --at times are clock \
            times there (a daylight-saving change neither doubles nor loses a run); --every is elapsed time. A --prompt-file \
            is read at each send, so an edit is used at the next one.
            """,
        subcommands: [ScheduleAdd.self, ScheduleList.self, ScheduleShow.self, ScheduleEdit.self, SchedulePause.self, ScheduleResume.self,
                      ScheduleRunNow.self, ScheduleRemove.self])
}

/// The request for schedule `name`.
func scheduleRequest(_ op: HostOp, _ name: String) -> HostRequest {
    var r = HostRequest(op)
    r.schedule = ScheduleSpec(name: name)
    r.v = HostProtocol.keepVersion
    return r
}

func printScheduleDone(_ d: ScheduleDone, _ verb: String, _ g: GlobalOptions) {
    if g.json { Out.json(d); return }
    if let s = d.schedule { Out.stdout(SchedulePolicy.line(s) + "\n") } else { Out.stdout("\(verb)\n") }
    if let n = d.notice, d.schedule != nil { Out.stdout(n + "\n") }
}

/// The options that say what a schedule sends and when (add and edit).
struct ScheduleWhat: ParsableArguments {
    @Option(help: "How often: 15m, 2h, 1d (elapsed time).") var every: String?
    @Option(help: "Clock times in its zone: minutes past each hour (\":04,:19,:34,:49\") or times of day (\"09:00,17:30\").") var at: String?
    @Option(help: "The text typed into the agent.") var prompt: String?
    @Option(name: .customLong("prompt-file"), help: "A file whose text is typed, read at each send (an edit is used next time).") var promptFile: String?
    // `--quiet-hours`: `-q/--quiet` is every command's "print no progress".
    @Option(name: .customLong("quiet-hours"), help: "Quiet hours in its zone, HH:MM-HH:MM (20:00-06:00): nothing is sent in them.") var quiet: String?
    @Option(help: "The zone its times and quiet hours are in (Australia/Sydney); default this Mac's.") var zone: String?

    func spec(_ name: String, _ g: GlobalOptions) throws -> ScheduleSpec {
        var q = ScheduleSpec(name: name)
        if let e = every {
            guard let secs = SpaceDozable.everySeconds(e) else { throw fail(HostError(.usage, "--every \(e): a number and a unit — 15m, 2h, 1d"), g) }
            q.every = secs
        }
        q.at = at
        q.prompt = prompt
        if let f = promptFile {
            let abs = (f as NSString).expandingTildeInPath
            let full = abs.hasPrefix("/") ? abs : FileManager.default.currentDirectoryPath + "/" + abs
            q.promptFile = URL(fileURLWithPath: full).resolvingSymlinksInPath().path
        }
        q.quiet = quiet
        q.zone = zone
        return q
    }
}

struct ScheduleAdd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add",
        abstract: "Add a schedule (\(CommandName.current) schedule add NAME --in W --to AGENT --every 15m --prompt TEXT).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(name: .customLong("in"), help: "The workspace it belongs to (--to names one of its agents).") var workspace: String?
    @Flag(name: .customLong("mac"), help: "This Mac's own schedule (--to names a session on this Mac).") var mac = false
    @Option(name: .long, help: "A workspace group's schedule (--to names its group manager).") var group: String?
    @Option(help: "The agent it prompts.") var to: String
    @OptionGroup var what: ScheduleWhat

    func run() async throws {
        if [mac, workspace != nil, group != nil].filter({ $0 }).count > 1 { throw fail(HostError(.usage, "one of --in W, --group G or --mac"), g) }
        if !mac && workspace == nil && group == nil { throw fail(HostError(.usage, "whose schedule? --in W (a workspace's), --group G (a group's) or --mac (this Mac's)"), g) }
        if what.every == nil && what.at == nil { throw fail(HostError(.usage, "when? --every 15m, or --at \":04,:34\" or \"09:00\""), g) }
        if what.prompt == nil && what.promptFile == nil { throw fail(HostError(.usage, "what does it say? --prompt TEXT or --prompt-file FILE"), g) }
        var q = try what.spec(name, g)
        q.workspace = workspace
        q.group = group
        q.to = to
        q.addedBy = "you"
        var r = HostRequest(.scheduleAdd)
        r.schedule = q
        r.v = HostProtocol.keepVersion
        printScheduleDone(try decode(try call(r, g), ScheduleDone.self, g), "added", g)
    }
}

struct ScheduleEdit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "edit",
        abstract: "Change a schedule — its prompt, times, quiet hours, zone or agent; used at its next send, nothing restarted.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(help: "The agent it prompts.") var to: String?
    @Flag(name: .customLong("no-quiet-hours"), help: "No quiet hours.") var noQuiet = false
    @OptionGroup var what: ScheduleWhat
    func run() async throws {
        var q = try what.spec(name, g)
        q.to = to
        if noQuiet { q.noQuiet = true }
        var r = HostRequest(.scheduleEdit)
        r.schedule = q
        r.v = HostProtocol.keepVersion
        printScheduleDone(try decode(try call(r, g), ScheduleDone.self, g), "changed", g)
    }
}

struct ScheduleList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls",
        abstract: "List the schedules: to whom, when, quiet hours and their zone, the next send and the last outcome.")
    @OptionGroup var g: GlobalOptions
    @Option(name: .customLong("in"), help: "Only this workspace's.") var workspace: String?
    @Option(name: .long, help: "Only this group's.") var group: String?
    func run() async throws {
        var r = scheduleRequest(.scheduleList, "")
        r.schedule?.workspace = workspace
        r.schedule?.group = group
        let l = try decode(try await query(r, g), DozableHost.ScheduleList.self, g)
        if g.json { Out.json(l); return }
        if l.schedules.isEmpty { Out.stdout("no schedules\n"); return }
        for s in l.schedules { Out.stdout(SchedulePolicy.line(s) + "\n") }
    }
}

struct ScheduleShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "One schedule in full, with its last outcomes.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws {
        let l = try decode(try await query(scheduleRequest(.scheduleList, name), g), DozableHost.ScheduleList.self, g)
        guard let s = l.schedules.first else { throw fail(HostError(.notFound, "no schedule \(name) (\(CommandName.current) schedule ls)"), g) }
        if g.json { Out.json(s); return }
        let z = TimeZone(identifier: s.zone) ?? .current
        var t = SchedulePolicy.line(s) + "\n"
        if let f = s.promptFile { t += "  prompt: the file \(DisplayPath.tilde(f)) (read at each send)\n" }
        else if let p = s.prompt { t += "  prompt: \(p.count > 200 ? String(p.prefix(200)) + "…" : p)\n" }
        if let n = s.next { t += "  next: \(SchedulePolicy.clock(n, zone: z)) \(s.zone)\n" }
        t += "  sent: \(s.sent)\n"
        if let l = s.lastNote { t += "  last: \(SchedulePolicy.outcomeWords(s.lastOutcome)) — \(l)\n" }
        // 791 (S-F2): every due time with its outcome, by the time it was due (the one waiting now first).
        let lines = SchedulePolicy.dueLines(s, zone: z)
        if !lines.isEmpty { t += "  due times:\n" }
        for line in lines { t += "    " + line + "\n" }
        Out.stdout(t)
    }
}

struct SchedulePause: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "pause", abstract: "Pause a schedule: nothing is sent until you resume it.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws { printScheduleDone(try decode(try call(scheduleRequest(.schedulePause, name), g), ScheduleDone.self, g), "paused", g) }
}

struct ScheduleResume: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "resume", abstract: "Resume a schedule from now (what was due while it was paused is not sent).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws { printScheduleDone(try decode(try call(scheduleRequest(.scheduleResume, name), g), ScheduleDone.self, g), "resumed", g) }
}

struct ScheduleRunNow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "run-now",
        abstract: "Send a schedule now: typed when the agent is idle (quiet hours do not hold it; a working agent gets it when idle).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws { printScheduleDone(try decode(try call(scheduleRequest(.scheduleRunNow, name), g), ScheduleDone.self, g), "sent", g) }
}

struct ScheduleRemove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm", abstract: "Remove a schedule.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Flag(help: "Accepted for scripts: rm asks nothing.") var yes = false
    func run() async throws { printScheduleDone(try decode(try call(scheduleRequest(.scheduleRemove, name), g), ScheduleDone.self, g), "removed", g) }
}
