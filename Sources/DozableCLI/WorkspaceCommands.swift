import ArgumentParser
import Foundation
import DozableHost

// `doz workspace …`: workspaces — each an environment set up for getting work done: its agents, its rooms, the brief and
// any folders it works on. Looking (ls, show, log) answers from the store when no daemon runs and never starts one;
// changes go through the daemon (the store's one writer; rooms need the chat server it runs). Exit codes as everywhere:
// 2 not found · 3 not in this state · 4 already exists or already in a workspace · 6 the daemon or chat unavailable · 64 usage.

struct WorkspaceCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "workspace",
        abstract: "Workspaces: environments set up for getting work done — agents, rooms, a brief and any folders.",
        discussion: """
        A workspace is an environment set up for getting work done: its agents, its rooms, the brief that says what the \
        work is for, and any folders it works on (usually projects). Work starts only once it is fully set up.

        Today's sandboxes and sessions on this Mac are loose agents until you adopt them; adopting writes only the \
        workspace's own record. With chat on, a new workspace gets a room of its own name (nothing is posted in it yet).

        An agent can manage it (--manager AGENT): doz workspace start runs the set-up check, posts the brief as your first \
        message in its room, and starts the manager — fenced on this Mac by default, in a Sandbox, or unfenced (acting as \
        you) only when you say so. doz workspace stop ends every agent's process and keeps every conversation; doz workspace \
        manager stop ends the manager alone.

        Its lifecycle — stop, sleep, wake, finish (down is the same), reopen, archive, restore, delete — shows what it would \
        do to each agent first (--dry-run stops there), then asks: a yes for stop and finish, the name typed for archive and \
        delete. Finish says what it removed and what it kept; a workspace made without a space file removes nothing.

        doz workspace run W [GOAL] opens a run — a unit of work, the brief its goal unless you give one; one at a time \
        (finish closes it). reopen is its old name.

        The work description is the brief plus its addenda: doz workspace retro W --propose --addendum TEXT proposes a         lesson (you are asked in its room), doz workspace decide W PROPOSAL apply|decline decides one, and doz workspace         edit W --addendum TEXT adds one directly. A run with no goal takes the brief and every addendum.
        """,
        subcommands: [WorkspaceNew.self, WorkspaceList.self, WorkspaceShow.self, WorkspaceStart.self, WorkspaceStop.self, WorkspaceManagerCommand.self, WorkspaceSleep.self,
                      WorkspaceWake.self, WorkspaceFinish.self, WorkspaceRunVerb.self, WorkspaceRetroCommand.self, WorkspaceDecideCommand.self, WorkspaceProposalsCommand.self, WorkspaceJournalCommand.self, WorkspaceFeedsCommand.self, WorkspaceWaitCommand.self, WorkspaceReopen.self, WorkspaceArchive.self, WorkspaceRestore.self, WorkspaceDelete.self,
                      WorkspaceAdopt.self, WorkspaceRelease.self, WorkspaceEdit.self, WorkspaceLog.self, WorkspaceRunsCommand.self, WorkspaceStateCommand.self, WorkspaceDocCommand.self, WorkspaceRename.self,
                      SpacePlanCommand.self, SpaceUpCommand.self, SpaceDownCommand.self, SpaceConfig.self, WorkspaceTemplatesCommand.self])
}

// MARK: helpers

/// `DIR[:ro|:rw]` → an absolute, resolved folder and its mode.
func workspaceFolder(_ s: String, _ g: GlobalOptions) throws -> WorkspaceFolder {
    var path = s, mode = "rw"
    for m in WorkspaceFolder.modes where s.hasSuffix(":" + m) { path = String(s.dropLast(m.count + 1)); mode = m }
    guard !path.isEmpty else { throw fail(HostError(.invalid, "\(s): which folder?"), g) }
    return WorkspaceFolder(path: workspaceAbsolute(path), mode: mode)
}

func workspaceAbsolute(_ p: String) -> String {
    // A guarded run's scratch home (`DOZ_TEST_HOME`) stands for `~` as it does in a space file; otherwise unchanged.
    let testHome = TestSafety.spaceHome()
    let expanded = testHome != TestSafety.realHome.path && (p == "~" || p.hasPrefix("~/")) ? TestSafety.expandSpaceTilde(p, home: testHome)
        : (p as NSString).expandingTildeInPath
    let abs = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
    return WorkspaceStore.resolved(URL(fileURLWithPath: abs).standardizedFileURL.path)
}

/// A reference: an http(s) address as it is, else an absolute path.
func workspaceRef(_ s: String) -> String {
    s.hasPrefix("http://") || s.hasPrefix("https://") ? s : workspaceAbsolute(s)
}

/// The brief from a file, or standard input with `-`.
func workspaceBrief(_ file: String, _ g: GlobalOptions) throws -> String {
    let d: Data
    if file == "-" {
        d = FileHandle.standardInput.readDataToEndOfFile()
    } else {
        guard let x = FileManager.default.contents(atPath: workspaceAbsolute(file)) else {
            throw fail(HostError(.notFound, "cannot read \(file)"), g)
        }
        d = x
    }
    guard d.count <= WorkspaceStore.maximumBriefBytes else {
        throw fail(HostError(.invalid, "the brief is \(d.count) bytes — at most \(WorkspaceStore.maximumBriefBytes >> 10) KiB"), g)
    }
    guard let text = String(data: d, encoding: .utf8) else { throw fail(HostError(.invalid, "the brief is not UTF-8 text"), g) }
    return text
}

