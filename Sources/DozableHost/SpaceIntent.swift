import DozableChat
import Foundation

// What a valid space file asks of Dozable, in Dozable's terms (pure): which agents, rooms, folders and sandboxes, each
// external (only referenced) or owned (made by `up`) and, if owned, run-lifetime or persisted; which settings are risky and
// which file and line set each; what this version refuses or does not apply yet. `SpaceUp.plan` turns it, with the record
// and the facts, into the steps `up` would run. docs/engineering/workspaces.md, "Space files".

public struct SpaceIntent: Codable, Equatable, Sendable {
    /// A setting and the place that set it (`FILE:LINE`, or `the default`).
    public struct Sourced: Codable, Equatable, Sendable {
        public var value: String
        public var source: String
        public init(_ value: String, _ source: String) { self.value = value; self.source = source }
        public var words: String { "\(value) from \(source)" }
    }

    public struct Agent: Codable, Equatable, Sendable {
        public var name: String
        /// `manager`, `worker` or `reviewer` (nil: worker).
        public var role: String?
        /// External: `bot`, `session` or a full name's text.
        public var bot: String?
        public var session: String?
        public var external: Bool
        /// Owned: `fenced`, `unfenced` (on this Mac) or `vm` (in `sandbox`).
        public var isolation: Sourced?
        public var sandbox: String?
        /// `standard` or `bypass` (nil: the owner's default).
        public var permissions: Sourced?
        public var folder: String?
        public var access: String?
        public var prompt: String?
        public var promptFile: String?
        public var model: String?
        public var remoteControl: Sourced?
        public var delivery: String?
        /// Rooms besides the main one, by their names in the file.
        public var rooms: [String]
        public var transcripts: Sourced?
        public var resume: String?
        /// `persist: { agent: … }` names it (with where that is written).
        public var memory: Sourced?
        public var secrets: [String]
        /// 755: `restart` (758: first-class; `x-dozable.restart` for one release) (`no`, `on-failure`; nil: not written). 790a:
        /// applied — `on-failure` keeps an agent on this Mac running (`keep`).
        public var restart: String? = nil
        /// 790a: kept running — `restart: on-failure` or the held `x-dozable.keep` (an agent on this Mac). Optional (an older
        /// plan decodes).
        public var keep: Bool? = nil
        /// 790a: `x-dozable.keep.at_login` (790b's; recorded only).
        public var keepAtLogin: Bool? = nil
        /// 791d-fix (G4): Claude's own settings for its folder say bypass (`ClaudePermissionMode`, read where the plan is
        /// made; nil: not known or not bypass). Optional (an older plan decodes).
        public var bypassFromSettings: Bool? = nil
        /// 774: where it runs — a place's name (x-dozable.places, a sandbox's), or `mac`. Optional (an older plan decodes).
        public var place: String? = nil
        /// 774: its own network as written (an agent of a fenced place: it narrows its own fence's). Optional.
        public var network: WorkspacePlace.Policy? = nil
        /// 791e: space/3.2's `home: true` (its own lasting folder) and `folders:` (its own folders of `folders:`). Optional.
        public var home: Bool? = nil
        public var folders: [String]? = nil
    }

    public struct Room: Codable, Equatable, Sendable {
        public var name: String
        /// Its name in the chat server: the main room is the space's name; another owned room `<space>-<name>`.
        public var chatRoom: String
        public var main: Bool
        public var external: Bool
        public var members: [String]
        public var persisted: Sourced?
    }

    public struct Folder: Codable, Equatable, Sendable {
        public var name: String
        /// External: its path as written (`~` not expanded); nil: an owned scratch folder.
        public var path: String?
        public var access: String
        public var trust: Bool
        public var optional: Bool
        public var persisted: Sourced?
        /// 791e: `worktrees: allow` (space/3.2) — its agents' fences may write its worktrees. Optional.
        public var worktrees: Bool? = nil
    }

    public struct Sandbox: Codable, Equatable, Sendable {
        public var name: String
        /// Its sandbox's name: the external one's, or `<space>-<name>`.
        public var placeName: String
        public var external: Bool
        public var image: String?
        public var folder: String?
        public var cpus: Int?
        public var memory: String?
        public var persisted: Sourced?
        /// The owned agents that run in it, in file order.
        public var agents: [String]
    }

