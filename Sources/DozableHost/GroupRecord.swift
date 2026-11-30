import Darwin
import Foundation

// Workspace groups, one level on one Mac (docs/engineering/workspaces.md, "Workspace groups"). A group is its OWN record —
// `<store>/groups/<G>/group.json` and `log.jsonl`, 0600 files in a 0700 folder — that REFERS to its member workspaces and
// never owns them: adding or removing a member never starts, stops or edits it, and a workspace's group is derived from the
// groups' records (`GroupStore.groupOf`), so there is one writer and nothing to drift. A workspace is in at most one group.
// Groups and workspaces share one namespace (the group's room is named after it). The group manager is an Agent that sits
// in no workspace: it holds a SEAT in each member — a member of its main room (it reads it: the Agents feed goes there),
// with the `group-manager` role there, and the `manager` role too where the member has no manager of its own. Versioned and
// additive like every record: a field this build does not know is kept.

/// The group manager: an Agent (`doz agent`) and how it runs, as read from its record when it was named.
public struct GroupManager: Codable, Equatable, Sendable {
    public var bot: String
    /// How it runs: `fenced`, `vm`, `unfenced` (No fence — it acts as you) or `elsewhere`.
    public var isolation: String
    /// The session on this Mac it runs in, when it is bound to one (an agent made from a conversation you already ran).
    public var session: String?
    /// No fence was confirmed when it was named ("it acts as you").
    public var confirmedActsAsYou: Bool?
    public var at: Date
    public var unknown = UnknownFields()
    static let known: Set<String> = ["bot", "isolation", "session", "confirmedActsAsYou", "at"]

    public init(bot: String, isolation: String, session: String? = nil, at: Date = Date()) {
        self.bot = bot; self.isolation = isolation; self.session = session; self.at = at
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        bot = try c.decode(String.self, forKey: "bot")
        isolation = try c.decodeIfPresent(String.self, forKey: "isolation") ?? "fenced"
        session = try c.decodeIfPresent(String.self, forKey: "session")
        confirmedActsAsYou = try c.decodeIfPresent(Bool.self, forKey: "confirmedActsAsYou")
        at = try c.decodeIfPresent(Date.self, forKey: "at") ?? Date(timeIntervalSince1970: 0)
        unknown = try UnknownFields(c, known: Self.known)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicKey.self)
        try unknown.encode(&c, known: Self.known)
        try c.encode(bot, forKey: "bot")
        try c.encode(isolation, forKey: "isolation")
        try c.encodeIfPresent(session, forKey: "session")
        try c.encodeIfPresent(confirmedActsAsYou, forKey: "confirmedActsAsYou")
        try c.encode(at, forKey: "at")
    }

    /// It acts as you (No fence): what it does is a promise, and the page says so every time.
    public var actsAsYou: Bool { isolation == "unfenced" }

    /// As a person reads it: "Fenced", "No fence (acts as you)", "Sandbox", "Elsewhere".
    public static func isolationWords(_ s: String) -> String {
        switch s {
        case "fenced": return "Fenced"
        case "unfenced": return "No fence (acts as you)"
        case "vm": return "Sandbox"
        case "elsewhere": return "Elsewhere (runs outside Dozable)"
        default: return s
        }
    }
}

/// One member: a workspace on this Mac (a group, or one on another Mac, later — additive).
public struct GroupMember: Codable, Equatable, Sendable {
    public var workspace: String
    public var addedAt: Date
    public var unknown = UnknownFields()
    static let known: Set<String> = ["workspace", "addedAt"]

    public init(workspace: String, addedAt: Date = Date()) { self.workspace = workspace; self.addedAt = addedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        workspace = try c.decode(String.self, forKey: "workspace")
        addedAt = try c.decodeIfPresent(Date.self, forKey: "addedAt") ?? Date(timeIntervalSince1970: 0)
        unknown = try UnknownFields(c, known: Self.known)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicKey.self)
        try unknown.encode(&c, known: Self.known)
        try c.encode(workspace, forKey: "workspace")
        try c.encode(addedAt, forKey: "addedAt")
    }
}