/// What a person reads under an answer given again for its `--request-id`.
let replayedNote = "note: replayed — this is the first answer to that --request-id; nothing was done now\n"

func workspaceRequest(_ op: HostOp, _ w: WorkspaceRequest) -> HostRequest {
    var r = HostRequest(op)
    r.workspaceRequest = w
    return r
}

func stateWords(_ raw: String) -> String { WorkspaceState(rawValue: raw)?.words ?? raw }

/// A service's or schedule's `ls` line under its workspace: its "owner W" said once already, by the heading.
func workspaceRollUpLine(_ line: String, owner: String) -> String {
    line.replacingOccurrences(of: "  owner \(owner == "mac" ? "this Mac" : owner)", with: "")
}

/// The workspace as a person reads it.
func printWorkspace(_ d: WorkspaceDetail) {
    var s = "\(d.name) — \(stateWords(d.state)) · \(d.driver)\n"
    let refs = d.brief.refs.count
    s += "  brief    \(d.brief.bytes) bytes" + (refs == 0 ? "" : ", \(refs) reference\(refs == 1 ? "" : "s")") + "\n"
    for r in d.brief.refs { s += "             \(r.hasPrefix("/") ? DisplayPath.tilde(r) : r)\n" }
    if d.folders.isEmpty { s += "  folders  none\n" }
    for (i, f) in d.folders.enumerated() {
        s += (i == 0 ? "  folders  " : "           ") + DisplayPath.tilde(f.path) + " (" + (f.main ? "main, " : "") + (f.mode == "ro" ? "read-only" : "read-write") + ")\n"
    }
    s += "  room     " + (d.rooms.first { $0.main }.map { "#" + $0.chatRoom } ?? "none") + "\n"
    if d.defaults.workerBypass == true { s += "  workers  No-fence Claude Code workers start with their permissions bypassed\n" }
    let declared = d.declaredWorkers ?? []
    if d.agents.isEmpty, declared.isEmpty { s += "  agents   none yet — doz workspace adopt \(d.name) SANDBOX|@mac/SESSION\n" }
    for (i, a) in d.agents.enumerated() {
        let place = a.place == a.name ? "" : " in \(a.place)"
        var what = a.role
        if a.role == "worker", let l = a.lifetime { what += l == "run" ? ", the run's" : ", lasting" }
        if let iso = a.isolation { what += ", " + iso + (a.actsAsYou == true ? " · acts as you" : "") }
        if a.bypassed == true { what += " · " + MacPlace.bypassedMark }
        s += (i == 0 ? "  agents   " : "           ") + "\(a.name) (\(what)\(place), \(a.state == "not started" ? "not started" : Out.phaseLabel(a.state)))\n"
    }
    for (i, w) in declared.enumerated() {
        s += (i == 0 && d.agents.isEmpty ? "  agents   " : "           ") + "\(w.name) (worker, declared: the start starts it) — \(WorkerLaunch.shortTask(w.task))\n"
    }
    // 776: the lasting identities kept with no session.
    for (i, x) in (d.identities ?? []).filter({ !$0.hasSession }).enumerated() {
        s += (i == 0 ? "  kept     " : "           ") + "\(x.name) (lasting identity, no session; memory \(identityMemoryWords(x.memory)))\n"
    }
    // 791 (S6): its services and schedules, as `doz service ls` / `doz schedule ls --in W` word them (the owner is this
    // workspace, so not repeated).
    for (i, v) in (d.services ?? []).enumerated() {
        s += (i == 0 ? "  services " : "           ") + workspaceRollUpLine(ServicePolicy.line(v), owner: v.owner) + "\n"
    }
    for (i, v) in (d.schedules ?? []).enumerated() {
        s += (i == 0 ? "  schedules " : "            ") + workspaceRollUpLine(SchedulePolicy.line(v), owner: v.owner) + "\n"
    }
    if let o = d.origin.project { s += "  from     \(DisplayPath.tilde(o))\n" }
    if let gaps = d.gaps, !gaps.isEmpty {
        s += "  to start " + gaps.map { $0.line }.joined(separator: "\n           ") + "\n"
    }
    for n in d.notes ?? [] { s += "note: \(n)\n" }
    Out.stdout(s)
}

// MARK: commands

