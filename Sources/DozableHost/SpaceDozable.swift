import DozableChat
import Foundation

// 758: space/3.1 — Dozable's keys, first-class (docs/engineering/workspace-model.md, "The space/3.1 keys"). 755 accepted
// them only under the `x-dozable` extension, one rule for all: the 3.1 key, unchanged in name and shape, one level down
// inside an `x-dozable` map at the place 3.1 puts it —
//
//     top level        x-dozable: { lifetime, brief, network, about, layout }
//     a folder         x-dozable: { main, lifetime }
//     an agent         x-dozable: { restart, network, external: { sandbox }, lifetime }
//     a room, sandbox  x-dozable: { lifetime }
//     agent_defaults   x-dozable: { isolation }
//
// so the 3.1 form is that key lifted out of its map. ONE table says which keys are first-class at each place (`firstClass`);
// the rest are HELD — still only under `x-dozable`, in either version, until their design is settled. space/3.1 is the
// MODEL-NEUTRAL keys only (model v3, option A): `brief`, `about` (its `title` replacing the top-level `title:`, which still
// reads with a note), `layout`, `network`, a folder's `main`, an agent's `restart`, `network` and `external: { sandbox }`.
// Persistence is not in 3.1: `lifetime` (top level and per resource) stays under `x-dozable`, never required; a top-level
// `lifetime:` in a 3.1 file is refused with the fix. (Persistence comes with a later version's own key.) Moving a held key
// first-class is moving it in the table: the validator checks a key by its place and name whichever form it is in
// (`SpaceValidator.Schema.dozValue`), every reader asks `member(_:_:at:)`, and `lift` writes the 3.1 form.
//
// In a `doz: space/3.1` file a first-class key is a key of the format; in a `doz: space/3` file it is refused with the fix
// (change the version line). The `x-dozable` form of a first-class key is read for one release, in either version, each use
// a note (`deprecatedUses`); both forms of one key is an error. Every other `x-` key is ignored as before; `x-dozable` itself
// is checked strictly. Nothing here changes the meaning of a space/3 key.

public enum SpaceDozable {
    public static let key = "x-dozable"

    /// Where a 3.1 key is written.
    public enum Place: String, CaseIterable, Sendable {
        case top, folder, agent, room, sandbox, agentDefaults

        /// What `x-dozable` holds here (the x-dozable form: every 3.1 key, first-class or held).
        public var dozableKeys: [String] {
            switch self {
            case .top: ["lifetime", "brief", "network", "about", "layout", "permissions", "places", "feeds", "schedules", "workers"]
            case .folder: ["main", "lifetime"]
            case .agent: ["restart", "network", "external", "lifetime", "keep"]
            case .room, .sandbox: ["lifetime"]
            case .agentDefaults: ["isolation", "instructions"]
            }
        }

        /// 791d: what space/3.2 adds first-class here (on top of 3.1's): persistence by owner (`lives`), places, schedules,
        /// kept agents, an agent's named folders and its lasting home, the instructions every agent shares.
        public var firstClass32: [String] {
            switch self {
            case .top: ["lives", "places", "schedules"]
            case .folder: ["lives", "worktrees"]
            case .room, .sandbox: ["lives"]
            case .agent: ["lives", "keep", "folders", "home", "directs"]
            case .agentDefaults: ["instructions"]
            }
        }

        /// The first-class keys of a file of this version.
        public func firstClass(v32: Bool) -> [String] { v32 ? firstClass31 + firstClass32 : firstClass31 }

        /// The keys space/3.1 has first-class here. HELD (x-dozable only): the lifetime (top level and the per-resource
        /// `lifetime: run` — persistence is not a 3.1 key), `agent_defaults.isolation: vm`. An agent's `external` is a space/3
        /// key already; its `{ sandbox: NAME }` form is the 3.1 one (checked in `SpaceValidator.Schema.agent`).
        public var firstClass31: [String] {
            switch self {
            case .top: ["brief", "about", "layout", "network"]
            case .folder: ["main"]
            case .agent: ["restart", "network", "external"]
            case .room, .sandbox, .agentDefaults: []
            }
        }

        /// Every key a READER takes first-class here (any version: a file the validator accepted says only its own).
        public var firstClass: [String] { firstClass31 + firstClass32 }

        /// What a note calls the place.
        func words(_ name: String?) -> String {
            switch self {
            case .top: "the top level"
            case .folder: "folder \"\(name ?? "")\""
            case .agent: "agent \"\(name ?? "")\""
            case .room: "room \"\(name ?? "")\""
            case .sandbox: "sandbox \"\(name ?? "")\""
            case .agentDefaults: "agent_defaults"
            }
        }
    }

    public static let briefKeys = ["text", "file", "refs", "addenda"]
    /// 766: an addendum of the work description, as the document writes it.
    public static let addendumKeys = ["run", "at", "by", "text"]
    public static let networkKeys = ["preset", "allow"]

    /// 766: the roles `x-dozable.permissions` may ask for (the owner's role is never an agent's).
    public static var requestableRoles: [String] { RoleTable.names.filter { $0 != "owner" } }

    /// Why `w` cannot be asked for in `x-dozable.permissions` (nil: a role, or a permission id).
    public static func permissionRefusal(_ w: String) -> String? {
        if requestableRoles.contains(w) || GrantPermissions.isKnown(w) { return nil }
        return "not a role or a permission"
    }

    /// `x-dozable.permissions` read: identity → its roles and its permissions, in the file's order.
    public static func permissions(_ doc: JValue?) -> [(identity: String, roles: [String], grants: [String])] {
        SpaceDoc.members(SpaceDoc.member(of(doc), "permissions")).map { m in
            let words = SpaceDoc.strings(m.value)
            return (m.key, words.filter { requestableRoles.contains($0) }, words.filter { GrantPermissions.isKnown($0) })
        }
    }
    public static let aboutKeys = ["title", "summary", "description", "icon", "tags", "category", "needs"]
    public static let externalKeys = ["sandbox"]

    /// 791d: a schedule's period in seconds (`15m`, `2h`, `1d`, `90s`; nil: not one).
    public static func everySeconds(_ s: String) -> Int? {
        guard let u = s.last, let n = Int(s.dropLast()), n > 0 else { return nil }
        switch u { case "s": return n; case "m": return n * 60; case "h": return n * 3600; case "d": return n * 86400; default: return nil }
    }