/// The group manager's seat in a member, as the daemon last made it (derived from the members, recorded for the log and
/// for `group show`): the member's main room and whether the manager is in it now.
public struct GroupSeat: Codable, Equatable, Sendable {
    public var workspace: String
    public var room: String?
    /// In the room now (false: not yet — chat off, no room, or the invite failed; `note` says why).
    public var inRoom: Bool
    public var note: String?
    public var at: Date
    public init(workspace: String, room: String?, inRoom: Bool, note: String? = nil, at: Date = Date()) {
        self.workspace = workspace; self.room = room; self.inRoom = inRoom; self.note = note; self.at = at
    }
}

/// `group.json`.
public struct GroupRecord: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version: Int
    public var name: String
    public var createdAt: Date
    /// Always `you`: the group owner is never granted.
    public var owner: String
    public var manager: GroupManager?
    public var members: [GroupMember]
    public var seats: [GroupSeat]
    /// The group room (its name in chat; nil: none — chat was off when the group was made).
    public var room: String?
    /// The group's own folder (a group service may run from it); nil: `<projects_dir>/<G>`.
    public var folder: String?
    /// Its shared defaults (`defaults.yaml` beside the record, a space defaults file): its hash, size and when set; nil:
    /// none. The lowest layer of every member's plan, applied at the member's next up (the CLI reads it).
    public var defaults: WorkspaceBrief?
    public var unknown = UnknownFields()
    static let known: Set<String> = ["version", "name", "createdAt", "owner", "manager", "members", "seats", "room", "folder", "defaults"]

    public init(name: String, createdAt: Date = Date(), manager: GroupManager? = nil) {
        version = Self.currentVersion; self.name = name; self.createdAt = createdAt; owner = "you"; self.manager = manager
        members = []; seats = []
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: DynamicKey.self)
        version = try c.decodeIfPresent(Int.self, forKey: "version") ?? 1
        name = try c.decode(String.self, forKey: "name")
        createdAt = try c.decode(Date.self, forKey: "createdAt")
        owner = try c.decodeIfPresent(String.self, forKey: "owner") ?? "you"
        manager = try c.decodeIfPresent(GroupManager.self, forKey: "manager")
        members = try c.decodeIfPresent([GroupMember].self, forKey: "members") ?? []
        seats = try c.decodeIfPresent([GroupSeat].self, forKey: "seats") ?? []
        room = try c.decodeIfPresent(String.self, forKey: "room")
        folder = try c.decodeIfPresent(String.self, forKey: "folder")
        defaults = try c.decodeIfPresent(WorkspaceBrief.self, forKey: "defaults")
        unknown = try UnknownFields(c, known: Self.known)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicKey.self)
        try unknown.encode(&c, known: Self.known)
        try c.encode(max(version, Self.currentVersion), forKey: "version")
        try c.encode(name, forKey: "name")
        try c.encode(createdAt, forKey: "createdAt")
        try c.encode(owner, forKey: "owner")
        try c.encodeIfPresent(manager, forKey: "manager")
        try c.encode(members, forKey: "members")
        try c.encode(seats, forKey: "seats")
        try c.encodeIfPresent(room, forKey: "room")
        try c.encodeIfPresent(folder, forKey: "folder")
        try c.encodeIfPresent(defaults, forKey: "defaults")
    }

    public var memberNames: [String] { members.map(\.workspace) }
    public func has(_ w: String) -> Bool { members.contains { $0.workspace == w } }
}

/// One line of a group's `log.jsonl`: `created`, `member-added`, `member-removed`, `seat`, `manager-set`, `deleted`.
public struct GroupLogEntry: Codable, Equatable, Sendable {
    public var v: Int
    public var at: Date
    public var by: String
    public var action: String
    public var workspace: String?
    public var agent: String?
    public var room: String?
    public var reason: String?
    public init(at: Date = Date(), by: String = "you", action: String, workspace: String? = nil, agent: String? = nil, room: String? = nil,
                reason: String? = nil) {
        v = 1; self.at = at; self.by = by; self.action = action; self.workspace = workspace; self.agent = agent; self.room = room
        self.reason = reason
    }
}