struct WorkspaceNew: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "new",
        abstract: "Make a workspace: its description, any folders, its room, its workers and agents to adopt.",
        discussion: """
        With no NAME it is the next free workspaceN (printed). The description is optional: --brief TEXT, --brief - \
        (standard input, its last line break dropped) or --prompt-file FILE; with none, the start posts nothing and the \
        manager asks in the room what to work on. --template ID makes it from a workspace template (doz workspace \
        templates): its agents, where each runs, the room and the network, set up at once — the files go in \
        ~/doz-workspaces/NAME (with --folder DIR the agents work in DIR and nothing is written there); --brief or \
        --prompt-file gives it your description instead of the template's, and --dry-run shows its plan. --preset NAME starts \
        from a preset (blank, remotion-video); a flag you give wins over it. Each --worker TASK declares a worker: recorded \
        now, started by doz workspace start with the workspace's default isolation (fenced on this Mac unless \
        --worker-isolation sandbox). The first --folder is the main one (--new-folder makes ~/doz-workspaces/NAME and puts it \
        first). With chat on, the room is named after the workspace (it must not exist yet — or link one with --room, or \
        name the new one with --room-name; --invite NAME asks an agent or a person in). --dry-run shows what would be made, \
        every refusal and what the start would still need, and the commands — nothing is written and no daemon is started. \
        --start starts it once it is made. Example: doz workspace new app --brief "Fix the build" --folder ~/code/app \
        --worker "Fix the failing test"
        """,
        aliases: ["create"])
    @OptionGroup var g: GlobalOptions
    @Argument(help: "Its name: 1–40 characters of a-z, 0-9 and - (none: the next free workspaceN).") var name: String?
    @Option(name: .long, help: "The description as text, or - for standard input (its last line break dropped). Optional; not with --prompt-file.") var brief: String?
    @Option(name: .customLong("prompt-file"), help: "The description: a file (at most 256 KiB), or - for standard input. Optional; not with --brief.") var promptFile: String?
    @Option(name: .long, help: "Make it from a workspace template (doz workspace templates): its agents, room and network, set up at once.")
    var template: String?
    @Option(name: .long, help: "Start from a preset: blank or remotion-video. A flag given wins.")
    var preset: String?
    @Option(name: .customLong("worker"), help: "Declare a worker by its task (repeatable): recorded now, started by doz workspace start.")
    var workers: [String] = []
    @Option(name: .customLong("ref"), help: "A reference for the brief: a path or an http(s) address (repeatable).") var refs: [String] = []
    @Option(name: .customLong("folder"), help: "A folder it works on, DIR or DIR:ro (repeatable; the first is the main one).") var folders: [String] = []
    @Flag(name: .customLong("new-folder"), help: "Make the empty folder ~/doz-workspaces/NAME (defaults.projects_dir) and use it as the main folder.")
    var newFolder = false
    @Option(name: .long, help: "Link this existing room in the chat server as its room, instead of making one (nothing is posted).") var room: String?
    @Flag(name: .customLong("no-room"), help: "No room, even with chat on.") var noRoom = false
    @Option(name: .customLong("room-name"), help: "Make its room under this name instead of the workspace's.") var roomName: String?
    @Option(name: .customLong("invite"), help: "Invite this agent or person to the room made now (repeatable).") var invite: [String] = []
    @Flag(name: .customLong("from-project"), help: "Fill in its network preset from the project file (doz_project.yaml) in the main folder (never written).")
    var fromProject = false
    @Option(name: .customLong("adopt"), help: "Adopt this sandbox or @mac/SESSION at once (repeatable).") var adopt: [String] = []
    @Option(name: .customLong("manager"), help: "The agent that manages it (doz agent ls); started by doz workspace start.") var manager: String?
    @Option(name: .customLong("manager-isolation"), help: "Where the manager runs: fenced (the default), sandbox, or unfenced (it acts as you — only when named).")
    var managerIsolation: String?
    @Option(name: .customLong("worker-isolation"), help: "Where its new workers run by default: fenced (the default) or sandbox — never unfenced by default.")
    var workerIsolation: String?
    @Option(name: .long, help: "Its network preset: locked (the default), standard or open; the room is always added.") var network: String?
    @Option(name: .customLong("site"), help: "A site every agent it starts may reach on top of the preset: a host name like api.example.com or *.example.com (repeatable).")
    var sites: [String] = []
    @Flag(name: .customLong("dry-run"), help: "Show what would be made, what is refused and what the start would still need, and the commands; make nothing.")
    var dryRun = false
    @Flag(name: .long, help: "Start it once it is made (doz workspace start NAME).") var start = false
    @Flag(name: .long, help: "With --template: yes, a manager agent that runs unfenced acts as you.") var yes = false
    @Option(name: .customLong("request-id"), help: "An id of yours for this request: sent again with the same id and arguments, it answers the first answer (\"replayed\": true) and makes nothing again (kept 24 h).")
    var requestID: String?

    func validate() throws {
        if let i = workerIsolation, !(WorkspaceNetworks.workerIsolations + ["unfenced", "sandbox"]).contains(i) {
            throw ValidationError("--worker-isolation is sandbox or fenced")
        }
        if let n = network, !WorkspaceNetworks.presets.contains(n) { throw ValidationError("--network is locked, standard or open") }
    }

    /// The request this command sends, with `brief` as its brief (`run` reads it from the file or standard input).
    func request(brief: String, parse: WorkspaceProjectFill.Parser = { try DozableProject.parse($0, file: $1) }) throws -> WorkspaceRequest {
        var w = WorkspaceRequest(name: (name ?? "").isEmpty ? nil : name)
        w.manager = manager
        w.managerIsolation = IsolationWord.stored(managerIsolation)
        w.workerIsolation = IsolationWord.stored(workerIsolation)
        w.roomName = roomName
        w.invite = invite.isEmpty ? nil : invite
        w.network = network
        w.sites = sites.isEmpty ? nil : sites
        w.brief = brief
        w.folders = try folders.map { try workspaceFolder($0, g) }
        w.newFolder = newFolder ? true : nil
        w.refs = refs.map(workspaceRef)
        w.room = room
        w.noRoom = noRoom ? true : nil
        w.adopt = adopt.isEmpty ? nil : adopt
        w.workers = workers.isEmpty ? nil : workers
        if fromProject {
            do { try WorkspaceProjectFill.apply(&w, parse: parse) } catch { throw fail(HostError.from(error), g) }
        }
        // The preset last: it fills only what the flags (and the project) left unset.
        if let p = try presetChosen() {
            WorkspacePresets.apply(p, to: &w, folderModeGiven: folders.map { f in WorkspaceFolder.modes.contains { f.hasSuffix(":" + $0) } })
        }
        return w
    }

    /// `--preset NAME` (nil: none); an unknown name is refused before anything is read or asked.
    func presetChosen() throws -> WorkspacePreset? {
        guard let preset else { return nil }
        do { return try WorkspacePresets.named(preset) } catch { throw fail(HostError.from(error), g) }
    }

    /// The brief: `--brief TEXT`, `--brief -` (standard input, its trailing line breaks dropped) or `--prompt-file FILE|-` —
    /// exactly one.
    func briefText() throws -> String {
        switch (brief, promptFile) {
        case (nil, nil):
            return ""                                                 // 782: the description is optional
        case (.some, .some):
            throw fail(HostError(.invalid, "--brief or --prompt-file, not both"), g)
        case (let b?, nil):
            let text = b == "-" ? Self.trailingLineBreaksDropped(try workspaceBrief("-", g)) : b
            guard text.utf8.count <= WorkspaceStore.maximumBriefBytes else {
                throw fail(HostError(.invalid, "the brief is \(text.utf8.count) bytes — at most \(WorkspaceStore.maximumBriefBytes >> 10) KiB"), g)
            }
            return text
        case (nil, let f?):
            return try workspaceBrief(f, g)
        }
    }

    /// `"Fix the build\n"` → `"Fix the build"` (`\r\n` too); nothing else is changed.
    static func trailingLineBreaksDropped(_ s: String) -> String {
        var t = Substring(s)
        while let last = t.last, last.isNewline { t = t.dropLast() }
        return String(t)
    }

    func run() async throws {
        if let template { try await fromTemplate(template); return }
        _ = try presetChosen()
        let w = try request(brief: try briefText())
        if dryRun {
            let plan = try decode(try await query(workspaceRequest(.workspacePlan, w), g), WorkspacePlan.self, g)
            if g.json { Out.json(plan) } else { printPlan(plan) }
            if let c = plan.refusalCode { throw ExitCode(DozableExit.code(for: HostError(HostError.Code(rawValue: c) ?? .failed, ""))) }
            return
        }
        var r = workspaceRequest(.workspaceNew, w)
        r.requestID = requestID
        let d = try decode(try call(r, g), WorkspaceDetail.self, g)
        guard start else {
            if g.json { Out.json(d); return }
            printWorkspace(d)
            if d.replayed == true { Out.stdout(replayedNote) }
            return
        }
        // Sugar: two requests, as the dashboard's Create and start — a refused start leaves it made, setting up.
        if !g.json { printWorkspace(d) }
        let s = try decode(try call(workspaceRequest(.workspaceStart, WorkspaceRequest(name: d.name)), g), WorkspaceStarted.self, g)
        if g.json { Out.json(s); return }
        printStarted(s)
    }

    /// `--template ID`: the template's files in ~/doz-workspaces/NAME, then up (WorkspaceTemplateMaker). Only the flags a
    /// template takes: a name, --manager, --folder (one, the agents' folder), the description (--brief or --prompt-file:
    /// its DESCRIPTION.md instead of the template's), --dry-run (the plan, nothing written, no daemon started), --yes.
    func fromTemplate(_ id: String) async throws {
        let others = preset != nil || !workers.isEmpty || !refs.isEmpty || newFolder || room != nil || noRoom
            || roomName != nil || !invite.isEmpty || fromProject || !adopt.isEmpty || managerIsolation != nil || workerIsolation != nil || network != nil
            || !sites.isEmpty || folders.count > 1
        if others {
            throw fail(HostError(.usage, "--template takes only NAME, --manager AGENT, --folder DIR, --brief TEXT (or --prompt-file FILE), --dry-run and --yes: the template decides the rest"), g)
        }
        let text = try briefText()
        let folder = try folders.first.map { try workspaceFolder($0, g).path }
        nonisolated(unsafe) let opts = g
        let ws = (name ?? "").isEmpty ? nil : name
        if dryRun {
            let planned: (workspace: String, file: String, plan: SpacePlan)
            do {
                planned = try await WorkspaceTemplateMaker.plan(id: id, name: ws, manager: manager, folder: folder, store: g.dozableStore,
                                                                brief: text, send: { r in try await query(r, opts) })
            } catch let e as ExitCode { throw e } catch { throw fail(HostError.from(error), g) }
            if !g.json { Out.stdout("\(planned.workspace) from the template \(id) — its file would be \(DisplayPath.tilde(planned.file))\n") }
            try finishSpacePlan(planned.plan, dryRun: true, g)
            return
        }
        let made: WorkspaceFromTemplate
        do {
            made = try await WorkspaceTemplateMaker.make(id: id, name: ws, manager: manager, folder: folder,
                                                         confirmed: yes, store: g.dozableStore, brief: text, send: { r in try call(r, opts) })
        } catch let e as ExitCode { throw e } catch { throw fail(HostError.from(error), g) }
        if g.json { Out.json(made) } else {
            Out.stdout("made \(made.workspace) from the template \(made.template) — its file: \(DisplayPath.tilde(made.file))\n")
            Out.stdout(spaceActedText(made.acted))
        }
        if !made.acted.ok { throw ExitCode(DozableExit.code(for: HostError(.partial, ""))) }
    }

    func printPlan(_ p: WorkspacePlan) {
        var s = p.lines.map { "  " + $0 + "\n" }.joined()
        if !p.refusals.isEmpty { s += "\nIt cannot be made yet:\n" + p.refusals.map { "  - " + $0 + "\n" }.joined() }
        if !p.gaps.isEmpty { s += "\nBefore it can start:\n" + p.gaps.map { "  - " + $0.line + "\n" }.joined() }
        for n in p.notes { s += "note: \(n)\n" }
        s += "\nThe commands:\n" + p.commands + (start ? p.startCommand + "\n" : "")
        Out.stdout(s)
    }
}