    /// 791d-fix (G2): `at:` — `:MM` (that minute of every hour) or `HH:MM` (that time each day), comma-separated, as
    /// (hour or nil, minute) pairs (nil: not that, or none).
    public static func clockTimes(_ s: String) -> [(hour: Int?, minute: Int)]? {
        var out: [(hour: Int?, minute: Int)] = []
        for part in s.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if part.hasPrefix(":"), part.count == 3, let m = Int(part.dropFirst()), (0...59).contains(m) { out.append((nil, m)); continue }
            let hm = part.split(separator: ":")
            guard part.count == 5, hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
            out.append((h, m))
        }
        return out.isEmpty ? nil : out
    }

    /// 791d: quiet hours `HH:MM-HH:MM` as minutes of the day (nil: not that).
    public static func quietHours(_ s: String) -> (from: Int, to: Int)? {
        let p = s.split(separator: "-").map(String.init)
        func minutes(_ t: String) -> Int? {
            let hm = t.split(separator: ":").compactMap { Int($0) }
            guard hm.count == 2, (0...23).contains(hm[0]), (0...59).contains(hm[1]), t.count == 5 else { return nil }
            return hm[0] * 60 + hm[1]
        }
        guard p.count == 2, let a = minutes(p[0]), let b = minutes(p[1]), a != b else { return nil }
        return (a, b)
    }

    /// `standing`: every owned thing persists (scratch folders too); `runs`: the format's run model.
    public static let lifetimes = ["standing", "runs"]
    /// A read document with no lifetime is read as `runs` (today's meaning of a space file).
    public static let defaultLifetime = "runs"
    public static let restarts = ["no", "on-failure"]
    /// 791d: space/3.2's `restart: always` (any exit, `/exit` included — what a kept agent does).
    public static let restarts32 = ["no", "on-failure", "always"]
    /// 791d: who owns a resource — the workspace (lives `up` → `down`, its data until `--purge`) or the run (`finish`).
    public static let lives = ["workspace", "run"]
    /// 791d: a schedule's keys (`schedules: {NAME: {to, every, prompt | prompt_file, quiet?}}`, 791f's shape).
    public static let scheduleKeys = ["to", "every", "at", "prompt", "prompt_file", "quiet", "zone"]
    /// 791d: a standing criterion of the brief (`brief.criteria`).
    public static let criterionKeys = ["id", "text", "check"]
    /// 790a: `x-dozable.keep` (held — a space/3.2 key later): `{ at_login?: bool }` keeps the agent running.
    public static let keepKeys = ["at_login"]
    /// 803: `x-dozable.workers` (held, top level): `{ bypass?: bool }` — its No-fence Claude Code workers start with their
    /// permissions bypassed (`WorkspaceDefaults.workerBypass`). Read by the CLI's merge and planned by the daemon.
    public static let workersKeys = ["bypass"]
    public static let networks = ["locked", "standard", "open"]
    public static let defaultsIsolations = ["fenced", "vm"]

    // MARK: the version line

    /// The file is space/3.1 OR LATER: its first-class 3.1 keys are the format's.
    public static func isV31(_ doc: JValue?) -> Bool {
        let d = SpaceDoc.string(SpaceDoc.member(doc, "doz"))
        return d == SpaceFormat.doz31 || d == SpaceFormat.defaultsDoz31 || isV32(doc)
    }

    /// 791d: the file is space/3.2.
    public static func isV32(_ doc: JValue?) -> Bool {
        let d = SpaceDoc.string(SpaceDoc.member(doc, "doz"))
        return d == SpaceFormat.doz32 || d == SpaceFormat.defaultsDoz32
    }

    // MARK: reading — both forms

    /// The `x-dozable` map of `v` (nil: none).
    public static func of(_ v: JValue?) -> JValue? { SpaceDoc.member(v, key) }

    /// A 3.1 key of the map `v` at `place`: the first-class key when it is one there and written, else its `x-dozable` form.
    public static func member(_ v: JValue?, _ k: String, at place: Place) -> JValue? {
        if place.firstClass.contains(k), let x = SpaceDoc.member(v, k) { return x }
        return SpaceDoc.member(of(v), k)
    }

    /// 803: `x-dozable.workers.bypass` as written (nil: not written).
    public static func workerBypass(_ doc: JValue?) -> Bool? {
        SpaceDoc.bool(SpaceDoc.member(SpaceDoc.member(of(doc), "workers"), "bypass"))
    }

    /// The document's lifetime as written (nil: it says none): 3.2's `lives:` (workspace → `standing`, run → `runs`), else
    /// the held `x-dozable.lifetime`.
    public static func lifetime(_ doc: JValue?) -> String? {
        if let l = SpaceDoc.string(SpaceDoc.member(doc, "lives")) { return l == "workspace" ? "standing" : l == "run" ? "runs" : l }
        return SpaceDoc.string(member(doc, "lifetime", at: .top))
    }
    /// What a reader takes it to be: as written, else the version's default — space/3 and 3.1 `runs`, space/3.2 `standing`
    /// (an old file never changes meaning: the format author's per-version default).
    public static func effectiveLifetime(_ doc: JValue?) -> String { lifetime(doc) ?? (isV32(doc) ? "standing" : defaultLifetime) }

    /// 791d: what a resource's own map says of who owns it — `lives:` (3.2), else the held `x-dozable.lifetime: run` (nil:
    /// it says nothing; the document's default applies).
    public static func lives(_ def: JValue?) -> String? {
        if let l = SpaceDoc.string(SpaceDoc.member(def, "lives")) { return l }
        return SpaceDoc.string(SpaceDoc.member(of(def), "lifetime")) == "run" ? "run" : nil
    }

    /// The brief's map form (`{text}` / `{file}`, with `refs`): the first-class `brief:` when it is a map, else
    /// `x-dozable.brief`. A first-class string brief is space/3's brief file (`SpaceDoc.string(member(doc, "brief"))`).
    public static func briefMap(_ doc: JValue?) -> JValue? {
        if let b = SpaceDoc.member(doc, "brief"), SpaceDoc.isMap(b) { return b }
        return SpaceDoc.member(of(doc), "brief")
    }

    /// 791d: the document's declared places — space/3.2's first-class `places:`, else the held `x-dozable.places` — and
    /// the pointer they are at.
    public static func declaredPlaces(_ doc: JValue?) -> (map: JValue?, base: String) {
        if let p = SpaceDoc.member(doc, "places") { return (p, "/places") }
        return (SpaceDoc.member(of(doc), "places"), "/" + key + "/places")
    }

    // MARK: the places of a document

    /// Every map a 3.1 key may be written in: its place, its pointer, the resource's name, the map.
    public static func places(_ doc: JValue?) -> [(place: Place, pointer: String, name: String?, map: JValue)] {
        var out: [(Place, String, String?, JValue)] = []
        guard let doc, SpaceDoc.isMap(doc) else { return out }
        out.append((.top, "", nil, doc))
        if let ad = SpaceDoc.member(doc, "agent_defaults"), SpaceDoc.isMap(ad) { out.append((.agentDefaults, "/agent_defaults", nil, ad)) }
        let sections: [(Place, String, JValue?)] = [
            (.folder, "/folders", SpaceDoc.member(doc, "folders")), (.agent, "/agents", SpaceDoc.member(doc, "agents")),
            (.sandbox, "/sandboxes", SpaceDoc.member(doc, "sandboxes")),
            (.room, "/chat/rooms", SpaceDoc.member(SpaceDoc.member(doc, "chat"), "rooms")),
        ]
        for (place, base, section) in sections {
            for m in SpaceDoc.members(section) where !m.key.hasPrefix("x-") && SpaceDoc.isMap(m.value) {
                out.append((place, SpaceDoc.join(base, m.key), m.key, m.value))
            }
        }
        return out
    }

    /// Each use of the `x-dozable` form of a first-class key, as a note naming the 3.1 key (read for one release), and a 3.1
    /// file's top-level `title:` (space/3.1's `about.title`). `x-dozable.lifetime` is no such use: the lifetime is not a
    /// 3.1 key, so it gets no note.
    public static func deprecatedUses(_ doc: JValue?) -> [String] {
        let v31 = isV31(doc), v32 = isV32(doc)
        var out: [String] = []
        for p in places(doc) {
            for m in SpaceDoc.members(of(p.map)) where p.place.firstClass(v32: v32).contains(m.key) {
                let at = p.place == .top ? "at the top level" : "on \(p.place.words(p.name))"
                out.append("\(p.place == .top ? "" : "\(p.place.words(p.name)): ")x-dozable.\(m.key) is read for this release only: write \(m.key): \(at)"
                           + (v31 ? "" : ", with the version line doz: space/3.1"))
            }
        }
        // The held `agent_defaults.x-dozable.isolation: vm` is space/3.1's `where: sandbox` under another name (a note only:
        // isolation stays fenced or unfenced, and the held key is read as before).
        if SpaceDoc.string(SpaceDoc.member(of(SpaceDoc.member(doc, "agent_defaults")), "isolation")) == "vm" {
            out.append("x-dozable.isolation: vm is space/3.1's agent_defaults.where: sandbox")
        }
        if v31, SpaceDoc.member(doc, "title") != nil, SpaceDoc.member(SpaceDoc.member(doc, "about"), "title") == nil {
            out.append("title is read for this release only: space/3.1 writes it as about.title (about: { title: … })")
        }
        // 791d: space/3.2's persistence is `lives:` — the held lifetime and `persist:` are read for this release, each said.
        if v32 {
            for p in places(doc) where SpaceDoc.member(of(p.map), "lifetime") != nil {
                let v = SpaceDoc.string(SpaceDoc.member(of(p.map), "lifetime")) ?? ""
                let say = p.place == .top ? (v == "standing" ? "workspace" : "run") : "run"
                out.append("\(p.place == .top ? "" : "\(p.place.words(p.name)): ")x-dozable.lifetime is read for this release only: space/3.2 writes lives: \(say)")
            }
            if SpaceDoc.member(doc, "persist") != nil {
                out.append("persist: is read for this release only: space/3.2 writes lives: workspace on each resource it keeps")
            }
        }
        return out
    }

    // MARK: writing — the 3.1 form

    /// The document in its 3.1 form: the version line `space/3.1` (a `space/3` one; a defaults file's likewise), every
    /// first-class key lifted out of its `x-dozable` map, in that map's place (an empty map then goes), and a top-level
    /// `title:` moved into `about.title`. A key already written first-class is kept and its `x-dozable` copy dropped. Held
    /// keys (the lifetime among them) stay under `x-dozable`. Pure.
    public static func lift(_ doc: JValue) -> JValue {
        func liftMap(_ v: JValue, _ place: Place) -> JValue {
            guard case .object(let ms) = v, let x = of(v), case .object(let xs) = x else { return v }
            let lifted = xs.filter { place.firstClass31.contains($0.key) }
            guard !lifted.isEmpty else { return v }
            let kept = xs.filter { !place.firstClass31.contains($0.key) }
            var out: [JMember] = []
            for m in ms {
                if m.key == key {
                    for l in lifted where SpaceDoc.member(v, l.key) == nil { out.append(l) }
                    if !kept.isEmpty { out.append(JMember(key, .object(kept))) }
                } else { out.append(m) }
            }
            return .object(out)
        }
        func section(_ v: JValue?, _ place: Place) -> JValue? {
            guard case .object(let ms) = v else { return v }
            return .object(ms.map { m in m.key.hasPrefix("x-") ? m : JMember(m.key, liftMap(m.value, place)) })
        }
        guard case .object = doc else { return doc }
        var top = liftMap(doc, .top)
        guard case .object(var ms) = top else { return top }
        for i in ms.indices {
            switch ms[i].key {
            case "doz":
                if SpaceDoc.string(ms[i].value) == SpaceFormat.doz { ms[i].value = .string(SpaceFormat.doz31) }
                if SpaceDoc.string(ms[i].value) == SpaceFormat.defaultsDoz { ms[i].value = .string(SpaceFormat.defaultsDoz31) }
            case "agent_defaults": ms[i].value = liftMap(ms[i].value, .agentDefaults)
            case "folders": ms[i].value = section(ms[i].value, .folder) ?? ms[i].value
            case "agents": ms[i].value = section(ms[i].value, .agent) ?? ms[i].value
            case "sandboxes": ms[i].value = section(ms[i].value, .sandbox) ?? ms[i].value
            case "chat":
                if case .object(var c) = ms[i].value, let r = c.firstIndex(where: { $0.key == "rooms" }) {
                    c[r].value = section(c[r].value, .room) ?? c[r].value
                    ms[i].value = .object(c)
                }
            default: break
            }
        }
        // A top-level `title:` is about.title in 3.1 (a title about already says wins; the other is dropped).
        if let t = ms.firstIndex(where: { $0.key == "title" }) {
            let title = ms[t].value
            ms.remove(at: t)
            if let a = ms.firstIndex(where: { $0.key == "about" }), case .object(var about) = ms[a].value {
                if !about.contains(where: { $0.key == "title" }) { about.insert(JMember("title", title), at: 0) }
                ms[a].value = .object(about)
            } else {
                let at = (ms.firstIndex { $0.key == "brief" } ?? ms.firstIndex { $0.key == "owner" } ?? ms.firstIndex { $0.key == "space" }).map { $0 + 1 } ?? ms.count
                ms.insert(JMember("about", .object([JMember("title", title)])), at: at)
            }
        }
        top = .object(ms)
        return top
    }
}