    public struct Request: Codable, Equatable, Sendable {
        public var agent: String
        public var role: String?
        public var grants: [String]
        public var reason: String
        public var source: String
    }

    public struct Refusal: Codable, Equatable, Sendable {
        public var pointer: String
        public var message: String
        public var code: String
    }

    public var space: String
    public var title: String
    public var owner: String
    /// The brief's file as written (empty: the brief is held in the document — `briefText`).
    public var brief: String
    /// 755: `x-dozable.lifetime` as written (nil: none, read as `runs` — `effectiveLifetime`); the brief held in the
    /// document (`x-dozable.brief.text`) and its references. Optional, so an older daemon's plan still decodes.
    public var lifetime: String? = nil
    public var briefText: String? = nil
    public var briefRefs: [String]? = nil
    /// 779: the workspace's network — the top-level `network:` (`x-dozable.network` too): its preset and the sites on top,
    /// recorded as the workspace's default (`WorkspaceDefaults.network`/`sites`: every agent it starts; a place with no
    /// network of its own). nil: none written — Dozable's default, `locked`. Optional (an older plan decodes).
    public var network: String? = nil
    public var sites: [String]? = nil
    /// 803: `x-dozable.workers.bypass: true` (and where): the workspace's `defaults.workerBypass`, which `up` sets and clears
    /// as the file says (`SpaceUp.workerBypassChange`). nil: not written — off. Optional (an older plan decodes).
    public var workerBypass: Sourced? = nil
    /// 756: the owned resources whose own `x-dozable.lifetime` is `run` — inside a standing workspace, the ones its finish
    /// removes (archived first): `agent:NAME`, `room:CHATROOM`, `sandbox:PLACE`, `folder:NAME`. Optional (an older plan decodes).
    public var runLifetime: [String]? = nil
    /// 791d: the file's version line (`space/3.2` says who owns what as `lives:`). Optional (an older plan decodes).
    public var format: String? = nil
    public var agents: [Agent] = []
    public var rooms: [Room] = []
    public var folders: [Folder] = []
    public var sandboxes: [Sandbox] = []
    /// 774: the places (`WorkspacePlace`): declared, then each sandbox and the workspace's own VM. Optional (an older plan
    /// decodes).
    public var places: [WorkspacePlace]? = nil
    /// External services, by name and what they are (`session: S`, `url: U`, a full name).
    public var services: [String] = []
    /// 791e: the owned services `up` adds and starts (the workspace's: `doz service`). Optional (an older plan decodes).
    public var ownedServices: [OwnedService]? = nil
    /// 791f: the schedules `up` adds or changes (the workspace's: `doz schedule`). Optional (an older plan decodes).
    public var ownedSchedules: [ScheduleSpec]? = nil

    /// 791e: an owned service of the file: its command (a shell line), the folder of `folders:` it runs from, its port (the
    /// first of `ports:`), its health in `doz service` words, Fenced unless `isolation: unfenced` (confirmed at up).
    public struct OwnedService: Codable, Equatable, Sendable {
        public var name: String
        public var command: String
        public var folder: String?
        public var port: Int?
        public var health: String?
        public var isolation: String
        public var lives: String?
    }
    public var secrets: [String] = []
    /// `persist:` folders named by path (made on the first up if missing, recorded, never deleted).
    public var persistedPaths: [Sourced] = []
    public var archive: Sourced
    public var archiveKeep: [String] = []
    public var requests: [Request] = []
    public var deciders: [String] = []
    public var risks: [SpaceRisk] = []
    public var refusals: [Refusal] = []
    /// What this version does not apply (each named, never silently).
    public var notes: [String] = []
    /// Left out: their profile is not active.
    public var skipped: [String] = []