/// What a start did, as a person reads it.
func printStarted(_ s: WorkspaceStarted) {
    var t = ""
    if s.kickedOff { t += "posted the brief in #\(s.workspace.rooms.first { $0.main }?.chatRoom ?? s.name) as your first message\n" }
    if let m = s.manager {
        let where_ = s.isolation == "vm" ? "in the sandbox \(s.session ?? "?")" : "on this Mac as @mac/\(s.session ?? "?")"
        t += s.alreadyRunning == true ? "\(m) is running already (\(where_))\n"
            : "started \(m) (\(s.isolation == "unfenced" ? "unfenced · acts as you" : s.isolation ?? "fenced")) \(where_)\n"
    } else {
        t += "no manager: you drive\n"
    }
    for w in s.workers ?? [] { t += "started the worker \(w)\n" }
    for w in s.woke ?? [] { t += "\(w) is running again (it was stopped)\n" }
    Out.stdout(t)
    printWorkspace(s.workspace)
    for n in s.notes ?? [] { Out.stdout("note: \(n)\n") }
}

struct WorkspaceList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls", abstract: "The workspaces — state, who drives, agents, room — and the loose agents.")
    @OptionGroup var g: GlobalOptions
    @Flag(name: .long, help: "Only the loose agents: the sandboxes and sessions on this Mac not adopted into any workspace.") var loose = false
    func run() async throws {
        var w = WorkspaceRequest()
        w.loose = loose ? true : nil
        let l = try decode(try await query(workspaceRequest(.workspaceList, w), g), WorkspaceListing.self, g)
        if g.json { Out.json(l); return }
        var s = ""
        if !loose {
            if l.workspaces.isEmpty { s += "Workspaces: none yet — doz workspace new NAME --brief TEXT\n" } else {
                s += Out.table([["NAME", "STATE", "AGENTS", "ROOM"]] + l.workspaces.map {
                    [$0.name, "\(stateWords($0.state)) · \($0.driver)" + ($0.manager.map { " · manager " + $0.words } ?? ""), String($0.agents),
                     $0.room.map { "#" + $0 } ?? "—"]
                }, rightAligned: [2])
            }
            s += "\n"
        }
        if l.loose.isEmpty { s += "Loose agents: none\n" } else {
            s += "Loose agents\n" + Out.table([["NAME", "KIND", "STATE"]] + l.loose.map {
                [$0.name, $0.kind == "mac" ? "session on this Mac" : "sandbox", Out.phaseLabel($0.state)]
            })
        }
        Out.stdout(s)
    }
}