/// The groups of a store: `<store>/groups/<G>/group.json` + `log.jsonl`. Reading never writes; the daemon is the one writer
/// (its group ops hold the `groups` gate, and membership is checked under it). `GroupStoreTests`.
public struct GroupStore: Sendable {
    public let store: DozableStore
    public let root: String
    public static let maximumRecordBytes = 1 << 20
    /// The group's shared defaults, beside its record (written by the daemon as bytes, read and parsed by the CLI only).
    public static let defaultsFile = "defaults.yaml"
    public static let maximumDefaultsBytes = 256 << 10

    public init(store: DozableStore) {
        self.store = store
        root = WorkspaceStore.resolved(store.root.path) + "/groups"
    }

    public func folder(_ name: String) -> String { root + "/" + name }

    public func names() -> [String] {
        guard let all = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        return all.filter { WorkspaceName.isValid($0) && FileManager.default.fileExists(atPath: folder($0) + "/group.json") }.sorted()
    }

    public func exists(_ name: String) -> Bool { WorkspaceName.isValid(name) && MacFenceHostFS.kind(folder(name) + "/group.json") != nil }

    /// The record (nil: no such group).
    public func read(_ name: String) throws -> GroupRecord? {
        guard WorkspaceName.isValid(name) else {
            throw HostError(.invalid, "\(name.prefix(60)) is not a group name — 1–40 characters of a-z, 0-9 and -, not starting with -")
        }
        guard MacFenceHostFS.kind(folder(name) + "/group.json") != nil else { return nil }
        let d: Data
        do { d = try MacFenceHostFS.readRegular(folder(name) + "/group.json", maximum: Self.maximumRecordBytes) } catch {
            throw HostError(.failed, "the record of the group \(name) cannot be read: \(error)")
        }
        do { return try HostWire.decoder.decode(GroupRecord.self, from: d) } catch {
            throw HostError(.failed, "the record of the group \(name) cannot be read: \(error.localizedDescription)")
        }
    }

    public func records() -> [GroupRecord] { names().compactMap { try? read($0) } }

    /// The group workspace `w` is a member of (nil: none). Derived from the groups' records — the one place membership lives.
    public func groupOf(_ w: String) -> String? { records().first { $0.has(w) }?.name }

    /// Every workspace → its group.
    public func index() -> [String: String] {
        var out: [String: String] = [:]
        for g in records() { for m in g.members { out[m.workspace] = g.name } }
        return out
    }

    /// The groups whose manager is `bot`.
    public func managedBy(_ bot: String) -> [GroupRecord] { records().filter { $0.manager?.bot == bot } }

    public func write(_ r: GroupRecord) throws {
        guard WorkspaceName.isValid(r.name) else { throw HostError(.invalid, "\(r.name.prefix(60)) is not a group name") }
        try WorkspaceStore.ensureOwnedDirectory(root)
        try WorkspaceStore.ensureOwnedDirectory(folder(r.name))
        var d = try HostWire.prettyEncoder.encode(r)
        d.append(0x0A)
        try MacFenceHostFS.writeAtomically(d, dir: folder(r.name), name: "group.json")
    }

