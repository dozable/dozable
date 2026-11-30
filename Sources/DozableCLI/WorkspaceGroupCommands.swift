import ArgumentParser
import Foundation
import DozableKit
import DozableHost

/// `doz group`: workspace groups — several workspaces run side by side under one group manager. A group refers to its
/// members and never owns them.
struct WorkspaceGroupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "group",
        abstract: "Workspace groups: several workspaces side by side under one group manager (new, ls, show, add, remove, rm).",
        discussion: """
            A workspace group refers to its members and never owns them: adding or removing a workspace never starts, stops \
            or changes it, and a workspace is in one group at a time. The group manager is an agent (doz agent) that belongs to \
            none of its workspaces: it holds a seat in each member — it is in the member's main room and reads it (the Agents feed is \
            posted there), may read the member and its journal and post there, and asks before it starts or ends anything. A \
            member with no manager of its own reports to the group manager. The group room (named after the group) holds the \
            group manager, each member's manager and you. A grant for every member: doz permissions grant NAME ROLE --group G. \
            A group's own services and schedules: doz service add NAME --group G, doz schedule add NAME --group G --to MANAGER.
            """,
        subcommands: [GroupNew.self, GroupList.self, GroupShow.self, GroupAdd.self, GroupRemove.self, GroupEdit.self, GroupStart.self, GroupStop.self, GroupSplit.self, GroupDelete.self])
}

func groupRequest(_ op: HostOp, _ q: GroupRequest) -> HostRequest {
    var r = HostRequest(op)
    r.group = q
    return r
}

func printGroup(_ d: GroupDetail, _ g: GlobalOptions) {
    if g.json { Out.json(d); return }
    Out.stdout(d.text)
}