struct WorkspaceShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "A workspace: its state, brief, folders, room and agents.")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    @Flag(name: .long, help: "Print the brief's text too.") var brief = false
    @Flag(name: .customLong("can-do"), help: "What each agent can do: its isolation and control, folders, network, secrets by name, its room — each live or at the next start.")
    var canDo = false
    @Flag(name: .long, help: "What it can reach and hold: each agent's network, what it was refused lately, this Mac's ports, the secrets held for it (by name) and the accounts used.")
    var network = false
    @Flag(name: .long, help: "Its folders, the files changed in each since the start (looked at without running anything there) and each Sandbox agent's restore points.")
    var folders = false
    @Option(name: .long, help: "With --can-do or --network: one agent only.") var agent: String?
    @Flag(name: .long, help: "The space file that defines it: which, up or down, its run, and where its brief is.") var space = false
    func run() async throws {
        if [canDo, network, folders, space].filter({ $0 }).count > 1 { throw fail(HostError(.invalid, "one of --can-do, --network and --folders"), g) }
        if agent != nil, !canDo, !network { throw fail(HostError(.invalid, "--agent goes with --can-do or --network"), g) }
        var w = WorkspaceRequest(name: name)
        w.withBrief = brief ? true : nil
        let d = try decode(try await query(workspaceRequest(.workspaceShow, w), g), WorkspaceDetail.self, g)
        var reach: WorkspaceReach?, view: WorkspaceFolders?
        if canDo || network {
            var q = WorkspaceRequest(name: name)
            q.agent = agent
            reach = try await workspaceViewAnswer(.workspaceReach, q, WorkspaceReach.self, g)
        }
        if folders { view = try await workspaceViewAnswer(.workspaceFolders, WorkspaceRequest(name: name), WorkspaceFolders.self, g) }
        if space {
            guard let s = d.space else { throw fail(HostError(.notFound, "\(d.name) was made without a space file"), g) }
            // The file as it is now (`workspace-space`, read-only): its sha256 is what `edit --space-file --if-match` takes.
            var file: WorkspaceSpaceFile?, problem: String?
            do { file = try decode(try await query(workspaceRequest(.workspaceSpace, WorkspaceRequest(name: name)), g), WorkspaceSpaceFile.self, g) } catch {
                problem = HostError.from(error).message
            }
            if g.json { Out.json(SpaceShowJSON(shown: s, file: file, problem: problem)); return }
            var t = spaceShownText(s)
            if let f = file { t += "File: \(f.bytes) bytes, sha256 \(f.sha256)\n" }
            if let p = problem { t += "note: the file cannot be read: \(p)\n" }
            Out.stdout(t)
            return
        }
        if g.json {
            if reach == nil && view == nil { Out.json(d) } else { Out.json(WorkspaceShowJSON(detail: d, reach: reach, folders: view)) }
            return
        }
        if let reach {
            Out.stdout("\(d.name) — \(stateWords(d.state)) · \(d.driver)\n\n")
            if canDo { printCanDo(reach) } else { printNetwork(reach) }
            for n in reach.notes ?? [] { Out.stdout("note: \(n)\n") }
            return
        }
        if let view {
            Out.stdout("\(d.name) — \(stateWords(d.state)) · \(d.driver)\n\n")
            printFolders(view)
            return
        }
        printWorkspace(d)
        if let s = d.space { Out.stdout(spaceShownText(s)) }
        if let t = d.briefText { Out.stdout("\n" + t + (t.hasSuffix("\n") ? "" : "\n")) }
    }
}