// MARK: 791d — space/3.2's forms

extension SpaceDozable {
    /// One map with `edit` applied to its members (nil: not a map).
    static func editMap(_ v: JValue?, _ edit: (inout [JMember]) -> Void) -> JValue? {
        guard case .object(var ms)? = v else { return v }
        edit(&ms)
        return .object(ms)
    }

    /// Each resource map of a section edited (`x-` keys kept as they are).
    static func editSection(_ v: JValue?, _ edit: (inout [JMember]) -> Void) -> JValue? {
        guard case .object(let ms)? = v else { return v }
        return .object(ms.map { m in m.key.hasPrefix("x-") ? m : JMember(m.key, editMap(m.value, edit) ?? m.value) })
    }

    /// Move `key` out of a map's `x-dozable` to the map itself (first-class wins when both are written); an emptied
    /// `x-dozable` goes.
    static func liftKey(_ ms: inout [JMember], _ k: String, as newKey: String? = nil, map: (JValue) -> JValue? = { $0 }) {
        guard let xi = ms.firstIndex(where: { $0.key == key }), case .object(var x) = ms[xi].value,
              let i = x.firstIndex(where: { $0.key == k }) else { return }
        let v = x.remove(at: i).value
        if x.isEmpty { ms.remove(at: xi) } else { ms[xi].value = .object(x) }
        let name = newKey ?? k
        guard !ms.contains(where: { $0.key == name }), let nv = map(v) else { return }
        ms.insert(JMember(name, nv), at: xi)   // where the held map was (before it, when it stays)
    }

