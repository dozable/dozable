import Darwin
import DozableChat
import DozableKit
import Foundation

/// 791f: how a schedule looks at its agent and types into it (the daemon's own: `DaemonSchedulePort`; tests give a fake).
public protocol SchedulePort: Sendable {
    func look(_ place: AgentPlace) async -> SchedulePolicy.Look
    func type(_ place: AgentPlace, _ text: String) async -> Bool
}

struct DaemonSchedulePort: SchedulePort {
    let core: HostCore
    func look(_ place: AgentPlace) async -> SchedulePolicy.Look { await core.scheduleLook(place) }
    func type(_ place: AgentPlace, _ text: String) async -> Bool { await core.scheduleType(place, text) }
}

// 791f: the daemon's part of schedules (Schedules.swift; docs/engineering/sessions.md, "Schedules"). One tick (15 s) walks the store's
// schedules: a due one is typed into its agent only when the agent's screen is idle (790c's rule), a send due while it
// works waits as the ONE send (collapsed), quiet hours hold in the schedule's zone, a stopped agent's send is skipped and
// said. Nothing here wakes a sandbox or starts an agent; nothing is typed but the schedule's own prompt.
extension HostCore {
    // MARK: reading

    func scheduleList(_ r: HostRequest) -> ScheduleList {
        let rows = ScheduleStore.read(store).schedules.values.sorted { $0.name < $1.name }.filter { s in
            if let w = r.schedule?.workspace, s.owner != w { return false }
            if let g = r.schedule?.group, s.owner != OwnerWords.groupPrefix + g { return false }
            if let n = r.schedule?.name, !n.isEmpty, s.name != n { return false }
            return true
        }.map { SchedulePolicy.row($0) }
        return ScheduleList(schedules: rows)
    }

    // MARK: acting

    func scheduleAct(_ r: HostRequest) async throws -> ScheduleDone {
        guard !readOnly else { throw HostError(.unavailable, "\(r.op.rawValue) needs the daemon") }
        guard let q = r.schedule else { throw HostError(.invalid, "which schedule? \(CommandName.current) schedule \(r.op.rawValue.dropFirst(9)) NAME") }
        await workspaceGate.lock("schedules")
        defer { workspaceGate.unlock("schedules") }
        if r.op == .scheduleAdd { return try scheduleAdd(q) }
        guard let s = ScheduleStore.read(store).schedules[q.name] else {
            throw HostError(.notFound, "no schedule \(q.name) (\(CommandName.current) schedule ls)")
        }
        switch r.op {
        case .scheduleEdit: return try scheduleEdit(s, q)
        case .schedulePause:
            guard s.pausedAt == nil else { return ScheduleDone(schedule: SchedulePolicy.row(s), notice: "paused already") }
            let p = try scheduleUpdate(s.name) { $0.pausedAt = Date(); $0.waitingSince = nil; $0.waitingSkipped = nil }
            scheduleSaid(p, "schedule \(s.name) paused by you — nothing is sent until you resume it")
            return ScheduleDone(schedule: SchedulePolicy.row(p), notice: "paused — nothing is sent until \(CommandName.current) schedule resume \(s.name)")
        case .scheduleResume:
            guard s.pausedAt != nil else { return ScheduleDone(schedule: SchedulePolicy.row(s), notice: "not paused") }
            let now = Date()
            // From now: what was due while it was paused is not sent.
            let p = try scheduleUpdate(s.name) { x in
                x.pausedAt = nil
                if x.every != nil { x.anchor = now }
                x.nextAt = SchedulePolicy.next(x, after: now, zone: SchedulePolicy.zone(x))
            }
            scheduleSaid(p, "schedule \(s.name) resumed")
            return ScheduleDone(schedule: SchedulePolicy.row(p), notice: "resumed")
        case .scheduleRunNow:
            let after = await scheduleRun(s.name, now: Date(), forced: true, locked: true)
            let row = after.map { SchedulePolicy.row($0) }
            let words: String
            switch after?.waitingSince != nil ? "waiting" : after?.lastOutcome {
            case "waiting": words = "the agent is not idle: it is typed when it is (one send, never a queue)"
            case "agent-down": words = "not sent: " + (after?.lastNote ?? "the agent is not running")
            case "prompt-missing": words = "not sent: " + (after?.lastNote ?? "its prompt file could not be read")
            default: words = "typed"
            }
            return ScheduleDone(schedule: row, notice: words)
        default:
            var f = ScheduleStore.read(store)
            f.schedules[s.name] = nil
            try ScheduleStore.write(store, f)
            scheduleSaid(s, "schedule \(s.name) removed")
            if s.owner != "mac" { try? workspaces.append(s.owner, WorkspaceLogEntry(by: "doz", action: "schedule-removed", reason: s.name)) }
            return ScheduleDone(schedule: nil, notice: "removed")
        }
    }