/// `show --space --json`: the space's line (`SpaceShown`) and, additively, the file as it is now — `path`, `text`, `sha256`,
/// `bytes` (`workspace-space`) — or why it cannot be read (`fileProblem`).
struct SpaceShowJSON: Encodable {
    var shown: SpaceShown
    var file: WorkspaceSpaceFile?
    var problem: String?
    func encode(to encoder: Encoder) throws {
        guard case .object(var o) = try JSONValue(encoding: shown) else { return try shown.encode(to: encoder) }
        if let f = file {
            o["path"] = .string(f.path); o["text"] = .string(f.text); o["sha256"] = .string(f.sha256); o["bytes"] = .number(Double(f.bytes))
        }
        if let p = problem { o["fileProblem"] = .string(p) }
        try JSONValue.object(o).encode(to: encoder)
    }
}

/// "Defined by FILE" and whether it is up, as `show` prints it.
func spaceShownText(_ s: SpaceShown) -> String {
    var t = "Defined by \(s.file)" + (s.shownPath.map { " (\($0))" } ?? "") + ": "
    t += s.up ? "up" + (s.run.map { " · run \($0)" } ?? "") : (s.purgedAt != nil ? "down, retired (--purge)" : "down")
    t += "\n"
    if let b = s.brief { t += "Brief: \(b), from the space file" + (s.briefShownPath.map { " (\($0)) — edits are saved there" } ?? "") + "\n" }
    return t
}