    /// Put `k: v` into a map's `x-dozable` (made after the map's last key when missing).
    static func holdKey(_ ms: inout [JMember], _ k: String, _ v: JValue) {
        if let xi = ms.firstIndex(where: { $0.key == key }), case .object(var x) = ms[xi].value {
            x.removeAll { $0.key == k }
            x.append(JMember(k, v))
            ms[xi].value = .object(x)
        } else { ms.append(JMember(key, .object([JMember(k, v)]))) }
    }

    /// The document in its space/3.2 form (what `doz workspace doc` writes): the version line `space/3.2`; every 3.1 key
    /// lifted (`lift`); the 3.2 keys lifted out of `x-dozable` — the lifetime as `lives:` (standing → workspace, runs →
    /// run; always written at the top, per resource only `lives: run` where it differs), places, schedules, an agent's
    /// keep, agent_defaults' instructions. `persist:` stays as written (read with a note). Pure.
    public static func lift32(_ doc: JValue) -> JValue {
        guard case .object = doc else { return doc }
        let topLives = effectiveLifetime(doc) == "standing" ? "workspace" : "run"
        guard case .object(var ms) = lift(doc) else { return doc }
        for i in ms.indices where ms[i].key == "doz" {
            let d = SpaceDoc.string(ms[i].value)
            if d == SpaceFormat.doz31 || d == SpaceFormat.doz { ms[i].value = .string(SpaceFormat.doz32) }
            if d == SpaceFormat.defaultsDoz31 || d == SpaceFormat.defaultsDoz { ms[i].value = .string(SpaceFormat.defaultsDoz32) }
        }
        // The top: lives (always), places, schedules.
        liftKey(&ms, "lifetime", as: "lives") { _ in nil }
        if !ms.contains(where: { $0.key == "lives" }) {
            let at = (["network", "layout", "about", "brief", "owner", "space"].lazy.compactMap { k in ms.firstIndex { $0.key == k } }.first).map { $0 + 1 } ?? ms.count
            ms.insert(JMember("lives", .string(topLives)), at: at)
        }
        liftKey(&ms, "places")
        liftKey(&ms, "schedules")
        // persist: → lives: workspace on each resource it names (an entry naming a path, or nothing owned, stays).
        var keep: [String: Set<String>] = [:]   // section → names
        if let pi = ms.firstIndex(where: { $0.key == "persist" }), case .object(var entries) = ms[pi].value {
            let sections = ["folder": "folders", "agent": "agents", "room": "rooms", "sandbox": "sandboxes"]
            func owned(_ section: String, _ name: String) -> Bool {
                let sec = section == "rooms" ? SpaceDoc.member(SpaceDoc.member(doc, "chat"), "rooms") : SpaceDoc.member(doc, section)
                guard let d = SpaceDoc.member(sec, name) else { return false }
                return SpaceDoc.member(d, "external") == nil
            }
            entries.removeAll { e in
                let ms = SpaceDoc.members(e.value)
                guard ms.count == 1, let sec = sections[ms[0].key], let n = SpaceDoc.string(ms[0].value), owned(sec, n) else { return false }
                keep[sec, default: []].insert(n)
                return true
            }
            if entries.isEmpty { ms.remove(at: pi) } else { ms[pi].value = .object(entries) }
        }
        // layout entries: `sandboxes:` → `places:`.
        if let li = ms.firstIndex(where: { $0.key == "layout" }) {
            ms[li].value = editSection(ms[li].value) { e in
                if let i = e.firstIndex(where: { $0.key == "sandboxes" }), !e.contains(where: { $0.key == "places" }) { e[i] = JMember("places", e[i].value) }
            } ?? ms[li].value
        }
        func resource(_ m: inout [JMember]) {
            liftKey(&m, "lifetime", as: "lives") { SpaceDoc.string($0) == "run" ? .string("run") : nil }
            if topLives == "run", let i = m.firstIndex(where: { $0.key == "lives" }), SpaceDoc.string(m[i].value) == "run" { m.remove(at: i) }
        }
        /// Each resource of a section, with `lives: workspace` written where persist: kept it (and it differs).
        func section(_ v: JValue?, _ name: String, _ more: @escaping (inout [JMember]) -> Void = { _ in }) -> JValue? {
            guard case .object(let rs)? = v else { return v }
            return .object(rs.map { r in
                guard !r.key.hasPrefix("x-") else { return r }
                return JMember(r.key, editMap(r.value) { m in
                    resource(&m); more(&m)
                    if topLives == "run", keep[name]?.contains(r.key) == true, !m.contains(where: { $0.key == "lives" }) {
                        let at = m.firstIndex { $0.key == key } ?? m.count
                        m.insert(JMember("lives", .string("workspace")), at: at)
                    }
                } ?? r.value)
            })
        }
        for i in ms.indices {
            switch ms[i].key {
            case "folders", "sandboxes": ms[i].value = section(ms[i].value, ms[i].key) ?? ms[i].value
            case "agents": ms[i].value = section(ms[i].value, "agents") { m in liftKey(&m, "keep") } ?? ms[i].value
            case "agent_defaults": ms[i].value = editMap(ms[i].value) { m in liftKey(&m, "instructions") } ?? ms[i].value
            case "chat":
                ms[i].value = editMap(ms[i].value) { c in
                    if let r = c.firstIndex(where: { $0.key == "rooms" }) { c[r].value = section(c[r].value, "rooms") ?? c[r].value }
                } ?? ms[i].value
            default: break
            }
        }
        return .object(ms)
    }