struct GroupNew: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "new",
        abstract: "Make a workspace group, with its group manager and (optionally) its first members.",
        discussion: """
            The group manager is an agent you keep (doz agent new NAME — Fenced unless you choose otherwise — or one made from \
            a conversation you already run, doz agent new NAME --from claude:ID, whose session and Remote Control are left as \
            they are). One that runs with No fence acts as you: confirmed at a terminal, or --yes. Example: doz group new \
            studio --manager gm engine town switch
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The group's name (1–40 of a-z 0-9 -; never a workspace's name).") var name: String
    @Option(help: "The group manager: an agent (doz agent ls).") var manager: String?
    @Flag(help: "Confirm a No-fence group manager without asking.") var yes = false
    @Option(help: "The group's own folder (the manager starts there; a group service may run from it). Default: the projects folder's NAME.") var folder: String?
    @Argument(help: "Its first members: workspaces.") var members: [String] = []
    func run() async throws {
        var q = GroupRequest(name: name)
        q.manager = manager
        q.folder = folder.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path }
        q.members = members.isEmpty ? nil : members
        if yes { q.confirmed = true }
        var r = groupRequest(.groupNew, q)
        // A No-fence group manager acts as you: the daemon refuses it unconfirmed, and a terminal is asked here.
        if !yes, let m = manager, isatty(0) == 1,
           let shown = try? await botLook(m, g), shown.isolation.default == "unfenced" {
            FileHandle.standardError.write(Data("\(m) runs with No fence: as the group manager it acts as you, with your files and your logins. Make it \(name)'s manager? [y/N] ".utf8))
            guard let a = readLine(), ["y", "yes"].contains(a.lowercased()) else { throw fail(HostError(.usage, "not made"), g) }
            q.confirmed = true
            r.group = q
        }
        printGroup(try decode(try call(r, g), GroupDetail.self, g), g)
    }
}

struct GroupList: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ls", abstract: "List the workspace groups: each one's manager and members.")
    @OptionGroup var g: GlobalOptions
    func run() async throws {
        let l = try decode(try await query(groupRequest(.groupList, GroupRequest()), g), GroupListing.self, g)
        if g.json { Out.json(l); return }
        if l.groups.isEmpty { Out.stdout("no groups yet — doz group new G --manager AGENT\n"); return }
        var t = [["GROUP", "MANAGER", "MEMBERS", "ROOM"]]
        for d in l.groups {
            t.append([d.name, d.manager.map { "\($0.name) (\($0.isolationWords))" } ?? "—",
                      d.members.isEmpty ? "—" : d.members.map(\.workspace).joined(separator: ", "), d.room.map { "#" + $0 } ?? "—"])
        }
        Out.stdout(Out.table(t))
    }
}

struct GroupShow: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show",
        abstract: "One workspace group: its manager, each member and who watches it, the group room, its services and schedules.")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws {
        printGroup(try decode(try await query(groupRequest(.groupShow, GroupRequest(name: name)), g), GroupDetail.self, g), g)
    }
}

struct GroupAdd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "add",
        abstract: "Add workspaces to a group: the group manager gets a seat in each (nothing of the workspace changes).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument(help: "Workspaces.") var members: [String] = []
    func run() async throws {
        var q = GroupRequest(name: name)
        q.members = members
        printGroup(try decode(try call(groupRequest(.groupAdd, q), g), GroupDetail.self, g), g)
    }
}

struct GroupRemove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "remove",
        abstract: "Take workspaces out of a group: the group manager's seat goes (nothing else of the workspace changes).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Argument(help: "Workspaces.") var members: [String] = []
    func run() async throws {
        var q = GroupRequest(name: name)
        q.members = members
        printGroup(try decode(try call(groupRequest(.groupRemove, q), g), GroupDetail.self, g), g)
    }
}

struct GroupDelete: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm",
        abstract: "Delete a workspace group (its members are untouched; with members, --release-members).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Flag(name: .customLong("release-members"), help: "Take the references to its members away first (the workspaces are untouched).") var releaseMembers = false
    func run() async throws {
        var q = GroupRequest(name: name)
        if releaseMembers { q.releaseMembers = true }
        printGroup(try decode(try call(groupRequest(.groupDelete, q), g), GroupDetail.self, g), g)
    }
}

struct GroupEdit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "edit",
        abstract: "Set a group's shared defaults: a space defaults file, the lowest layer of each member's plan from its next up.",
        discussion: """
            A member's own value (its space file, its extends: files) wins over the group's. Nothing restarts: each member \
            takes them at its next doz workspace up, whose plan shows them as "the group G's defaults". --clear-defaults \
            takes them away.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Option(help: "A space defaults file (YAML).") var defaults: String?
    @Flag(name: .customLong("clear-defaults"), help: "Take the shared defaults away.") var clearDefaults = false
    func run() async throws {
        var q = GroupRequest(name: name)
        if clearDefaults { q.clearDefaults = true }
        else if let f = defaults {
            let path = (f as NSString).expandingTildeInPath
            guard let d = FileManager.default.contents(atPath: path), d.count <= GroupStore.maximumDefaultsBytes, let t = String(data: d, encoding: .utf8) else {
                throw fail(HostError(.invalid, "cannot read \(f) (a UTF-8 file of at most 256 KiB)"), g)
            }
            let (doc, _, problems) = SpaceResolver.parse(t, name: (path as NSString).lastPathComponent)
            if doc == nil || problems.contains(where: \.isError) {
                throw fail(HostError(.invalid, "\(f) is not a space defaults file: " + (problems.first.map { "line \($0.line): \($0.message)" } ?? "it does not parse")), g)
            }
            q.defaultsText = t
        } else { throw fail(HostError(.usage, "what? --defaults FILE or --clear-defaults"), g) }
        printGroup(try decode(try call(groupRequest(.groupEdit, q), g), GroupDetail.self, g), g)
    }
}