struct WorkspaceAdopt: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "adopt", abstract: "Adopt a sandbox or a session on this Mac into a workspace, as a worker.",
        discussion: """
        The sandbox and the session are left as they are: only the workspace's record changes, and each is in one workspace         at most. With chat on, the agent gets its own participant in the workspace's room: every session Dozable starts in         its place from now on carries its chat token and this store's chat address (one already running gets them when it         restarts — the answer says how to hand the token over now). --no-token keeps it off chat.
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    @Argument(help: "A sandbox's name, or @mac/SESSION.") var agent: String
    @Option(name: .customLong("as"), help: "Its name in the workspace (default: the sandbox's or the session's).") var asName: String?
    @Flag(name: .customLong("no-token"), help: "Make it no participant in chat: its sessions get no chat token.") var noToken = false
    @Option(name: .customLong("request-id"), help: "An id of yours for this request: sent again with the same id and arguments, it answers the first answer and adopts nothing again (kept 24 h).")
    var requestID: String?
    func run() async throws {
        var w = WorkspaceRequest(name: name)
        w.agent = agent
        w.asName = asName
        w.noToken = noToken ? true : nil
        var r = workspaceRequest(.workspaceAdopt, w)
        r.requestID = requestID
        let d = try decode(try call(r, g), WorkspaceDetail.self, g)
        if g.json { Out.json(d); return }
        printWorkspace(d)
        if d.replayed == true { Out.stdout(replayedNote) }
    }
}

struct WorkspaceRelease: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "release", abstract: "Let an agent go: it is loose again (it keeps running as it was).")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    @Argument(help: "The agent: its name in the workspace, its sandbox, or @mac/SESSION.") var agent: String
    func run() async throws {
        var w = WorkspaceRequest(name: name)
        w.agent = agent
        let d = try decode(try call(workspaceRequest(.workspaceRelease, w), g), WorkspaceDetail.self, g)
        if g.json { Out.json(d); return }
        printWorkspace(d)
    }
}

struct WorkspaceEdit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "edit", abstract: "Change a workspace's brief, references, folders or manager, or make its room.",
        discussion: """
        --worker-bypass on makes its No-fence Claude Code workers start with their permissions bypassed (Claude Code's \
        own --permission-mode bypassPermissions, marked wherever the session shows) — not its manager, and not a Fenced \
        or Sandbox worker; off (the default) undoes it. It is taken at each worker's next start (a worker added, doz \
        workspace start or wake, a restart): a running one is not changed. Turning it on is yours, an agent's that runs \
        as you, or a trusted agent's, and a kept worker it would raise is no longer kept until it is kept again. \
        Once the work has started, a new brief is announced in its room as your message ("I edited the work:" and the new \
        text); while it is setting up nothing is posted. --addendum TEXT (alone, with --run RUN to say which run it comes \
        from) adds TEXT to the work description's addenda directly — no proposal, no Ask; every later run with no goal \
        takes it. --json then answers {kind: WorkspaceAddendum, workspace, addendum: {run, at, by, text}, revision, \
        addenda}. An agent acting with --as W/AGENT needs the permission description.edit (exit 9 without it).
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    @Option(name: .customLong("prompt-file"), help: "A new brief: a file, or - for standard input.") var promptFile: String?
    @Option(name: .customLong("add-ref"), help: "Add a reference: a path or an http(s) address (repeatable).") var addRefs: [String] = []
    @Option(name: .customLong("remove-ref"), help: "Remove a reference (repeatable).") var removeRefs: [String] = []
    @Option(name: .customLong("add-folder"), help: "Add a folder, DIR or DIR:ro (repeatable).") var addFolders: [String] = []
    @Option(name: .customLong("remove-folder"), help: "Remove a folder (repeatable).") var removeFolders: [String] = []
    @Flag(name: .customLong("make-room"), help: "Make its room in the chat server now (chat on), named after the workspace.") var makeRoom = false
    @Option(name: .customLong("manager"), help: "Make this agent its manager (replacing any; not while one runs).") var manager: String?
    @Option(name: .customLong("manager-isolation"), help: "Where the manager runs: fenced (the default), sandbox, or unfenced (it acts as you — only when named).")
    var managerIsolation: String?
    @Flag(name: .customLong("no-manager"), help: "Remove its manager (not while it runs).") var noManager = false
    @Option(name: .customLong("if-brief"), help: "Change it only if the brief is still this one: its sha256 (doz workspace show W --json). Otherwise nothing is written.")
    var ifBrief: String?
    @Option(name: .customLong("space-file"), help: "Save this text (a file, or - for standard input) over the space file the workspace was made from — never applied: up applies it. Needs --if-match.")
    var spaceFile: String?
    @Option(name: .customLong("if-match"), help: "With --space-file: the sha256 of the space file as you read it (doz workspace show W --space --json). Changed since: nothing is written.")
    var ifMatch: String?
    @Option(name: .customLong("addendum"), help: "Add this to the work description's addenda (alone: no proposal, no Ask).") var addendum: String?
    @Option(name: .customLong("run"), help: "With --addendum: the run it comes from (doz workspace runs W).") var run: String?
    @Option(name: .customLong("keep-agent"), help: "Keep this agent running: its program on this Mac is restarted when it exits or dies, never when it is quiet (repeatable).")
    var keepAgents: [String] = []
    @Option(name: .customLong("no-keep-agent"), help: "Stop keeping this agent running (repeatable).") var unkeepAgents: [String] = []
    @Option(name: .customLong("worker-bypass"), help: "on: its No-fence Claude Code workers start with their permissions bypassed (they act as you, and ask nothing); off (the default): they ask. Taken at each worker's next start — none running is changed.")
    var workerBypass: String?
    func run() async throws {
        if addendum != nil || run != nil { return try addAddendum() }
        if spaceFile != nil || ifMatch != nil { return try saveSpaceFile() }
        var w = WorkspaceRequest(name: name)
        if let ifBrief {
            guard ifBrief.count == 64, ifBrief.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw fail(HostError(.invalid, "--if-brief: the brief's sha256, 64 lower-case hex digits"), g)
            }
            w.ifBrief = ifBrief
        }
        w.manager = manager
        w.managerIsolation = managerIsolation
        w.noManager = noManager ? true : nil
        if let f = promptFile { w.brief = try workspaceBrief(f, g) }
        w.addRefs = addRefs.isEmpty ? nil : addRefs.map(workspaceRef)
        w.removeRefs = removeRefs.isEmpty ? nil : removeRefs.map(workspaceRef)
        w.addFolders = addFolders.isEmpty ? nil : try addFolders.map { try workspaceFolder($0, g) }
        w.removeFolders = removeFolders.isEmpty ? nil : removeFolders.map(workspaceAbsolute)
        w.makeRoom = makeRoom ? true : nil
        w.keepAgents = keepAgents.isEmpty ? nil : keepAgents
        w.unkeepAgents = unkeepAgents.isEmpty ? nil : unkeepAgents
        if let both = keepAgents.first(where: unkeepAgents.contains) {
            throw fail(HostError(.usage, "--keep-agent \(both) and --no-keep-agent \(both) contradict each other — pick one"), g)
        }
        if let b = workerBypass {
            guard b == "on" || b == "off" else { throw fail(HostError(.usage, "--worker-bypass is on or off, not \(b.prefix(20))"), g) }
            w.workerBypass = b == "on"
        }
        var req = workspaceRequest(.workspaceEdit, w)
        if !keepAgents.isEmpty || !unkeepAgents.isEmpty { req.v = HostProtocol.keepVersion }      // 790a: an older daemon refuses it
        let d = try decode(try call(req, g), WorkspaceDetail.self, g)
        if g.json { Out.json(d); return }
        printWorkspace(d)
    }

    /// `--addendum TEXT [--run RUN]` (alone): `workspace-addendum` — the work description changed directly.
    func addAddendum() throws {
        guard let text = addendum else { throw fail(HostError(.usage, "--run goes with --addendum"), g) }
        let others = promptFile != nil || !addRefs.isEmpty || !removeRefs.isEmpty || !addFolders.isEmpty || !removeFolders.isEmpty || makeRoom
            || manager != nil || managerIsolation != nil || noManager || ifBrief != nil || spaceFile != nil || ifMatch != nil || workerBypass != nil
        if others { throw fail(HostError(.usage, "--addendum adds to the work description alone — change the rest in another edit"), g) }
        var w = WorkspaceRequest(name: name)
        w.addendum = text
        w.run = run
        let a = try decode(try call(workspaceRequest(.workspaceAddendum, w), g), WorkspaceAddendumAdded.self, g)
        if g.json { Out.json(a); return }
        Out.stdout("\(a.workspace): added to the work description (revision \(a.revision), \(a.addenda) addend\(a.addenda == 1 ? "um" : "a"))\n")
    }

    /// `--space-file F --if-match SHA` (alone): `workspace-space-save` — the text written over the recorded space file only
    /// when it is still the one you read; never applied.
    func saveSpaceFile() throws {
        guard let f = spaceFile, let sha = ifMatch else { throw fail(HostError(.invalid, "--space-file and --if-match go together"), g) }
        let others = promptFile != nil || !addRefs.isEmpty || !removeRefs.isEmpty || !addFolders.isEmpty || !removeFolders.isEmpty || makeRoom
            || manager != nil || managerIsolation != nil || noManager || ifBrief != nil || workerBypass != nil
        if others { throw fail(HostError(.invalid, "--space-file saves the space file alone — change the rest with up, or in another edit"), g) }
        guard sha.count == 64, sha.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw fail(HostError(.invalid, "--if-match: the space file's sha256, 64 lower-case hex digits (doz workspace show \(name) --space --json)"), g)
        }
        let data: Data?
        if f == "-" { data = FileHandle.standardInput.readDataToEndOfFile() } else { data = FileManager.default.contents(atPath: workspaceAbsolute(f)) }
        guard let data, data.count <= SpaceRecordFile.maximumBytes, let text = String(data: data, encoding: .utf8) else {
            throw fail(HostError(.invalid, "--space-file: a UTF-8 file of at most \(SpaceRecordFile.maximumBytes >> 10) KiB"), g)
        }
        var w = WorkspaceRequest(name: name)
        w.text = text
        w.ifMatch = sha
        let saved = try decode(try call(workspaceRequest(.workspaceSpaceSave, w), g), WorkspaceSpaceSaved.self, g)
        if g.json { Out.json(saved); return }
        Out.stdout("saved \(saved.shownPath) (\(saved.bytes) bytes, sha256 \(saved.sha256))\nnot applied: doz workspace up -f \(saved.shownPath) applies it\n")
    }
}