    /// A space/3.2 document in the 3.1 form (the picture's renderer, at its pin, reads 3.1): its 3.2 keys held under
    /// `x-dozable` where 3.1 holds them, the rest it has no word for left out (an agent's folders and home, the brief's
    /// criteria, shared instructions); `restart: always` drawn as on-failure. Pure; never planned or saved.
    public static func lower32(_ doc: JValue) -> JValue {
        guard isV32(doc), case .object(var ms) = doc else { return doc }
        for i in ms.indices where ms[i].key == "doz" {
            ms[i].value = .string(SpaceDoc.string(ms[i].value) == SpaceFormat.defaultsDoz32 ? SpaceFormat.defaultsDoz31 : SpaceFormat.doz31)
        }
        let top = effectiveLifetime(doc)
        ms.removeAll { $0.key == "lives" }
        holdKey(&ms, "lifetime", .string(top))
        for k in ["places", "schedules"] {
            if let i = ms.firstIndex(where: { $0.key == k }) { let v = ms.remove(at: i).value; holdKey(&ms, k, v) }
        }
        func resource(_ m: inout [JMember]) {
            if let i = m.firstIndex(where: { $0.key == "lives" }) {
                let v = SpaceDoc.string(m.remove(at: i).value)
                if v == "run" { holdKey(&m, "lifetime", .string("run")) }
            }
        }
        for i in ms.indices {
            switch ms[i].key {
            case "layout":
                ms[i].value = editSection(ms[i].value) { e in
                    if let p = e.firstIndex(where: { $0.key == "places" }), !e.contains(where: { $0.key == "sandboxes" }) { e[p] = JMember("sandboxes", e[p].value) }
                } ?? ms[i].value
            case "brief": ms[i].value = editMap(ms[i].value) { b in b.removeAll { $0.key == "criteria" } } ?? ms[i].value
            case "folders", "sandboxes": ms[i].value = editSection(ms[i].value, resource) ?? ms[i].value
            case "agents":
                ms[i].value = editSection(ms[i].value) { m in
                    resource(&m)
                    m.removeAll { $0.key == "folders" || $0.key == "home" || $0.key == "directs" }
                    if let k = m.firstIndex(where: { $0.key == "keep" }) { let v = m.remove(at: k).value; holdKey(&m, "keep", v) }
                    if let r = m.firstIndex(where: { $0.key == "restart" }), SpaceDoc.string(m[r].value) == "always" { m[r].value = .string("on-failure") }
                } ?? ms[i].value
            case "agent_defaults": ms[i].value = editMap(ms[i].value) { m in m.removeAll { $0.key == "instructions" } } ?? ms[i].value
            case "chat":
                ms[i].value = editMap(ms[i].value) { c in
                    if let r = c.firstIndex(where: { $0.key == "rooms" }) { c[r].value = editSection(c[r].value, resource) ?? c[r].value }
                } ?? ms[i].value
            default: break
            }
        }
        return .object(ms)
    }
}

extension SpaceValidator.Schema {
    /// A map with only these keys (an unknown one named, with a suggestion); `label` is what the message calls the map.
    mutating func strictMap(_ v: JValue, _ p: String, _ known: [String], _ label: String) -> Bool {
        guard type(v, "object", p) else { return false }
        for m in SpaceDoc.members(v) where !known.contains(m.key) {
            let dym = SpaceFormat.didYouMean(m.key, known)
            let hint = m.key == "params" ? "params: belongs to a template, never to a stored document"
                : "\(label) holds: \(known.joined(separator: ", "))"
            err(SpaceDoc.join(p, m.key), "unknown key \"\(m.key)\" in \(label)" + (dym.map { " (did you mean \"\($0)\"?)" } ?? ""), hint, key: true)
        }
        return true
    }

    /// 774: `x-dozable.places: {NAME: {isolation, image?, cpus?, memory?, view?, network?, credentials?, external?}}` — each a
    /// Place (`WorkspacePlace`). A fenced place is a policy each session gets its own fence of; an unfenced one enforces
    /// nothing, so it declares no view, network or credentials ("none: acts as you"); an external one is an adopted sandbox,
    /// `external: {sandbox: NAME}`, and says nothing else. `mac` and `sandbox` are `where:`'s keywords, never a place.
    mutating func places(_ x: JValue, _ q: String) {
        guard type(x, "object", q) else { return }
        for m in SpaceDoc.members(x) {
            let r = SpaceDoc.join(q, m.key), v = m.value
            if !SpaceFormat.isName(m.key) {
                err(r, "\"\(m.key)\" can't be a place's name", "names are a lower-case letter, then lower-case letters, digits and -", key: true); continue
            }
            if WorkspacePlace.reserved.contains(m.key) {
                err(r, "\"\(m.key)\" can't be a place's name: where: reads it as a keyword", "pick another name (mac is this Mac; sandbox is the workspace's own VM)", key: true)
                continue
            }
            guard strictMap(v, r, WorkspacePlace.keys + (v32 ? ["lives"] : []), "place \"\(m.key)\"") else { continue }
            // 791d: a place's owner (space/3.2) — a VM place that lives with the run is removed at the run's end.
            if let l = SpaceDoc.member(v, "lives") {
                oneOf(l, SpaceDozable.lives, r + "/lives")
                if SpaceDoc.member(v, "external") != nil {
                    err(r + "/lives", "place \"\(m.key)\" is an external sandbox, so nobody here owns it: lives can't apply", "remove lives:")
                }
            }
            if let e = SpaceDoc.member(v, "external") {
                guard strictMap(e, r + "/external", SpaceDozable.externalKeys, "an external place") else { continue }
                guard let s = SpaceDoc.member(e, "sandbox") else { err(r + "/external", "an external place is { sandbox: NAME }"); continue }
                text(s, r + "/external/sandbox", nonEmpty: true)
                if let i = SpaceDoc.member(v, "isolation"), SpaceDoc.string(i) != "vm" {
                    err(r + "/isolation", "place \"\(m.key)\" is an external sandbox, so its isolation is vm", "remove isolation:, or write isolation: vm")
                }
                for k in WorkspacePlace.keys where k != "external" && k != "isolation" && SpaceDoc.member(v, k) != nil {
                    err(SpaceDoc.join(r, k), "place \"\(m.key)\" is an external sandbox, so \"\(k)\" can't apply",
                        "an external place is only referenced: it keeps its own \(k == "view" ? "folders" : k); remove \"\(k)\"", key: true)
                }
                continue
            }
            guard let iso = SpaceDoc.member(v, "isolation") else {
                err(r, "place \"\(m.key)\" needs its isolation", "write isolation: vm, fenced or unfenced — or external: { sandbox: NAME } for a sandbox that exists already")
                continue
            }
            oneOf(iso, WorkspacePlace.isolations, r + "/isolation")
            let isolation = SpaceDoc.string(iso) ?? ""
            if isolation != "vm" {
                for k in WorkspacePlace.vmKeys where SpaceDoc.member(v, k) != nil {
                    err(SpaceDoc.join(r, k), "place \"\(m.key)\" is \(isolation), so \"\(k)\" can't apply", "only a vm place has an image, cpus and memory", key: true)
                }
            }
            if isolation == "unfenced" {
                for k in WorkspacePlace.policyKeys where SpaceDoc.member(v, k) != nil {
                    err(SpaceDoc.join(r, k), "place \"\(m.key)\" is unfenced, so it can't declare \(k): it enforces nothing (\(WorkspacePlace.actsAsYou))",
                        "remove \(k):, or fence the place (isolation: fenced) to have one", key: true)
                }
                continue
            }
            if let i = SpaceDoc.member(v, "image") { text(i, r + "/image", nonEmpty: true) }
            if let c = SpaceDoc.member(v, "cpus"), type(c, "integer", r + "/cpus"), let n = SpaceDoc.int(c), n < 1 { err(r + "/cpus", "\(n) is out of range: must be >= 1") }
            if let mem = SpaceDoc.member(v, "memory") { pattern(mem, "memory", r + "/memory") }
            if let vw = SpaceDoc.member(v, "view"), type(vw, "object", r + "/view") {
                for f in SpaceDoc.members(vw) { oneOf(f.value, SpaceFormat.accesses, SpaceDoc.join(r + "/view", f.key)) }
            }
            if let n = SpaceDoc.member(v, "network") { dozableNetwork(n, r + "/network") }
            if let c = SpaceDoc.member(v, "credentials") { strings(c, r + "/credentials", nonEmpty: true); notEmpty(c, r + "/credentials", "credentials") }
        }
    }