    public func append(_ name: String, _ e: GroupLogEntry) throws {
        guard WorkspaceName.isValid(name) else { return }
        let fd = try MacFenceHostFS.open(folder(name) + "/log.jsonl", O_RDWR | O_CREAT | O_APPEND, 0o600)
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw HostError(.failed, "the log of the group \(name): \(String(cString: strerror(errno)))") }
        try MacFenceHostFS.checkRegular(st, path: folder(name) + "/log.jsonl", uid: getuid())
        var last: UInt8 = 0x0A
        if st.st_size > 0 { _ = pread(fd, &last, 1, st.st_size - 1) }
        let line = ((try? HostWire.encoder.encode(e)).map { String(decoding: $0, as: UTF8.self) } ?? "{}") + "\n"
        let d = Data(((last == 0x0A ? "" : "\n") + line).utf8)
        let n = d.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        guard n == d.count else { throw HostError(.failed, "the log of the group \(name): a short write") }
    }

    public func log(_ name: String) -> [GroupLogEntry] {
        guard WorkspaceName.isValid(name), let d = try? MacFenceHostFS.readRegular(folder(name) + "/log.jsonl", maximum: WorkspaceStore.maximumLogBytes) else { return [] }
        return String(decoding: d, as: UTF8.self).split(separator: "\n").compactMap { try? HostWire.decoder.decode(GroupLogEntry.self, from: Data($0.utf8)) }
    }

    /// The group gone: its folder renamed aside, then removed — never a path outside `groups/`.
    public func remove(_ name: String) throws {
        guard WorkspaceName.isValid(name), MacFenceHostFS.kind(folder(name)) != nil else { return }
        let aside = root + "/.gone-\(name)-\(UInt32.random(in: 0...UInt32.max))"
        guard Darwin.rename(folder(name), aside) == 0 else {
            throw HostError(.failed, "could not delete the group \(name): \(String(cString: strerror(errno)))")
        }
        try? MacFenceHostFS.remove(aside)
    }
}

/// The rules, pure (`GroupPolicyTests`).
public enum GroupPolicy {
    /// Why `name` can't be a new group (nil: it can): a name, and one namespace with the workspaces.
    public static func nameRefusal(_ name: String, workspaces: Set<String>, groups: Set<String>) -> String? {
        guard WorkspaceName.isValid(name) else { return "\(name.prefix(60)) is not a group name — 1–40 characters of a-z, 0-9 and -, not starting with -" }
        if groups.contains(name) { return "there is already a group \(name)" }
        if workspaces.contains(name) { return "\(name) is a workspace's name: a group and a workspace never share a name (the group's room is named after it)" }
        return nil
    }

    /// Why `w` can't be added to `group` (nil: it can): a workspace that exists, in no other group.
    public static func addRefusal(_ w: String, group: String, exists: Bool, index: [String: String]) -> String? {
        guard exists else { return "\(w) is not a workspace (doz workspace ls)" }
        if let other = index[w] {
            return other == group ? nil : "\(w) is in the group \(other) already: a workspace is in one group at a time (doz group remove \(other) \(w) first)"
        }
        return nil
    }

    /// Who watches a member: its own manager (an Agent's name), else the group manager — else nobody but you.
    public static func watcher(memberManager: String?, groupManager: String?) -> String {
        memberManager ?? groupManager ?? "you"
    }

    /// The words of who watches a member: "isodiag (its manager)", "gm (the group manager — town has no manager)".
    public static func watcherWords(_ w: String, memberManager: String?, groupManager: String?) -> String {
        if let m = memberManager { return "\(m) (its manager)" }
        if let g = groupManager { return "\(g) (the group manager — \(w) has no manager)" }
        return "you (no manager here and the group has none)"
    }

    /// Why a group service may not run from `folder` (nil: it may): the group's own folder or a member's folder, each with
    /// what is under it. Paths are resolved.
    public static func serviceFolderRefusal(_ folder: String, group: String, groupFolder: String, members: [(String, [String])]) -> String? {
        func under(_ root: String) -> Bool { folder == root || folder.hasPrefix(root + "/") }
        if under(groupFolder) { return nil }
        for (_, roots) in members where roots.contains(where: under) { return nil }
        let names = members.map(\.0)
        return "--folder \(DisplayPath.tilde(folder)) is neither the group \(group)'s own folder (\(DisplayPath.tilde(groupFolder))) nor a folder of "
            + (names.isEmpty ? "a member (it has none)" : "its members (\(names.joined(separator: ", ")))")
            + ": a group service runs from one of those"
    }
}