    /// The lifetime a reader takes: as written, else `runs` (today's meaning of a space file).
    public var effectiveLifetime: String { lifetime ?? SpaceDozable.defaultLifetime }
    /// 762: `x-dozable.lifetime: standing`.
    public var isStanding: Bool { effectiveLifetime == "standing" }
    /// 762 (F1): what an owned thing lives as at down — the plan reads it as `SpaceRecordRef.effective` does at down: as
    /// declared (`run` or `persisted`) in `runs`; standing, `persisted` unless it says `lifetime: run` itself (`kind:name`).
    public func downLifetime(_ kind: String, _ name: String, declared: String) -> String {
        guard isStanding, declared == "run" else { return declared }
        return (runLifetime ?? []).contains(kind + ":" + name) ? "run" : "persisted"
    }
    public var mainRoom: Room? { rooms.first { $0.main } }
    public var manager: Agent? { agents.first { $0.role == "manager" } }
    public var ownedAgents: [Agent] { agents.filter { !$0.external } }
    public var unfenced: [String] { ownedAgents.filter { $0.isolation?.value == "unfenced" }.map(\.name) }
}

extension SpaceIntent {
    /// The permission presets Dozable holds for a space's agents in this version.
    public static let presets = ["standard", "bypass"]

    /// `model` of a VALID merged document (no error from `SpaceValidator.checkMerged`) in Dozable's terms. Pure.
    public static func compile(_ model: SpaceModel, _ doc: JValue, _ loc: SpaceLocator) -> SpaceIntent {
        func src(_ p: String) -> String { loc.sourceOf(p) ?? "the default" }
        var i = SpaceIntent(space: model.space, title: model.title, owner: model.owner, brief: model.brief,
                            archive: Sourced(model.archiveOn ? "on" : "off", model.provenance["archive"] ?? "the default"))
        i.lifetime = model.lifetime
        i.format = SpaceDozable.isV32(doc) ? SpaceFormat.doz32 : nil
        var run: [String] = []
        i.briefText = model.briefText
        i.briefRefs = model.briefRefs.isEmpty ? nil : model.briefRefs
        if case .network(let preset, let allow)? = WorkspacePlaces.network(SpaceDozable.member(doc, "network", at: .top)) {
            i.network = preset
            do { i.sites = try WorkspaceNetworks.checkedSites(allow) } catch {
                let m = HostError.from(error).message.replacingOccurrences(of: "--site", with: "network.allow")
                i.refusals.append(Refusal(pointer: "/network/allow", message: m, code: "invalid"))
            }
        }
        // 803: `x-dozable.workers.bypass: true` — the workspace's No-fence Claude Code workers bypass their permissions.
        if SpaceDozable.workerBypass(doc) == true { i.workerBypass = Sourced("on", src("/" + SpaceDozable.key + "/workers/bypass")) }
        i.archiveKeep = model.archiveKeep
        i.risks = model.risks
        i.skipped = model.skipped.map(\.name)
        let persisted = { (kind: String, name: String) -> Sourced? in
            guard let p = model.persist.first(where: { $0.kind == kind && $0.names.contains(name) }) else { return nil }
            return Sourced("persisted", model.provenance["persist.\(p.entry)"] ?? "the file")
        }
        for p in model.persist where p.kind == "folder" && p.names.isEmpty {
            i.persistedPaths.append(Sourced(p.target, model.provenance["persist.\(p.entry)"] ?? "the file"))
        }

        // Folders.
        for r in model.resources where r.section == .folders {
            i.folders.append(Folder(name: r.name, path: SpaceDoc.string(r.external), access: SpaceDoc.string(SpaceDoc.member(r.def, "access")) ?? "rw",
                                    trust: SpaceDoc.string(SpaceDoc.member(r.def, "trust")) == "before",
                                    optional: SpaceDoc.bool(SpaceDoc.member(r.def, "optional")) == true, persisted: persisted("folder", r.name)))
            if SpaceDozable.isV32(doc), SpaceDoc.string(SpaceDoc.member(r.def, "worktrees")) == "allow" { i.folders[i.folders.count - 1].worktrees = true }
            if SpaceDoc.string(SpaceDoc.member(r.def, "trust")) == "before" {
                i.notes.append("folder \(r.name): trust: before is not applied in this version (an agent answers its folder-trust question itself)")
            }
        }

        // Sandboxes.
        for r in model.resources where r.section == .sandboxes {
            let ext = r.external.map { e -> String in
                if let s = SpaceDoc.string(e) { return SpaceFormat.parseFullName(s)?.name ?? s }
                return r.name
            }
            i.sandboxes.append(Sandbox(name: r.name, placeName: ext ?? prefixed(r.name, model.space), external: ext != nil,
                                       image: SpaceDoc.string(SpaceDoc.member(r.def, "image")), folder: SpaceDoc.string(SpaceDoc.member(r.def, "folder")),
                                       cpus: SpaceDoc.int(SpaceDoc.member(r.def, "cpus")), memory: SpaceDoc.string(SpaceDoc.member(r.def, "memory")),
                                       persisted: persisted("sandbox", r.name), agents: []))
        }
        // space/3.1's `agent_defaults.where: sandbox`: the workspace's own VM, an owned sandbox of the run, made by the first
        // agent in it — when one is.
        if let vm = model.workspaceVM, model.agents.contains(where: { $0.lifetime != "external" && $0.sandbox == vm }) {
            i.sandboxes.append(Sandbox(name: vm, placeName: vm, external: false, image: nil, folder: nil, cpus: nil, memory: nil,
                                       persisted: nil, agents: []))
        }

        i.places = model.places
        // Agents.
        for a in model.agents {
            var x = Agent(name: a.name, role: a.role, external: a.lifetime == "external", rooms: [], secrets: [])
            let p = a.pointer
            if !x.external {
                x.place = a.place
                x.network = WorkspacePlaces.network(SpaceDozable.member(a.def, "network", at: .agent))
            }
            if x.external {
                if let s = SpaceDoc.string(a.external), let f = SpaceFormat.parseFullName(s) {
                    if f.type == "bot" { x.bot = f.name } else { x.session = f.name }
                } else {
                    x.bot = SpaceDoc.string(SpaceDoc.member(a.external, "bot"))
                    x.session = SpaceDoc.string(SpaceDoc.member(a.external, "session"))
                    // 755: an agent in an existing sandbox (`x-dozable.external`): adopted, never started.
                    x.sandbox = SpaceDoc.string(SpaceDoc.member(a.external, "sandbox"))
                }
                i.agents.append(x)
                continue
            }
            let d = a.def
            x.restart = SpaceDoc.string(SpaceDozable.member(d, "restart", at: .agent))
            // 790a: `restart: on-failure` (or the held `x-dozable.keep`) keeps it running on this Mac; a Sandbox agent's is not
            // applied in this version.
            let keepMap = SpaceDozable.member(d, "keep", at: .agent)
            // 791d: space/3.2's `restart: always` keeps it the same way (the keeper restarts any exit it did not ask for).
            if x.restart == "on-failure" || x.restart == "always" || (keepMap != nil && x.restart != "no") {
                if a.sandbox != nil {
                    i.notes.append("agent \(a.name): \(x.restart == "on-failure" || x.restart == "always" ? "restart: \(x.restart!)" : SpaceDozable.isV32(doc) ? "keep" : "x-dozable.keep") is not applied to an agent in a Sandbox in this version")
                } else {
                    x.keep = true
                    x.keepAtLogin = SpaceDoc.bool(SpaceDoc.member(keepMap, "at_login"))
                    // 791d-fix: every kept agent on this Mac starts again at login when the daemon does (790b) — said, not "later".
                    if x.keepAtLogin == true {
                        i.notes.append("agent \(a.name): \(SpaceDozable.isV32(doc) ? "keep.at_login" : "x-dozable.keep.at_login") — it starts again at login when the daemon does, as every kept agent does (daemon login-item on)")
                    }
                }
            }
            if let sb = a.sandbox {
                x.sandbox = sb
                x.isolation = Sourced("vm", loc.sourceOf(p + "/where") ?? src("/agent_defaults/where"))
                if let k = i.sandboxes.firstIndex(where: { $0.name == sb }) { i.sandboxes[k].agents.append(a.name) }
            } else {
                x.isolation = Sourced(a.isolation ?? "fenced", model.provenance["agents.\(a.name).isolation"] ?? "the default")
            }
            if let perm = a.permissions {
                x.permissions = Sourced(perm, model.provenance["agents.\(a.name).permissions"] ?? "the default")
                if !presets.contains(perm) {
                    i.refusals.append(Refusal(pointer: p, message: "agent \(a.name): permissions: \(perm) is not a preset Dozable holds yet (standard or bypass)", code: "not-implemented"))
                }
            }
            x.folder = SpaceDoc.string(SpaceDoc.member(d, "folder"))
            x.access = SpaceDoc.string(SpaceDoc.member(d, "access"))
            x.prompt = SpaceDoc.string(SpaceDoc.member(d, "prompt"))
            x.promptFile = SpaceDoc.string(SpaceDoc.member(d, "prompt_file"))
            x.model = SpaceDoc.string(SpaceDoc.member(d, "model"))
            // 928: on or off as written (on the agent or its agent_defaults); not written — the settings decide.
            if let rc = SpaceDoc.bool(SpaceDoc.member(d, "remote_control")) {
                x.remoteControl = Sourced(rc ? "on" : "off", model.provenance["agents.\(a.name).remote_control"] ?? "the default")
            }
            x.delivery = SpaceDoc.string(SpaceDoc.member(SpaceDoc.member(d, "chat"), "delivery"))
            x.rooms = SpaceDoc.strings(SpaceDoc.member(SpaceDoc.member(d, "chat"), "rooms")).map { SpaceFormat.parseFullName($0)?.name ?? $0 }
            x.transcripts = Sourced(a.transcripts, model.provenance["agents.\(a.name).transcripts"] ?? "the default")
            x.resume = SpaceDoc.string(SpaceDoc.member(d, "resume"))
            x.memory = persisted("agent", a.name)
            x.secrets = SpaceDoc.strings(SpaceDoc.member(d, "secrets"))
            if SpaceDozable.isV32(doc) {
                x.home = SpaceDoc.bool(SpaceDoc.member(d, "home")) == true ? true : nil
                let fs = SpaceDoc.strings(SpaceDoc.member(d, "folders"))
                x.folders = fs.isEmpty ? nil : fs
            }
            if a.role == "manager" {
                i.refusals.append(Refusal(pointer: p, message: "a manager is an agent you keep: write external: { bot: NAME } for \(a.name)", code: "invalid"))
            }
            if !x.secrets.isEmpty {
                i.refusals.append(Refusal(pointer: p + "/secrets", message: "agent \(a.name): secrets for an agent Dozable starts come in a later version", code: "not-implemented"))
            }
            var notApplied: [String] = []
            if let m = x.model { notApplied.append("model \(m)") }
            // 928: applied to an agent on this Mac (its worker's record keeps it); not yet in a Sandbox.
            if let r = x.remoteControl, x.sandbox != nil { notApplied.append("Remote Control \(r.value) (\(r.source))") }
            if let dl = x.delivery { notApplied.append("chat delivery \(dl)") }
            if x.resume == "summary" { notApplied.append("resume: summary") }
            if !notApplied.isEmpty { i.notes.append("agent \(a.name): \(notApplied.joined(separator: ", ")) not applied in this version") }
            if let r = SpaceDoc.member(d, "requests") {
                i.requests.append(Request(agent: a.name, role: SpaceDoc.string(SpaceDoc.member(r, "role")), grants: SpaceDoc.strings(SpaceDoc.member(r, "grants")),
                                          reason: SpaceDoc.string(SpaceDoc.member(r, "reason")) ?? "", source: src(p + "/requests")))
            }
            // 791d-fix (G4): a kept No-fence agent — its Claude settings for its folder (read only, as 790c reads them; a guarded
            // run only through its seam) may say bypass, which needs your consent before the keeper restarts it.
            if x.keep == true, x.isolation?.value == "unfenced",
               let path = (x.folder.flatMap { f in i.folders.first { $0.name == f } } ?? i.folders.first(where: { $0.path != nil }))?.path,
               ClaudePermissionMode.settingsMode(workdir: (path as NSString).expandingTildeInPath, configDir: ClaudePermissionMode.configDir(ProcessInfo.processInfo.environment)) == "bypassPermissions" {
                x.bypassFromSettings = true
            }
            i.agents.append(x)
        }

        // Rooms: the main one is the space's name; another owned room `<space>-<name>`; an external one keeps its own.
        let roomResources = model.resources.filter { $0.section == .rooms }
        let mainName = roomResources.first { SpaceDoc.bool(SpaceDoc.member($0.def, "main")) == true }?.name
            ?? roomResources.first { $0.name == model.space }?.name
            ?? roomResources.first { $0.lifetime != "external" }?.name
        for r in roomResources {
            let isMain = r.name == mainName
            var chatRoom: String
            if let e = r.external {
                if SpaceDoc.bool(e) == true { chatRoom = r.name }
                else if let s = SpaceDoc.string(e) { chatRoom = SpaceFormat.parseFullName(s)?.name ?? s } else { chatRoom = r.name }
            } else {
                chatRoom = isMain ? model.space : prefixed(r.name, model.space)
            }
            i.rooms.append(Room(name: r.name, chatRoom: chatRoom, main: isMain, external: r.external != nil,
                                members: SpaceDoc.strings(SpaceDoc.member(r.def, "members")).map { SpaceFormat.parseFullName($0)?.name ?? $0 },
                                persisted: persisted("room", r.name)))
            if r.external == nil, SpaceDozable.lives(r.def) == "run" { run.append("room:" + chatRoom) }
        }
        // 756: what says `x-dozable.lifetime: run` of itself (the agents' maps carry `agent_defaults` beneath them).
        for r in model.resources where r.external == nil
            && SpaceDozable.lives(r.def) == "run" {
            switch r.section {
            case .folders: run.append("folder:" + r.name)
            case .sandboxes: if let x = i.sandboxes.first(where: { $0.name == r.name }) { run.append("sandbox:" + x.placeName) }
            default: break
            }
        }
        for a in model.agents where a.external == nil && SpaceDozable.lives(a.def) == "run" { run.append("agent:" + a.name) }
        i.runLifetime = run.isEmpty ? nil : run
        // 791d: space/3.2 keys this version reads and records but does not yet apply — each named, never silently.
        if SpaceDozable.isV32(doc) {
            // 791f: each schedule, added (or changed) by up — typed into its agent when due and the agent is idle. A
            // `prompt_file:` is read by the CLI as the file is (its text arrives as `prompt:`); one it could not read stays
            // a path, refused here (the daemon opens no file a space file names).
            for s in SpaceDoc.members(SpaceDoc.member(doc, "schedules")) where !s.key.hasPrefix("x-") {
                let v = s.value
                var q = ScheduleSpec(name: s.key)
                q.workspace = i.space
                q.to = SpaceDoc.string(SpaceDoc.member(v, "to"))
                q.every = SpaceDoc.string(SpaceDoc.member(v, "every")).flatMap(SpaceDozable.everySeconds)
                q.at = SpaceDoc.string(SpaceDoc.member(v, "at"))
                q.prompt = SpaceDoc.string(SpaceDoc.member(v, "prompt"))
                q.quiet = SpaceDoc.string(SpaceDoc.member(v, "quiet"))
                q.zone = SpaceDoc.string(SpaceDoc.member(v, "zone"))
                q.lives = SpaceDozable.lives(v)
                q.addedBy = "space"
                if let f = SpaceDoc.string(SpaceDoc.member(v, "prompt_file")) {
                    i.refusals.append(Refusal(pointer: "/schedules/\(s.key)/prompt_file",
                                              message: "schedule \(s.key): its prompt_file \(DisplayPath.tilde(f)) could not be read (a UTF-8 file of yours, at most 64 KiB)",
                                              code: "invalid"))
                    continue
                }
                if (i.ownedSchedules ?? []).isEmpty { i.ownedSchedules = [] }
                i.ownedSchedules?.append(q)
            }
            for a in model.agents where a.external == nil {
                guard let d = SpaceDoc.member(a.def, "directs") else { continue }
                i.notes.append("agent \(a.name): directs \(SpaceDoc.strings(d).joined(separator: ", ")) — recorded; directing comes in a later version")
            }
            if SpaceDoc.member(SpaceDoc.member(doc, "agent_defaults"), "instructions") != nil {
                i.notes.append("agent_defaults.instructions is recorded; adding it to each agent's prompt comes in a later version")
            }
            if SpaceDoc.member(SpaceDozable.briefMap(doc), "criteria") != nil {
                i.notes.append("brief.criteria is recorded; each run's criteria and their checks come in a later version")
            }
        }

        // Services and secrets: external only in this version.
        for r in model.resources where r.section == .services {
            if r.external == nil {
                // 791e: an owned service is planned and upped (`doz service` under the workspace).
                let d = r.def
                guard let cmd = SpaceDoc.string(SpaceDoc.member(d, "command")) else {
                    i.refusals.append(Refusal(pointer: r.pointer, message: "service \(r.name): an owned service needs its command", code: "invalid"))
                    continue
                }
                let ports: [Int] = (SpaceDoc.array(SpaceDoc.member(d, "ports")) ?? []).compactMap { v in SpaceDoc.int(v).map { Int($0) } }
                if ports.count > 1 { i.notes.append("service \(r.name): only its first port (\(ports[0])) is recorded in this version") }
                var health: String?
                let h = SpaceDoc.member(d, "health")
                if let u = SpaceDoc.string(SpaceDoc.member(h, "http")), let url = URL(string: u) {
                    health = "http:" + (url.path.isEmpty ? "/" : url.path)
                } else if SpaceDoc.member(h, "tcp") != nil { health = "tcp" }
                else if let c = SpaceDoc.string(SpaceDoc.member(h, "command")) { health = "command:" + c }
                if SpaceDoc.member(d, "env") != nil { i.notes.append("service \(r.name): env: is not applied in this version (a secret is --env-file VAR=FILE)") }
                let iso = SpaceDoc.string(SpaceDoc.member(d, "isolation")) == "unfenced" ? "unfenced" : "fenced"
                if (i.ownedServices ?? []).isEmpty { i.ownedServices = [] }
                i.ownedServices?.append(OwnedService(name: r.name, command: cmd, folder: SpaceDoc.string(SpaceDoc.member(d, "folder")),
                                                     port: ports.first, health: health, isolation: iso, lives: SpaceDozable.lives(d)))
            } else if let s = SpaceDoc.string(SpaceDoc.member(r.external, "session")) {
                i.services.append("\(r.name) (session: \(s))")
            } else if let u = SpaceDoc.string(SpaceDoc.member(r.external, "url")) {
                i.services.append("\(r.name) (\(u))")
            } else { i.services.append("\(r.name) (\(SpaceDoc.string(r.external) ?? r.name))") }
        }
        i.secrets = model.resources.filter { $0.section == .secrets }.map(\.name)

        // 766: the workspace's own permissions (`x-dozable.permissions`): each a request the plan shows — the owner grants.
        for (who, roles, grants) in SpaceDozable.permissions(doc) {
            let reason = "asked in x-dozable.permissions; the owner grants"
            let at = src("/" + SpaceDozable.key + "/permissions/" + who)
            if roles.isEmpty {
                if !grants.isEmpty { i.requests.append(Request(agent: who, role: nil, grants: grants, reason: reason, source: at)) }
            } else {
                for (k, role) in roles.enumerated() {
                    i.requests.append(Request(agent: who, role: role, grants: k == 0 ? grants : [], reason: reason, source: at))
                }
            }
        }
        // Approvals: a decider other than the owner is a request; `owner` is the default.
        let deciders = SpaceDoc.strings(SpaceDoc.at(doc, "/approvals/deciders"))
        i.deciders = deciders
        for d in deciders where d != "owner" {
            i.requests.append(Request(agent: d, role: "decider", grants: [], reason: "named a decider in approvals", source: src("/approvals/deciders")))
        }
        if !model.skipped.isEmpty {
            for s in model.skipped { i.notes.append("\(s.name) is only in profile \(s.profiles.joined(separator: ", ")): left out (--profile \(s.profiles[0]))") }
        }
        // 758: each use of the x-dozable form of a first-class 3.1 key, named (read for one release).
        i.notes += SpaceDozable.deprecatedUses(doc)
        if SpaceDoc.member(doc, "profiles") != nil || SpaceDoc.member(doc, "labels") != nil {
            i.notes.append("the space's labels and profiles are kept with the file; nothing else reads them in this version")
        }
        return i
    }

    /// `<space>-<name>`, unless the name already starts with `<space>-`.
    public static func prefixed(_ name: String, _ space: String) -> String {
        name == space || name.hasPrefix(space + "-") ? name : space + "-" + name
    }
}