    /// `x-dozable` is a map with only these keys.
    mutating func dozableMap(_ v: JValue, _ p: String, _ known: [String]) -> Bool { strictMap(v, p, known, "x-dozable") }

    mutating func dozableNetwork(_ v: JValue, _ p: String) {
        if SpaceDoc.string(v) != nil { oneOf(v, SpaceDozable.networks, p); return }
        guard SpaceDoc.isMap(v) else { noForm(v, p, ["text", "a map"]); return }
        _ = strictMap(v, p, SpaceDozable.networkKeys, "network")
        if let x = SpaceDoc.member(v, "preset") { oneOf(x, SpaceDozable.networks, p + "/preset") }
        if let a = SpaceDoc.member(v, "allow") {
            strings(a, p + "/allow", nonEmpty: true)
            notEmpty(a, p + "/allow", "network.allow", "omit allow, or use preset: locked")
        }
    }

    /// A list that, when written, holds at least one item.
    mutating func notEmpty(_ v: JValue, _ p: String, _ label: String, _ hint: String = "list at least one, or leave it out") {
        if let a = SpaceDoc.array(v), a.isEmpty { err(p, "\(label) can't be empty", hint) }
    }

    /// 791d: `schedules: {NAME: {to: AGENT, every: 15m, prompt: TEXT | prompt_file: F, quiet?: "20:00-06:00"}}` — a prompt
    /// sent to an agent on a timer (791f's shape; the agent is checked against `agents:` in the rules).
    mutating func schedules(_ x: JValue, _ q: String) {
        guard type(x, "object", q) else { return }
        for m in SpaceDoc.members(x) where !m.key.hasPrefix("x-") {
            let r = SpaceDoc.join(q, m.key), v = m.value
            if !SpaceFormat.isName(m.key) { err(r, "\"\(m.key)\" can't be a schedule's name", "names are a lower-case letter, then lower-case letters, digits and -", key: true); continue }
            guard strictMap(v, r, SpaceDozable.scheduleKeys, "schedule \"\(m.key)\"") else { continue }
            if let t = SpaceDoc.member(v, "to") { text(t, r + "/to", nonEmpty: true) } else { err(r, "schedule \"\(m.key)\" needs to: — the agent it prompts") }
            // 791d-fix (G2): how often (`every: 15m`) or at clock times (`at: ":04,:19,:34,:49"`, `"09:00"`) — one of them.
            let when = ["every", "at"].filter { SpaceDoc.member(v, $0) != nil }
            if when.count != 1 {
                err(r, when.isEmpty ? "schedule \"\(m.key)\" needs every: or at: — how often (15m, 2h, 1d) or at what times (\":04,:34\", \"09:00\")"
                                    : "schedule \"\(m.key)\" is every: or at:, not both")
            }
            if let e = SpaceDoc.member(v, "every") {
                if let s = SpaceDoc.string(e), let secs = SpaceDozable.everySeconds(s) {
                    if secs < 60 { err(r + "/every", "every \(s) is too often: at least 1m") }
                } else { err(r + "/every", "\"\(SpaceDoc.string(e) ?? SpaceDoc.typeName(e))\" is not a period", "a number and a unit: 15m, 2h, 1d") }
            }
            if let a = SpaceDoc.member(v, "at"), SpaceDoc.string(a).flatMap(SpaceDozable.clockTimes) == nil {
                err(r + "/at", "\"\(SpaceDoc.string(a) ?? SpaceDoc.typeName(a))\" is not clock times",
                    "minutes past each hour (\":04,:19,:34,:49\") or times of day (\"09:00,17:30\"), comma-separated")
            }
            // G3: the zone its times and quiet hours are in (nil: this Mac's).
            if let z = SpaceDoc.member(v, "zone"), SpaceDoc.string(z).flatMap({ TimeZone(identifier: $0) }) == nil {
                err(r + "/zone", "\"\(SpaceDoc.string(z) ?? SpaceDoc.typeName(z))\" is not a time zone", "a zone's name, e.g. Australia/Sydney or Europe/London")
            }
            let forms = ["prompt", "prompt_file"].filter { SpaceDoc.member(v, $0) != nil }
            if forms.count != 1 { err(r, forms.isEmpty ? "schedule \"\(m.key)\" needs its prompt or its prompt_file" : "schedule \"\(m.key)\" is its prompt or its prompt_file, not both") }
            for k in forms { if let f = SpaceDoc.member(v, k) { text(f, r + "/" + k, nonEmpty: true) } }
            if let qh = SpaceDoc.member(v, "quiet"), SpaceDoc.string(qh).flatMap(SpaceDozable.quietHours) == nil {
                err(r + "/quiet", "\"\(SpaceDoc.string(qh) ?? SpaceDoc.typeName(qh))\" is not quiet hours", "HH:MM-HH:MM in the owner's time zone, e.g. 20:00-06:00")
            }
        }
    }