    /// A schedule's change, written.
    @discardableResult
    func scheduleUpdate(_ n: String, _ change: (inout ScheduleRecord) -> Void) throws -> ScheduleRecord {
        var f = ScheduleStore.read(store)
        guard var s = f.schedules[n] else { throw HostError(.notFound, "no schedule \(n)") }
        change(&s)
        f.schedules[n] = s
        try ScheduleStore.write(store, f)
        return s
    }

    /// The checks of what a schedule says (its times, quiet hours, zone, prompt), into `s`.
    func scheduleApply(_ q: ScheduleSpec, to s: inout ScheduleRecord, adding: Bool) throws {
        let env = mac.hostEnvironment
        if q.every != nil, q.at != nil { throw HostError(.usage, "--every or --at, not both") }
        if let e = q.every {
            let least = SchedulePolicy.minimumEvery(env)
            guard e >= least else { throw HostError(.invalid, "--every \(SchedulePolicy.period(e)) is too often: at least \(SchedulePolicy.period(least))") }
            s.every = e; s.at = nil
        }
        if let a = q.at {
            guard SpaceDozable.clockTimes(a) != nil else {
                throw HostError(.invalid, "--at \(a): minutes past each hour (\":04,:19,:34,:49\") or times of day (\"09:00,17:30\"), comma-separated")
            }
            s.at = a; s.every = nil
        }
        if adding, s.every == nil, s.at == nil { throw HostError(.usage, "when? --every 15m, or --at \":04,:34\" or \"09:00\"") }
        if q.noQuiet == true { s.quiet = nil }
        if let qh = q.quiet {
            guard SpaceDozable.quietHours(qh) != nil else { throw HostError(.invalid, "--quiet-hours \(qh): HH:MM-HH:MM in its zone, e.g. 20:00-06:00") }
            s.quiet = qh
        }
        if let z = q.zone {
            guard TimeZone(identifier: z) != nil else { throw HostError(.invalid, "--zone \(z): a zone's name, e.g. Australia/Sydney or Europe/London") }
            s.zone = z
        }
        if q.prompt != nil, q.promptFile != nil { throw HostError(.usage, "--prompt or --prompt-file, not both") }
        if let p = q.prompt {
            guard !p.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HostError(.invalid, "--prompt: the text to type, not empty") }
            guard p.utf8.count <= SchedulePolicy.maximumPromptBytes else { throw HostError(.invalid, "--prompt: at most 16 KiB (a longer one is a --prompt-file)") }
            s.prompt = p; s.promptFile = nil
        }
        if let f = q.promptFile {
            if let why = schedulePromptFileRefusal(f) { throw HostError(.invalid, "--prompt-file " + why) }
            s.promptFile = f; s.prompt = nil
        }
        if adding, s.prompt == nil, s.promptFile == nil { throw HostError(.usage, "what does it say? --prompt TEXT or --prompt-file FILE") }
        if let to = q.to {
            if let why = scheduleTargetRefusal(owner: s.owner, to: to) { throw HostError(.notFound, why) }
            s.to = to
        }
    }

    /// Why `to` is no agent a schedule of `owner` can prompt (nil: it is).
    func scheduleTargetRefusal(owner: String, to: String) -> String? {
        if let gname = OwnerWords.group(owner) {
            // 792: a group's schedule prompts its group manager — who belongs to none of its workspaces.
            guard let g = try? groups.read(gname) else { return "the group \(gname) does not exist" }
            guard let m = g.manager else { return "the group \(gname) has no manager to prompt (doz group new \(gname) --manager AGENT)" }
            return to == m.bot ? nil : "--to \(to): a group's schedule prompts its group manager, \(m.bot)"
        }
        if owner == "mac" {
            return mac.records().sessions[to] == nil
                ? "--to \(to): no session \(to) on this Mac (\(CommandName.current) sessions @mac) — a schedule of this Mac prompts one of its sessions" : nil
        }
        guard let rec = try? workspaceRecord(owner) else { return "the workspace \(owner) does not exist" }
        return rec.agents.contains { $0.name == to || $0.bot == to }
            ? nil : "--to \(to): no agent \(to) in the workspace \(owner) (" + rec.agents.map(\.name).joined(separator: ", ") + ")"
    }

    /// A prompt file Dozable reads at each send: absolute, a regular file (never a link) of yours, at most 64 KiB, never in
    /// the store, `~/.claude` or `~/Library`.
    nonisolated func schedulePromptFileRefusal(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return "\(path): an absolute path" }
        var st = stat()
        guard lstat(path, &st) == 0 else { return "\(path): no such file" }
        if (st.st_mode & S_IFMT) != S_IFREG { return "\(path): a regular file (never a link)" }
        if st.st_uid != getuid() { return "\(path): it is not yours" }
        if st.st_size > SchedulePolicy.maximumPromptFileBytes { return "\(path): at most 64 KiB" }
        let real = WorkspaceStore.resolved(path)
        let home = TestSafety.realHome.path
        for bad in [store.root.path, home + "/.claude", home + "/Library"] {
            let b = WorkspaceStore.resolved(bad)
            if real == b || real.hasPrefix(b + "/") { return "\(DisplayPath.tilde(path)): never a file in \(DisplayPath.tilde(bad))" }
        }
        return nil
    }

    func scheduleAdd(_ q: ScheduleSpec) throws -> ScheduleDone {
        if let why = SchedulePolicy.nameRefusal(q.name) { throw HostError(.invalid, why) }
        if q.group != nil && q.workspace != nil { throw HostError(.usage, "--in W or --group G, not both") }
        if let g = q.group { _ = try groupRecord(g) }
        let owner = q.group.map { OwnerWords.groupPrefix + $0 } ?? q.workspace ?? "mac"
        if owner != "mac", q.group == nil { _ = try workspaceRecord(owner) }
        var f = ScheduleStore.read(store)
        if let have = f.schedules[q.name] {
            throw HostError(.exists, "there is a schedule \(q.name) already (\(OwnerWords.of(have.owner))) — "
                            + "\(CommandName.current) schedule edit \(q.name), or rm it first")
        }
        guard let to = q.to, !to.isEmpty else { throw HostError(.usage, "to whom? --to AGENT") }
        let now = Date()
        var s = ScheduleRecord(name: q.name, owner: owner, to: to, createdAt: now)
        s.lives = q.lives
        s.addedBy = q.addedBy
        try scheduleApply(q, to: &s, adding: true)
        s.nextAt = SchedulePolicy.next(s, after: now, zone: SchedulePolicy.zone(s))
        f.schedules[q.name] = s
        try ScheduleStore.write(store, f)
        scheduleSaid(s, "schedule \(s.name) added (\(OwnerWords.of(owner)), to \(s.to), \(SchedulePolicy.when(s)))")
        if let g = OwnerWords.group(owner) { try? groups.append(g, GroupLogEntry(by: "doz", action: "schedule-added", reason: s.name)) }
        else if owner != "mac" { try? workspaces.append(owner, WorkspaceLogEntry(by: "doz", action: "schedule-added", reason: s.name)) }
        return ScheduleDone(schedule: SchedulePolicy.row(s), notice: "typed into \(s.to) when due and it is idle")
    }

    func scheduleEdit(_ s0: ScheduleRecord, _ q: ScheduleSpec) throws -> ScheduleDone {
        var s = s0
        try scheduleApply(q, to: &s, adding: false)
        let timesChanged = s.every != s0.every || s.at != s0.at || s.zone != s0.zone
        let now = Date()
        if timesChanged {
            if s.every != nil { s.anchor = now }
            s.nextAt = SchedulePolicy.next(s, after: now, zone: SchedulePolicy.zone(s))
        }
        if let w = q.workspace, w != s.owner { throw HostError(.invalid, "\(s.name) is \(s.owner == "mac" ? "this Mac's" : "workspace \(s.owner)'s"): a schedule keeps its owner") }
        try scheduleUpdate(s.name) { $0 = s }
        scheduleSaid(s, "schedule \(s.name) changed — used at its next send")
        return ScheduleDone(schedule: SchedulePolicy.row(s), notice: s == s0 ? "unchanged" : "changed — used at its next send")
    }

    /// A space file's schedule at `up`: added, or (its own already) changed to what the file says now.
    func scheduleUpsert(_ q: ScheduleSpec) async throws {
        await workspaceGate.lock("schedules")
        defer { workspaceGate.unlock("schedules") }
        guard let have = ScheduleStore.read(store).schedules[q.name] else { _ = try scheduleAdd(q); return }
        guard have.owner == q.workspace else {
            throw HostError(.exists, "schedule \(q.name) is \(have.owner == "mac" ? "this Mac's" : "workspace \(have.owner)'s") already")
        }
        var e = q
        // What the file no longer says goes: its quiet hours, its zone (back to this Mac's).
        if q.quiet == nil, have.quiet != nil { e.noQuiet = true }
        _ = try scheduleEdit(have, e)
        if q.zone == nil, have.zone != nil { try scheduleUpdate(q.name) { $0.zone = nil } }
        try scheduleUpdate(q.name) { $0.lives = q.lives }
    }

    /// A workspace's schedules at its lifecycle: a finish removes those that live with the run; a delete removes all.
    func schedulesAfterLifecycle(_ n: String, _ verb: WorkspaceVerb) async {
        guard verb == .finish || verb == .delete else { return }
        await workspaceGate.lock("schedules")
        defer { workspaceGate.unlock("schedules") }
        var f = ScheduleStore.read(store)
        let gone = f.schedules.values.filter { $0.owner == n && (verb == .delete || $0.lives == "run") }
        guard !gone.isEmpty else { return }
        for s in gone { f.schedules[s.name] = nil }
        do {
            try ScheduleStore.write(store, f)
            for s in gone { note(nil, "workspace \(n): its schedule \(s.name) removed (\(verb == .delete ? "the workspace is deleted" : "it lives with the run"))") }
        } catch {
            note(nil, "workspace \(n): its schedules could not be removed: \(HostError.from(error).message)")
        }
    }

    /// Said: in the daemon's log, and in its workspace's log when it is one's.
    func scheduleSaid(_ s: ScheduleRecord, _ text: String) {
        note(s.owner == "mac" ? MacPlace.name : nil, s.owner == "mac" ? text : (OwnerWords.group(s.owner).map { "group \($0): " } ?? "workspace \(s.owner): ") + text)
    }

    // MARK: the agent

    /// Where `s`'s agent is now, or why it is not there.
    func scheduleTarget(_ s: ScheduleRecord) -> (AgentPlace?, String) {
        if s.owner == "mac" {
            guard mac.records().sessions[s.to] != nil else { return (nil, "no session \(s.to) on this Mac") }
            return (.macSession(s.to), "")
        }
        if let gname = OwnerWords.group(s.owner) {
            // 792: the group manager's own session on this Mac (an agent made from a conversation keeps its own).
            guard let g = try? groups.read(gname) else { return (nil, "its group \(gname) is gone") }
            guard let m = g.manager, m.bot == s.to else { return (nil, "\(s.to) is not the group \(gname)'s manager now") }
            let session = bots.readOrEmpty().bot(m.bot)?.session ?? m.session
            guard let session, mac.records().sessions[session] != nil else { return (nil, "\(s.to) has no session on this Mac to type into") }
            return (.macSession(session), "")
        }
        guard let rec = try? workspaceRecord(s.owner) else { return (nil, "its workspace \(s.owner) is gone") }
        guard let a = rec.agents.last(where: { ($0.name == s.to || $0.bot == s.to) && $0.endedAt == nil }) else {
            return (nil, "\(s.to) is not an agent of \(s.owner) now")
        }
        if a.stoppedAt != nil { return (nil, "\(s.to) is stopped") }
        if a.place.elsewhere != nil { return (nil, "\(s.to) runs on another Mac") }
        guard a.place.session != nil else { return (nil, "\(s.to) has no session to type into") }
        return (a.place, "")
    }

    /// The daemon's look: its program running (never woken or started for this), then its screen — a Claude Code screen
    /// by 790c's rule (an empty prompt box, no spinner, no question), any other by its program's status and nothing unsent.
    func scheduleLook(_ place: AgentPlace) async -> SchedulePolicy.Look {
        if place.mac == true, let s = place.session {
            guard await mac.isRunning(s) else { return .down("\(s) is not running") }
            guard let screen = await mac.liveScreen(s) else { return .busy("its screen can't be read") }
            let idle = [.idle, .done].contains(statuses[MacPlace.name]?[s]?.state)
            let grid = await claudePromptGrid(MacPlace.name, s, text: screen.text)
            return Self.scheduleJudge(text: screen.text, cursorY: screen.cursorY, statusIdle: idle, grid: grid)
        }
        guard let name = place.sandbox, let s = place.session, let m = try? get(name) else { return .down("its sandbox is gone") }
        guard await effectivePhase(m) == .running else { return .down("its sandbox \(name) is not running (a schedule never wakes it)") }
        guard case .answered(let screen?) = await guestRead(m, { try await $0.liveScreen(s) }) else { return .down("\(s) is not running in \(name)") }
        let idle = [.idle, .done].contains(statuses[name]?[s]?.state)
        let grid = await claudePromptGrid(name, s, text: screen.text)
        return Self.scheduleJudge(text: screen.text, cursorY: screen.cursorY, statusIdle: idle, grid: grid)
    }

    /// 791 (S-F1): the screen as cells, asked only when its text shows a Claude prompt box holding something — then
    /// what of it is dim or grey (Claude's suggestion) is told from typed text. Through the session's status watcher
    /// (a sandbox's or this Mac's); on this Mac, else a momentary capture of its holder. nil: none to be had.
    func claudePromptGrid(_ place: String, _ session: String, text: String) async -> ScreenGrid? {
        let r = ClaudeScreenSignals.read(text)
        guard r.promptFound, !r.promptEmpty else { return nil }
        if let conn = statusWatches[Self.key(place, session)], !conn.isClosed, conn.gridCapable,
           case .grid(let g)? = await conn.requestGrid(gen: 0) {
            return g
        }
        guard MacPlace.isPlace(place) else { return nil }
        return await DeckholdSocket.capture(path: mac.socket(session), grid: true)?.grid
    }

    /// Idle or busy from a screen (pure; `ScheduleTests`). `grid`: the same screen as cells (S-F1: a suggestion is idle).
    nonisolated static func scheduleJudge(text: String, cursorY: UInt16?, statusIdle: Bool, grid: ScreenGrid? = nil) -> SchedulePolicy.Look {
        let r = ClaudeScreenSignals.read(text, grid: grid)
        if r.promptFound {
            if r.idle { return .idle }
            if r.working { return .busy("it is working") }
            if r.trustPrompt || r.bypassQuestion { return .busy("it asks a question") }
            return .busy("its prompt holds text")
        }
        if r.trustPrompt || r.bypassQuestion { return .busy("it asks a question") }
        let unsent = FeedSessionDelivery.unsentInput(.init(text: text, cursorY: cursorY)) ?? true
        if statusIdle && !unsent { return .idle }
        return .busy(statusIdle ? "its prompt holds text" : "it is not idle")
    }

    /// The daemon's typing: the prompt (a bracketed paste when it has several lines, so its newlines are not Enter), then
    /// Enter on its own.
    func scheduleType(_ place: AgentPlace, _ text: String) async -> Bool {
        guard let pieces = try? SessionInput.pieces(text: text, keys: [], enter: true, paste: text.contains("\n")) else { return false }
        if place.mac == true, let s = place.session {
            guard case .delivered? = try? await DeckholdSocket.send(path: mac.socket(s), pieces: pieces) else { return false }
            return true
        }
        guard let name = place.sandbox, let s = place.session, let m = try? get(name) else { return false }
        guard case .delivered? = try? await m.sandbox.sendInput(s, pieces: pieces) else { return false }
        return true
    }

    /// Its prompt now: the text, or its file read now (nil + why: it could not be).
    nonisolated func schedulePrompt(_ s: ScheduleRecord) -> (String?, String) {
        if let p = s.prompt { return (p, "") }
        guard let f = s.promptFile else { return (nil, "it has no prompt") }
        if let why = schedulePromptFileRefusal(f) { return (nil, "its prompt file " + why) }
        guard let d = try? MacFenceHostFS.readRegular(WorkspaceStore.resolved(f), maximum: SchedulePolicy.maximumPromptFileBytes) else {
            return (nil, "its prompt file \(DisplayPath.tilde(f)) could not be read")
        }
        let t = ServicePolicy.envValue(d)
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (nil, "its prompt file \(DisplayPath.tilde(f)) is empty") }
        return (t, "")
    }

    // MARK: the tick

    /// The schedules' tick (15 s; `DOZ_TEST_SCHEDULE_TICK` in a guarded run).
    public nonisolated func runSchedules() async {
        let every = SchedulePolicy.tick(ProcessInfo.processInfo.environment)
        try? await Task.sleep(for: .seconds(2))
        while !Task.isCancelled {
            await scheduleTick()
            try? await Task.sleep(for: .milliseconds(Int(every * 1000)))
        }
    }

    public func scheduleTick(now: Date = Date()) async {
        guard !readOnly, !handingOver else { return }
        for n in ScheduleStore.read(store).schedules.keys.sorted() { _ = await scheduleRun(n, now: now, forced: false) }
    }

    /// One schedule's tick (or a person's run-now): decided by `SchedulePolicy.step`, typed, recorded, said. The record after.
    @discardableResult
    public func scheduleRun(_ n: String, now: Date, forced: Bool, locked: Bool = false) async -> ScheduleRecord? {
        guard let s0 = ScheduleStore.read(store).schedules[n] else { return nil }
        let zone = SchedulePolicy.zone(s0)
        let port: any SchedulePort = schedulePortOverride ?? DaemonSchedulePort(core: self)
        var place: AgentPlace?
        var looked = SchedulePolicy.Look.busy("not looked at")
        if SchedulePolicy.wantsLook(s0, now: now, zone: zone, forced: forced) {
            let (p, why) = scheduleTarget(s0)
            place = p
            if let p { looked = await port.look(p) } else { looked = .down(why) }
        }
        let seen = looked
        let (stepped, act) = SchedulePolicy.step(s0, now: now, zone: zone, forced: forced) { seen }
        var s = stepped
        if case .type(let outcome, let due) = act, let p = place {
            let (text, why) = schedulePrompt(s)
            if let text {
                let ok = await port.type(p, text)
                s = SchedulePolicy.typed(s, now: now, due: due, outcome: outcome, ok: ok)
            } else {
                s = SchedulePolicy.promptMissing(s, now: now, due: due, why: why)
            }
        }
        guard s != s0 else { return s }
        // Written only over the record read (a person's edit, pause or rm meanwhile wins).
        if !locked { await workspaceGate.lock("schedules") }
        var f = ScheduleStore.read(store)
        if f.schedules[n] == s0 {
            f.schedules[n] = s
            try? ScheduleStore.write(store, f)
        } else if f.schedules[n] != nil, s.lastAt != s0.lastAt {
            // Changed meanwhile: keep its change, add this outcome.
            var cur = f.schedules[n]!
            cur.lastAt = s.lastAt; cur.lastOutcome = s.lastOutcome; cur.lastNote = s.lastNote; cur.history = s.history; cur.sent = s.sent
            f.schedules[n] = cur
            try? ScheduleStore.write(store, f)
        }
        if !locked { workspaceGate.unlock("schedules") }
        if s.lastAt != s0.lastAt { await scheduleOutcomeSaid(s) }
        return s
    }

    /// Each new outcome said: the log, the workspace's log; the first `agent-down` of a stretch also in Needs you.
    func scheduleOutcomeSaid(_ s: ScheduleRecord) async {
        // This step's outcomes (each recorded at its `now`).
        let events = (s.history ?? []).filter { $0.at == s.lastAt }
        for e in events {
            scheduleSaid(s, "schedule \(s.name) → \(s.to): \(SchedulePolicy.outcomeWords(e.outcome))" + (e.note.map { " (\($0))" } ?? ""))
            if let g = OwnerWords.group(s.owner) {
                try? groups.append(g, GroupLogEntry(by: "doz", action: "schedule-" + e.outcome, reason: s.name))
            } else if s.owner != "mac" {
                try? workspaces.append(s.owner, WorkspaceLogEntry(by: "doz", action: "schedule-" + e.outcome, reason: s.name))
            }
        }
        if events.contains(where: { $0.outcome == "agent-down" || $0.outcome == "prompt-missing" }), s.downSaid != true {
            try? scheduleUpdate(s.name) { $0.downSaid = true }
            let title = "The schedule \(s.name) was not sent to \(s.to)"
            let text = (s.lastNote ?? SchedulePolicy.outcomeWords(s.lastOutcome))
                + ". It is skipped while this lasts, never queued; the next send is at its next time."
            if s.owner == "mac" {
                // This Mac's Needs you (it holds while the schedule's last send was skipped — `needsYouHolds`).
                var item = FeedNeedsYou(at: Date(), feed: "health", kind: "schedule.skipped", title: title, text: text,
                                        source: "this Mac · schedule " + s.name, id: String(UUID().uuidString.prefix(8)).lowercased())
                item.dismissible = true
                let kept = (feedNeedsYou[MacPlace.name] ?? []).filter { !($0.source == item.source && $0.kind == item.kind) }
                feedNeedsYou[MacPlace.name] = Array((kept + [item]).suffix(20))
            } else {
                // Its workspace's room, where its manager reads it.
                let notice = ChatNotice(kind: "health.schedule-skipped", severity: "warning", subject: ChatNoticeSubject(type: "identity", name: s.to),
                                        source: ChatNoticeSource(name: "this Mac", log: "health"), text: text,
                                        action: ChatNoticeAction(label: "See", command: "doz", args: ["schedule", "show", s.name]),
                                        dedupe: "health.schedule-skipped:\(s.name):" + chatNewID(), title: title)
                if let g = OwnerWords.group(s.owner) { await postGroupNotice(g, notice: notice) }
                else { _ = try? await postFeedNotice(s.owner, feed: "health", notice: notice) }
            }
        }
    }

    /// 792: a notice of a group's own (a group schedule's skipped send) in its group room, where its manager and the
    /// members' managers read it — as Dozable's notice, to the room. Best effort: said in the log when it can't be.
    func postGroupNotice(_ g: String, notice: ChatNotice) async {
        guard let room = (try? groups.read(g))?.room else { note(nil, "group \(g): a notice (\(notice.kind)) was not posted: it has no room"); return }
        guard let chat = workspaceChat, await chat.readiness() == .ready else {
            note(nil, "group \(g): a notice (\(notice.kind)) was not posted: chat is not ready"); return
        }
        let body: JValue = .map(["room": .string(room), "msgId": .string(chatNewID()), "feed": .string("health"), "notice": notice.json,
                                 "to": .strings([]), "direct": .bool(false)])
        do { _ = try await chat.control("systemNotice", body) } catch {
            note(nil, "group \(g): a notice (\(notice.kind)) was not posted: \(HostError.from(error).message)")
        }
    }
}