struct GroupStart: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "start",
        abstract: "Run the group manager: a kept session on this Mac in the group's own folder, in its group room and its seats.",
        discussion: """
            It runs as its agent says (Fenced unless you chose otherwise; No fence acts as you: confirmed, or --yes), with its \
            chat token and the chat address, and is kept: restarted when it dies and at login, never for being quiet. One \
            already running (an agent made from a conversation you already run) is bound to its session: nothing is started.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    @Flag(help: "Confirm a No-fence group manager without asking.") var yes = false
    func run() async throws {
        var q = GroupRequest(name: name)
        if yes { q.confirmed = true }
        printGroup(try decode(try call(groupRequest(.groupStart, q), g), GroupDetail.self, g), g)
    }
}

struct GroupStop: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "stop",
        abstract: "Stop the group manager: a person's stop, never a crash — not kept until doz group start (its conversation kept).")
    @OptionGroup var g: GlobalOptions
    @Argument var name: String
    func run() async throws { printGroup(try decode(try call(groupRequest(.groupStop, GroupRequest(name: name)), g), GroupDetail.self, g), g) }
}

struct GroupSplit: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "split",
        abstract: "Make a directing helper and its helpers a workspace of their own in the group — records only, nothing restarts.",
        discussion: """
            The lead and its helpers (--helpers, else the ones it directs: doz helper promote) move into a new member workspace \
            NEW, which the lead manages: the same sessions, conversations and tokens; they are invited to NEW's room and stay in \
            the old room until you take them out; their grants in the old workspace move with them. The plan is shown first and \
            the split acts only on it (asked at a terminal; --if-plan SHA or --yes otherwise). A daemon stopped in the middle \
            finishes it at its next start, nothing done twice.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The group.") var name: String
    @Argument(help: "The member workspace to split.") var workspace: String
    @Option(help: "The directing helper who will manage the new workspace.") var lead: String
    @Option(help: "Its helpers (comma-separated; default: the ones it directs).") var helpers: String?
    @Option(name: .customLong("as"), help: "The new workspace's name.") var newName: String
    @Flag(name: .customLong("dry-run"), help: "Show the plan; change nothing.") var dryRun = false
    @Option(name: .customLong("if-plan"), help: "Act only on this plan (its sha, as --dry-run shows it).") var ifPlan: String?
    @Flag(help: "Act on the plan shown, without asking.") var yes = false
    func run() async throws {
        var q = GroupRequest(name: name)
        q.workspace = workspace; q.agent = lead; q.newName = newName
        q.directs = helpers.map { $0.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        // A split begun before (the daemon stopped in the middle) is finished, or said to be, by the daemon — not planned again.
        if !dryRun, let gr = try? GroupStore(store: g.dozableStore).read(name),
           FileManager.default.fileExists(atPath: GroupStore(store: g.dozableStore).folder(gr.name) + "/pending.json")
            || GroupStore(store: g.dozableStore).log(name).contains(where: { $0.action == "split-done" && $0.workspace == workspace && $0.reason == newName }) {
            q.ifPlan = ifPlan ?? "000000000000"
            printGroup(try decode(try call(groupRequest(.groupSplit, q), g), GroupDetail.self, g), g)
            return
        }
        let plan = try decode(try await query(groupRequest(.groupSplitPlan, q), g), SplitPlan.self, g)
        if dryRun || g.json && ifPlan == nil && !yes {
            if g.json { Out.json(plan) } else { Out.stdout(plan.lines.joined(separator: "\n") + "\n  plan \(plan.sha.prefix(12))\n") }
            if !plan.refusals.isEmpty { throw ExitCode(65) }
            return
        }
        if !g.json { Out.stdout(plan.lines.joined(separator: "\n") + "\n") }
        if !plan.refusals.isEmpty { throw fail(HostError(.invalid, "the split is refused (above)"), g) }
        var sha = ifPlan
        if sha == nil {
            if !yes {
                guard isatty(0) == 1 else { throw fail(HostError(.usage, "confirm at a terminal, or --if-plan \(plan.sha.prefix(12)) (or --yes)"), g) }
                FileHandle.standardError.write(Data("Split \(workspace) as planned? [y/N] ".utf8))
                guard let a = readLine(), ["y", "yes"].contains(a.lowercased()) else { throw fail(HostError(.usage, "nothing was done"), g) }
            }
            sha = plan.sha
        }
        q.ifPlan = sha
        printGroup(try decode(try call(groupRequest(.groupSplit, q), g), GroupDetail.self, g), g)
    }
}

/// `doz helper`: a helper that directs named helpers (records only; nothing restarts).
struct HelperCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "helper",
        abstract: "Helpers that direct other helpers in a workspace (promote, demote) — records only, nothing restarts.",
        subcommands: [HelperPromote.self, HelperDemote.self])
}

func helperRequest(_ op: HostOp, _ w: String, _ n: String, _ directs: [String]?) -> HostRequest {
    var q = GroupRequest()
    q.workspace = w; q.agent = n; q.directs = directs
    return groupRequest(op, q)
}

func printHelperDone(_ d: WorkspaceDetail, _ g: GlobalOptions) {
    if g.json { Out.json(d); return }
    for n in d.notes ?? [] { Out.stdout(n + "\n") }
}

struct HelperPromote: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "promote",
        abstract: "Mark a helper as directing named helpers of its workspace (doz helper promote W NAME --directs A,B).")
    @OptionGroup var g: GlobalOptions
    @Argument var workspace: String
    @Argument var name: String
    @Option(help: "The helpers it directs (comma-separated).") var directs: String
    func run() async throws {
        let list = directs.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        printHelperDone(try decode(try call(helperRequest(.helperPromote, workspace, name, list), g), WorkspaceDetail.self, g), g)
    }
}

struct HelperDemote: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "demote", abstract: "It directs no helpers any more (nothing restarts).")
    @OptionGroup var g: GlobalOptions
    @Argument var workspace: String
    @Argument var name: String
    func run() async throws { printHelperDone(try decode(try call(helperRequest(.helperDemote, workspace, name, nil), g), WorkspaceDetail.self, g), g) }
}