    /// The brief's map form; `label` is how the file writes it (`brief`, `x-dozable.brief`).
    mutating func briefMap(_ x: JValue, _ q: String, _ label: String) {
        if !v32, SpaceDoc.member(x, "criteria") != nil {
            err(SpaceDoc.join(q, "criteria"), "\"criteria\" is a space/3.2 key: change the version line to doz: \(SpaceFormat.doz32)",
                "space/3.2 reads every key of the versions before it the same", key: true)
        }
        guard strictMap(x, q, SpaceDozable.briefKeys + ["criteria"], label) else { return }
        // 791d: the standing criteria — each run's default "how we know it is done": {id, text, check?}.
        if v32, let cr = SpaceDoc.member(x, "criteria"), type(cr, "array", q + "/criteria"), case .array(let items) = cr {
            if items.isEmpty { err(q + "/criteria", "criteria can't be empty", "list at least one, or leave it out") }
            var ids: Set<String> = []
            for (k, item) in items.enumerated() {
                let r = q + "/criteria/\(k)"
                guard strictMap(item, r, SpaceDozable.criterionKeys, "a criterion") else { continue }
                if let i = SpaceDoc.member(item, "id") {
                    if let s = SpaceDoc.string(i), SpaceFormat.isName(s) {
                        if !ids.insert(s).inserted { err(r + "/id", "criterion \"\(s)\" is written twice", "each criterion's id is its own") }
                    } else { err(r + "/id", "\"\(SpaceDoc.string(i) ?? SpaceDoc.typeName(i))\" is not a criterion's id", "a lower-case letter, then lower-case letters, digits and -") }
                } else { err(r, "a criterion needs its id") }
                if let t = SpaceDoc.member(item, "text") { text(t, r + "/text", nonEmpty: true) } else { err(r, "a criterion needs its text") }
                if let c = SpaceDoc.member(item, "check") { text(c, r + "/check", nonEmpty: true) }
            }
        }
        let forms = ["text", "file"].filter { SpaceDoc.member(x, $0) != nil }
        if forms.count != 1 {
            err(q, forms.isEmpty ? "\(label) needs its text or its file" : "\(label) is its text or its file, not both",
                "write brief: { text: \"…\" } or brief: { file: BRIEF.md }")
        }
        if let t = SpaceDoc.member(x, "text") { _ = type(t, "string", q + "/text") }
        if let f = SpaceDoc.member(x, "file") { text(f, q + "/file", nonEmpty: true) }
        if let r = SpaceDoc.member(x, "refs") { strings(r, q + "/refs", nonEmpty: true); notEmpty(r, q + "/refs", "\(label).refs") }
        // 766: the work description's addenda (the document writes them; up keeps the record's own — they are not applied).
        if let ad = SpaceDoc.member(x, "addenda"), type(ad, "array", q + "/addenda"), case .array(let items) = ad {
            for (k, item) in items.enumerated() {
                let r = q + "/addenda/\(k)"
                guard strictMap(item, r, SpaceDozable.addendumKeys, "\(label).addenda[\(k)]") else { continue }
                if let t = SpaceDoc.member(item, "text") { text(t, r + "/text", nonEmpty: true) } else { err(r, "an addendum needs its text") }
                for f in ["run", "at", "by"] { if let v = SpaceDoc.member(item, f) { _ = type(v, "string", r + "/" + f) } }
            }
        }
    }

    /// ONE 3.1 key's value at its place, whichever form it is written in. `owner` is the map the key belongs to (the
    /// agent's own, for an external sandbox's rules), `ownerPointer` its pointer; `form` is `x-dozable` or `first-class`.
    mutating func dozValue(_ place: SpaceDozable.Place, _ k: String, _ x: JValue, _ q: String, owner: JValue, ownerPointer: String, form: String) {
        let label = form == "x-dozable" ? "x-dozable.\(k)" : k
        switch (place, k) {
        case (.top, "lifetime"): oneOf(x, SpaceDozable.lifetimes, q)
        case (.top, "brief"):
            if form != "x-dozable", SpaceDoc.string(x) != nil { text(x, q, nonEmpty: true) } else { briefMap(x, q, label) }
        case (.top, "network"), (.agent, "network"): dozableNetwork(x, q)
        case (.top, "about"):
            guard strictMap(x, q, SpaceDozable.aboutKeys, label) else { break }
            // One problem per key: a key strictMap refused is not checked again for its value.
            for a in SpaceDoc.members(x) where SpaceDozable.aboutKeys.contains(a.key) {
                let r = SpaceDoc.join(q, a.key)
                switch a.key {
                case "tags": strings(a.value, r, nonEmpty: true); notEmpty(a.value, r, "\(label).tags")
                case "needs": _ = type(a.value, "object", r)
                default: _ = type(a.value, "string", r)
                }
            }
        case (.top, "layout"): _ = type(x, "object", q)
        case (.top, "permissions"):
            // 766: `{IDENTITY: [ROLE or PERMISSION, …]}` — what the workspace asks for its agents; shown in the plan as a
            // request, never granted by up (the owner grants).
            guard type(x, "object", q) else { break }
            for m in SpaceDoc.members(x) {
                let r = SpaceDoc.join(q, m.key)
                guard type(m.value, "array", r), case .array(let items) = m.value else { continue }
                for (k, item) in items.enumerated() {
                    guard let w = SpaceDoc.string(item) else { _ = type(item, "string", r + "/\(k)"); continue }
                    if SpaceDozable.permissionRefusal(w) != nil {
                        err(r + "/\(k)", "\(w.prefix(60)) is not a role or a permission",
                            "roles: \(SpaceDozable.requestableRoles.joined(separator: ", ")); permissions: \(GrantPermissions.ids.joined(separator: ", "))")
                    }
                }
            }
        case (.top, "places"): places(x, q)
        // FEEDS: `{FEED: {to: room | manager | owner | off}}` — where a feed's notices go in this workspace (Feeds.swift).
        case (.top, "feeds"):
            for p in FeedRoutes.problems(x) { err(q + p.at, p.what) }
        case (.folder, "main"): _ = type(x, "boolean", q)
        case (.folder, "lifetime"), (.agent, "lifetime"), (.room, "lifetime"), (.sandbox, "lifetime"): oneOf(x, ["run"], q)
        case (.agent, "restart"):
            // 791d: space/3.2 adds `always` (any exit restarts it, /exit included); a 3.1 file reads as it did.
            oneOf(x, v32 ? SpaceDozable.restarts32 : SpaceDozable.restarts, q)
        // 791d: who owns it — the workspace or the run; never said of something external (only referenced: nobody owns it).
        case (.top, "lives"), (.folder, "lives"), (.agent, "lives"), (.room, "lives"), (.sandbox, "lives"):
            oneOf(x, SpaceDozable.lives, q)
            if place != .top, SpaceDoc.member(owner, "external") != nil || SpaceDoc.member(SpaceDozable.of(owner), "external") != nil {
                let name = SpaceDoc.parts(ownerPointer).last ?? ""
                err(q, "\"\(name)\" is external, so nobody here owns it: lives can't apply", "remove lives: — an external thing outlives every run and every down")
            }
        case (.top, "schedules"): schedules(x, q)
        case (.top, "workers"):
            // 803: `{ bypass: true }` — its No-fence Claude Code workers start with their permissions bypassed.
            guard strictMap(x, q, SpaceDozable.workersKeys, label) else { break }
            if let b = SpaceDoc.member(x, "bypass") { _ = type(b, "boolean", q + "/bypass") }
        case (.agent, "folders"):
            // 791d: the folders of `folders:` this agent works in (its own clone, beside the main folder).
            strings(x, q, nonEmpty: true)
            notEmpty(x, q, "folders")
            for (k, f) in (SpaceDoc.array(x) ?? []).enumerated() {
                if let n = SpaceDoc.string(f), !n.isEmpty, !SpaceFormat.isName(n) { err(q + "/\(k)", "\"\(n)\" is not a folder's name", "name a folder of folders:") }
            }
            if SpaceDoc.member(owner, "external") != nil { err(q, "an external agent's folders are its own: folders can't apply", "remove folders:") }
        case (.folder, "worktrees"):
            // 791e: `worktrees: allow` — its agents' fences may write `<it>-worktrees/` beside it and its `.git/worktrees`.
            oneOf(x, ["allow"], q)
        case (.agent, "home"):
            // 791d: `home: true` — a folder of its own that lasts across its runs and restarts (made by the next version).
            _ = type(x, "boolean", q)
            if SpaceDoc.member(owner, "external") != nil { err(q, "an external agent's home is its own: home can't apply", "remove home:") }
        case (.agent, "directs"):
            // 791d-fix (G7): the helpers this agent directs (names of agents:; checked across the file in the rules).
            strings(x, q, nonEmpty: true)
            notEmpty(x, q, "directs")
            if SpaceDoc.member(owner, "external") != nil { err(q, "an external agent directs no one here: directs can't apply", "remove directs:") }
        case (.agentDefaults, "instructions"):
            // 791d: rules every agent's prompt carries ("headless shell only", "helpers never push").
            strings(x, q, nonEmpty: true)
            notEmpty(x, q, "instructions")
        case (.agent, "keep"):
            // 790a: held. `{}` or `{ at_login: true|false }`; beside `restart: no` it says two opposite things.
            guard strictMap(x, q, SpaceDozable.keepKeys, label) else { break }
            if let a = SpaceDoc.member(x, "at_login") { _ = type(a, "boolean", q + "/at_login") }
            let restart = SpaceDoc.string(SpaceDozable.member(owner, "restart", at: .agent))
            if restart == "no" {
                err(q, "keep says to restart this agent and restart: no says never to", v32 && SpaceDoc.member(owner, "keep") != nil ? "remove restart: no, or remove keep" : "remove restart: no, or remove x-dozable.keep")
            }
        case (.agent, "external"):
            guard strictMap(x, q, SpaceDozable.externalKeys, label) else { return }
            guard let s = SpaceDoc.member(x, "sandbox") else { err(q, "an external agent in x-dozable is { sandbox: NAME }"); return }
            text(s, q + "/sandbox", nonEmpty: true)
            // First-class, `external:` is the key itself: what an external agent may not say is `agent`'s check.
            guard form == "x-dozable" else { return }
            let name = SpaceDoc.parts(ownerPointer).last ?? ""
            if SpaceDoc.member(owner, "external") != nil {
                err(q, "\"\(name)\" is external twice: external: and x-dozable.external", "an agent is one external thing: keep one of them")
            }
            for m in SpaceDoc.members(owner) where SpaceFormat.agentExternalForbidden.contains(m.key) {
                err(SpaceDoc.join(ownerPointer, m.key), "\"\(name)\" is external, so \"\(m.key)\" can't apply",
                    "an agent in an existing sandbox (x-dozable.external) is only referenced: remove \"\(m.key)\"", key: true)
            }
        case (.agentDefaults, "isolation"): oneOf(x, SpaceDozable.defaultsIsolations, q)
        default: break
        }
    }

