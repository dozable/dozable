import Foundation

/// The `group-*` operations' arguments (`HostRequest.group`). Additive.
public struct GroupRequest: Codable, Equatable, Sendable {
    /// `HostProtocol.groupsVersion` — an older daemon has no `group-*` operation at all.
    public var version: Int?
    public var name: String?
    /// `group-new --manager A`: an Agent (`doz agent ls`).
    public var manager: String?
    /// `group-new` (its first members) and `group-add` / `group-remove`.
    public var members: [String]?
    /// The group manager runs with No fence and the person confirmed that it acts as you (the CLI asked, or `--yes`).
    public var confirmed: Bool?
    /// `group-rm` of a group with members: take the references away (the members are untouched).
    public var releaseMembers: Bool?
    /// `group-new --folder DIR`: the group's own folder (an existing folder of yours, never the store); nil:
    /// `<projects_dir>/<G>`, made at the manager's first start.
    public var folder: String?
    /// `group-edit --defaults F`: the defaults file's text (the CLI checked it parses as a space defaults file); the daemon
    /// keeps the bytes beside the group and never parses them.
    public var defaultsText: String?
    /// `group-edit --clear-defaults`.
    public var clearDefaults: Bool?
    /// Promote and split: the workspace, the agent (the one promoted; split's lead), the helpers it directs (`directs`, split's
    /// `helpers`), the new workspace's name, and the plan's sha as the person saw it.
    public var workspace: String?
    public var agent: String?
    public var directs: [String]?
    public var newName: String?
    public var ifPlan: String?
    public init(name: String? = nil) { version = HostProtocol.groupsVersion; self.name = name }
}

/// The group manager as `group show` says it — position and role shown apart, and a No-fence manager's role marked as
/// recorded, never enforced (it uses your socket as you).
public struct GroupManagerRow: Codable, Equatable, Sendable {
    public var name: String
    /// `fenced`, `unfenced`, `vm`, `elsewhere`.
    public var isolation: String
    /// "Fenced", "No fence (acts as you)", "Sandbox", "Elsewhere (runs outside Dozable)".
    public var isolationWords: String
    public var actsAsYou: Bool
    /// It holds `superadmin` (trusted: acts as you).
    public var trusted: Bool
    /// "no superadmin", "superadmin (trusted — given by you)", with "recorded, not enforced" for a No-fence one.
    public var roleWords: String
    /// The session on this Mac it runs in (an agent made from a conversation you already ran keeps its own).
    public var session: String?
    /// Its session runs now (nil: not looked, or it has none).
    public var running: Bool?
    /// `running`, `stopped`, `needs you` (it stopped restarting, or waits for you), `not started` (nil: not looked).
    public var state: String?
    /// Its agent program (`claude-code`, `codex`, …) — the page draws each agent's avatar by it. Additive.
    public var agent: String?
}

/// One member as `group show` and the group's page list it.
public struct GroupMemberRow: Codable, Equatable, Sendable {
    public var workspace: String
    /// Its own manager (an Agent's name), nil: none — it reports to the group manager.
    public var manager: String?
    /// Its manager's agent program, when it is an agent you keep. Additive.
    public var managerAgent: String? = nil
    /// Who watches it (its manager, else the group manager, else you) and the words for it.
    public var watcher: String
    public var watcherWords: String
    /// The group manager is in its main room now.
    public var seat: Bool
    public var seatWords: String
    public var room: String?
    /// Its agents now (not ended) and how many of them run.
    public var agents: Int
    public var running: Int
    /// Its open run's id (nil: none).
    public var openRun: String?
    /// What needs looking at (an agent stopped restarting, waiting for you…), in words.
    public var problems: [String]
}

public struct GroupDetail: Codable, Equatable, Sendable {
    public var name: String
    public var createdAt: Date
    public var manager: GroupManagerRow?
    public var members: [GroupMemberRow]
    public var room: String?
    /// The group room's members as the chat server has them (nil: not looked — chat off, or read with no daemon).
    public var roomMembers: [String]?
    /// The group's own folder (a group service may run from it).
    public var folder: String
    /// Its shared defaults (nil: none).
    public var defaults: WorkspaceBrief?
    public var services: [ServiceRow]
    public var schedules: [ScheduleRow]
    public var notes: [String]?
}

public struct GroupListing: Codable, Equatable, Sendable {
    public var groups: [GroupDetail]
    public init(groups: [GroupDetail]) { self.groups = groups }
}

extension GroupDetail {
    /// `group show` as a person reads it.
    public var text: String {
        var t = "\(name) — a workspace group\n"
        if let m = manager {
            t += "  group manager: \(m.name) · \(m.isolationWords) · \(m.roleWords)" + (m.state.map { " · " + $0 } ?? "") + "\n"
            if let s = m.session { t += "    runs in its own session on this Mac: \(s)\n" }
        } else {
            t += "  group manager: none — doz group new \(name) --manager AGENT\n"
        }
        if let m = manager, m.state == "not started" || m.state == "stopped" { t += "    to run it: doz group start \(name)\n" }
        t += "  group room: " + (room.map { r in "#\(r)" + (roomMembers.map { " (" + $0.joined(separator: ", ") + ")" } ?? "") } ?? "none (chat was off)") + "\n"
        t += "  folder: \(DisplayPath.tilde(folder))\n"
        if let d = defaults { t += "  shared defaults: \(d.bytes) bytes, the lowest layer of each member's plan at its next up (sha256 \(d.sha256.prefix(12)))\n" }
        if members.isEmpty { t += "  members: none — doz group add \(name) W…\n" }
        for m in members {
            t += "  · \(m.workspace): watched by \(m.watcherWords) · \(m.seatWords) · \(m.agents) agent\(m.agents == 1 ? "" : "s") (\(m.running) running)"
                + (m.openRun.map { " · run \($0) open" } ?? "") + "\n"
            for p in m.problems { t += "      ! \(p)\n" }
        }
        for s in services { t += "  service \(s.name): \(s.state)" + (s.port.map { " :\($0)" } ?? "") + "\n" }
        for s in schedules { t += "  schedule \(s.name) → \(s.to): \(s.when)\n" }
        for n in notes ?? [] { t += "  \(n)\n" }
        return t
    }
}