struct WorkspaceStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "start", abstract: "Start the work: the set-up check, the brief posted, the manager started.",
        discussion: """
        Refused, listing every gap and its fix, until it is fully set up: the brief, its room (with chat on), its folders, \
        each agent's place, and its manager (its token held here, polling, its program known). Then the manager is invited \
        to the room, the brief is posted as your first message — once: a start after a stop never posts it again — and the \
        manager is started. For now an agent runs in one live workspace at a time.
        """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    func run() async throws {
        let s = try decode(try call(workspaceRequest(.workspaceStart, WorkspaceRequest(name: name)), g), WorkspaceStarted.self, g)
        if g.json { Out.json(s); return }
        printStarted(s)
    }
}

struct WorkspaceLog: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "log", abstract: "What happened to a workspace, and who did it.")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    @Option(name: .long, help: "Only since then: a time (2026-11-19T09:00:00Z) or an age (30m, 2h, 3d).") var since: String?
    @Option(name: .long, help: "One page, newest first: at most N lines (1–500).") var limit: Int?
    @Option(name: .long, help: "The page before this one: the `first` of the page you have (--json).") var before: Int?
    func run() async throws {
        var w = WorkspaceRequest(name: name)
        if let since {
            guard let d = WorkspaceStore.since(since) else { throw fail(HostError(.invalid, "--since \(since): a time (ISO 8601) or an age like 30m, 2h, 3d"), g) }
            w.since = d
        }
        if limit != nil || before != nil {
            if since != nil { throw fail(HostError(.invalid, "--since does not go with --limit or --before"), g) }
            if let limit, !(1...WorkspaceLogPage.maximumLimit).contains(limit) { throw fail(HostError(.invalid, "--limit: 1–\(WorkspaceLogPage.maximumLimit) lines"), g) }
            if let before, before < 0 { throw fail(HostError(.invalid, "--before: the first of an earlier page"), g) }
            w.limit = limit
            w.before = before
            let page = try await workspaceViewAnswer(.workspaceLog, w, WorkspaceLogPage.self, g)
            if g.json { Out.json(page); return }
            Out.stdout(Self.lines(page.entries.reversed()) ?? "nothing logged before then\n")
            if page.more, let first = page.first { Out.stdout("older: doz workspace log \(name) --limit \(limit ?? WorkspaceLogPage.defaultLimit) --before \(first)\n") }
            return
        }
        let entries = try decode(try await query(workspaceRequest(.workspaceLog, w), g), [WorkspaceLogEntry].self, g)
        if g.json { Out.json(entries); return }
        Out.stdout(Self.lines(entries) ?? "nothing logged\(since == nil ? "" : " since then")\n")
    }

    static func lines(_ entries: [WorkspaceLogEntry]) -> String? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var s = ""
        for e in entries { s += "\(f.string(from: e.at))  \(e.by.padding(toLength: 3, withPad: " ", startingAt: 0))  \(e.sentence)\n" }
        return s.isEmpty ? nil : s
    }
}

struct WorkspaceRename: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rename", abstract: "Give a workspace another name (its room keeps its own).")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The workspace.") var name: String
    @Argument(help: "Its new name: 1–40 characters of a-z, 0-9 and -.") var newName: String
    func run() async throws {
        var w = WorkspaceRequest(name: name)
        w.newName = newName
        let d = try decode(try call(workspaceRequest(.workspaceRename, w), g), WorkspaceDetail.self, g)
        if g.json { Out.json(d); return }
        printWorkspace(d)
    }
}