    /// The 3.1 keys of one map at its place, in both forms: its `x-dozable` map (strict; every key it may hold), each
    /// first-class key the version allows, both forms of one key refused. A first-class key under `doz: space/3` is
    /// refused by `keys` (`versionFix`).
    mutating func dozPlace(_ place: SpaceDozable.Place, _ v: JValue, _ p: String) {
        if let x = SpaceDozable.of(v) {
            let q = SpaceDoc.join(p, SpaceDozable.key)
            if dozableMap(x, q, place.dozableKeys) {
                for m in SpaceDoc.members(x) where place.dozableKeys.contains(m.key) {
                    dozValue(place, m.key, m.value, SpaceDoc.join(q, m.key), owner: v, ownerPointer: p, form: "x-dozable")
                    if place.firstClass(v32: v32).contains(m.key), SpaceDoc.member(v, m.key) != nil, !(place == .top && m.key == "brief"),
                       !(place == .agent && m.key == "external") {   // external twice: `dozValue`'s own words
                        err(SpaceDoc.join(q, m.key), "\"\(m.key)\" is written twice: \(m.key): and x-dozable.\(m.key)",
                            "keep \(m.key): — the x-dozable form is read for this release only", key: true)
                    }
                }
            }
        }
        guard v31 else { return }
        // The brief and an agent's external are space/3 keys too: their 3.1 forms are checked where the key is.
        for k in place.firstClass(v32: v32) where !(place == .top && k == "brief") && !(place == .agent && k == "external") {
            if let x = SpaceDoc.member(v, k) { dozValue(place, k, x, SpaceDoc.join(p, k), owner: v, ownerPointer: p, form: "first-class") }
        }
    }

    /// A first-class 3.1 key in a `doz: space/3` file, whose value 3.1 would take: the refusal that names the fix (nil: it
    /// is not one — the key is unknown as before, with its old hint).
    func versionFix(_ place: SpaceDozable.Place, _ k: String, _ x: JValue, _ q: String, owner: JValue) -> (String, String)? {
        // 791d: a 3.2 key in a 3.1 (or 3) file names 3.2; a 3.1 key in a space/3 file names 3.1.
        let is32 = place.firstClass32.contains(k) && !place.firstClass31.contains(k)
        guard !v32, is32 || (!v31 && place.firstClass31.contains(k)) else { return nil }
        var probe = SpaceValidator.Schema(defaults: defaults, v31: true, v32: is32)
        probe.placeNames = placeNames
        probe.dozValue(place, k, x, q, owner: owner, ownerPointer: "", form: "first-class")
        guard probe.out.isEmpty else { return nil }
        let want = is32 ? (defaults ? SpaceFormat.defaultsDoz32 : SpaceFormat.doz32) : (defaults ? SpaceFormat.defaultsDoz31 : SpaceFormat.doz31)
        let has = v31 ? (defaults ? SpaceFormat.defaultsDoz31 : SpaceFormat.doz31) : (defaults ? SpaceFormat.defaultsDoz : SpaceFormat.doz)
        return ("\"\(k)\" is a \(is32 ? "space/3.2" : "space/3.1") key: change the version line to doz: \(want)",
                is32 ? "this file says doz: \(has), which has no \"\(k)\" here; space/3.2 reads every key of the versions before it the same"
                     : "this file says doz: \(has), which has no \"\(k)\" here; space/3.1 reads every space/3 key the same")
    }
}
