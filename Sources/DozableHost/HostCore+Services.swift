import Darwin
import DozableKit
import Foundation

// 791e: the daemon's part of services (Services.swift; docs/engineering/services.md). A service runs as a session on this
// Mac (`svc-NAME`, held by its own `deckhold-mac`, which outlives the daemon) and is KEPT (`restart: always`): the keeper's
// backoff, cap, Needs you and "what was lost" apply as to a kept agent. Its restarts come back here (`keeperRestartLoose`
// asks `serviceLaunch` for a service's session), because a service's start reads its `--env-file`s again — the session
// record never holds a value. A person's stop is never a crash; a deploy window pauses the keeper. Its health is probed
// on its own tick (three failures restart it, through the keeper). A managed-elsewhere service is only looked at.

extension HostCore {
    // MARK: reading

    func serviceList(_ r: HostRequest) async -> ServiceList {
        let file = ServiceStore.read(store)
        var rows: [ServiceRow] = []
        for s in file.services.values.sorted(by: { $0.name < $1.name }) {
            if let w = r.service?.workspace, s.owner != w { continue }
            if let g = r.service?.group, s.owner != OwnerWords.groupPrefix + g { continue }
            if let n = r.service?.name, !n.isEmpty, s.name != n { continue }
            rows.append(await serviceRow(s))
        }
        return ServiceList(services: rows)
    }

    func serviceRow(_ s: ServiceRecord) async -> ServiceRow {
        let rec = mac.records().sessions[s.session]
        var running = false
        var pid: Int? = nil
        var launchdRunning: Bool?
        if let label = s.launchd {
            if let out = Launchctl.forLooking()?.printJob(label: label) {
                pid = Self.launchdPid(out)
                launchdRunning = pid != nil
            }
        } else {
            running = await mac.isRunning(s.session)
            pid = running ? rec?.pid : nil
        }
        let state = ServicePolicy.state(s, running: running, keep: rec?.keep, launchdRunning: launchdRunning)
        var health: String?
        if running, let ok = s.healthOK { health = ok ? "ok" : "failing (\(s.healthFailures ?? 1))" }
        if s.managedElsewhere { health = launchdRunning == true ? "running under launchd" : launchdRunning == false ? "not running under launchd" : "launchd not looked at" }
        return ServiceRow(name: s.name, owner: s.owner, state: state, pid: pid, port: s.port, health: s.health, healthState: health,
                          folder: s.folder, isolation: s.isolation, command: s.command,
                          environment: s.envFiles.map { $0.map(\.variable) }, tailnet: s.tailnet.map { "https port \($0)" + (s.tailnetSet == true ? " (set)" : "") },
                          launchd: s.launchd, pausedUntil: s.pausedUntil, keep: rec?.keep.map { MacKeepRow($0).words() }, session: s.session,
                          cwd: s.cwd)
    }

    /// `launchctl print`'s `pid = N` (nil: not running).
    nonisolated static func launchdPid(_ out: String) -> Int? {
        for line in out.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("pid = "), let p = Int(t.dropFirst(6)) { return p }
        }
        return nil
    }

    // MARK: acting

    func serviceAct(_ r: HostRequest) async throws -> ServiceDone {
        guard !readOnly else { throw HostError(.unavailable, "\(r.op.rawValue) needs the daemon") }
        guard let spec = r.service else { throw HostError(.invalid, "which service? \(CommandName.current) service \(r.op.rawValue.dropFirst(8)) NAME") }
        if r.op == .serviceAdd { return try await serviceAdd(spec) }
        await workspaceGate.lock("services")
        defer { workspaceGate.unlock("services") }
        guard let s = ServiceStore.read(store).services[spec.name] else {
            throw HostError(.notFound, "no service \(spec.name) (\(CommandName.current) service ls)")
        }
        switch r.op {
        case .serviceStart: return try await serviceStart(s)
        case .serviceStop: return try await serviceStop(s)
        case .servicePause: return try await servicePause(s, seconds: spec.forSeconds)
        default: return try await serviceRemove(s)
        }
    }

    func serviceUpdate(_ n: String, _ change: (inout ServiceRecord) -> Void) throws {
        var f = ServiceStore.read(store)
        guard var s = f.services[n] else { return }
        change(&s)
        f.services[n] = s
        try ServiceStore.write(store, f)
    }

    /// The folders a service of `owner` may run from: a workspace's own folders and its projects folder (with each agent's
    /// lasting home under it); this Mac's: any folder of yours outside the store, `~/.claude` and `~/Library`.
    func serviceFolderRefusal(_ folder: String, owner: String) throws -> String? {
        var isDir: ObjCBool = false
        guard folder.hasPrefix("/"), FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else {
            return "--folder \(folder): not a folder on this Mac (an absolute path to an existing folder)"
        }
        let real = WorkspaceStore.resolved(folder)
        let home = TestSafety.realHome.path
        for bad in [store.root.path, home + "/.claude", home + "/Library"] {
            let b = WorkspaceStore.resolved(bad)
            if real == b || real.hasPrefix(b + "/") { return "--folder \(DisplayPath.tilde(folder)): a service never runs from \(DisplayPath.tilde(bad))" }
        }
        guard owner != "mac" else { return nil }
        if let gname = OwnerWords.group(owner) {
            // 792: a group's service runs from the group's own folder or a member's folder (each with what is under it).
            let g = try groupRecord(gname)
            let members = g.memberNames.map { w -> (String, [String]) in
                let rec = try? workspaces.read(w)
                return (w, (rec?.folders.map { WorkspaceStore.resolved($0.path) } ?? []) + [WorkspaceStore.resolved(Workspace.defaultPath(name: w))])
            }
            return GroupPolicy.serviceFolderRefusal(real, group: gname, groupFolder: WorkspaceStore.resolved(groupFolder(g)), members: members)
        }
        let rec = try workspaceRecord(owner)
        let roots = rec.folders.map { WorkspaceStore.resolved($0.path) } + [WorkspaceStore.resolved(Workspace.defaultPath(name: owner))]
        if roots.contains(where: { real == $0 || real.hasPrefix($0 + "/") }) { return nil }
        return "--folder \(DisplayPath.tilde(folder)) is not a folder of the workspace \(owner): a service runs from one of its folders ("
            + rec.folders.map { DisplayPath.tilde($0.path) }.joined(separator: ", ") + (rec.folders.isEmpty ? "" : ", ")
            + "or its own under \(DisplayPath.tilde(Workspace.defaultPath(name: owner))))"
    }

    func serviceAdd(_ q: ServiceSpec) async throws -> ServiceDone {
        if let why = ServicePolicy.nameRefusal(q.name) { throw HostError(.invalid, why) }
        if q.group != nil && q.workspace != nil { throw HostError(.usage, "--in W or --group G, not both") }
        if let g = q.group { _ = try groupRecord(g) }
        let owner = q.group.map { OwnerWords.groupPrefix + $0 } ?? q.workspace ?? "mac"
        await workspaceGate.lock("services")
        var file = ServiceStore.read(store)
        if let have = file.services[q.name] {
            workspaceGate.unlock("services")
            throw HostError(.exists, "there is a service \(q.name) already (\(OwnerWords.of(have.owner))) — \(CommandName.current) service rm \(q.name) first")
        }
        var s: ServiceRecord
        do {
            if let label = q.launchd {
                // Managed elsewhere: recorded and looked at; nothing of it is Dozable's to run.
                guard q.command?.isEmpty ?? true else { throw HostError(.invalid, "--launchd LABEL is a program launchd runs: no --command (Dozable never runs or replaces it)") }
                guard label.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,200}$", options: .regularExpression) != nil else {
                    throw HostError(.invalid, "--launchd \(label): a launchd job's label (letters, digits, . _ -)")
                }
                s = ServiceRecord(name: q.name, owner: owner, command: [], folder: q.folder ?? "/", isolation: "managed-elsewhere")
                s.launchd = label
                if let p = q.port {
                    if let why = ServicePolicy.portRefusal(p, name: q.name, services: Array(file.services.values), holder: nil) { throw HostError(.exists, why) }
                    s.port = p
                }
                if owner != "mac", OwnerWords.group(owner) == nil { _ = try workspaceRecord(owner) }
            } else {
                guard let cmd = q.command, !cmd.isEmpty, !cmd[0].isEmpty else {
                    throw HostError(.invalid, "what does \(q.name) run? \(CommandName.current) service add \(q.name) --folder DIR -- COMMAND …")
                }
                guard let folder = q.folder else { throw HostError(.invalid, "--folder DIR: the folder \(q.name) runs from") }
                if let why = try serviceFolderRefusal(folder, owner: owner) { throw HostError(.invalid, why) }
                let iso = q.isolation ?? "fenced"
                guard ["fenced", "unfenced"].contains(iso) else { throw HostError(.invalid, "isolation \(iso): fenced or unfenced") }
                if iso == "unfenced", q.confirmed != true {
                    throw HostError(.invalid, "\(q.name) with No fence acts as you, with your files and your logins — confirm it (the terminal asks; --yes)")
                }
                // 792 (SV-F3, SV-F1): the folder it starts in (inside its folder), and its program from there.
                let runIn: String
                switch ServicePolicy.startFolder(q.cwd, folder: folder) {
                case .success(let f): runIn = f
                case .failure(let e): throw e
                }
                var argv = cmd
                switch ServicePolicy.resolveProgram(argv[0], runIn: runIn) {
                case .success(let p): argv[0] = p
                case .failure(let e): throw e
                }
                s = ServiceRecord(name: q.name, owner: owner, command: argv, folder: folder, isolation: iso)
                s.cwd = runIn == folder ? nil : runIn
                s.lives = q.lives
                if let p = q.port {
                    let holder = PortHolder.holder(p)
                    if let why = ServicePolicy.portRefusal(p, name: q.name, services: Array(file.services.values), holder: holder) { throw HostError(.exists, why) }
                    s.port = p
                }
                if let h = q.health {
                    if let why = ServicePolicy.healthRefusal(h, port: s.port) { throw HostError(.invalid, why) }
                    s.health = h
                }
                for f in q.secretFiles ?? [] {
                    if let why = ServicePolicy.secretFileRefusal(f, folder: WorkspaceStore.resolved(folder)) { throw HostError(.invalid, "--secret-file " + why) }
                }
                s.secretFiles = q.secretFiles.flatMap { $0.isEmpty ? nil : $0 }
                for e in q.envFiles ?? [] {
                    guard e.variable.range(of: "^[A-Z_][A-Z0-9_]{0,63}$", options: .regularExpression) != nil else {
                        throw HostError(.invalid, "--env-file \(e.variable)=…: a variable's name is upper-case letters, digits and _")
                    }
                    if let why = ServicePolicy.secretFileRefusal(e.path, folder: WorkspaceStore.resolved(folder)) { throw HostError(.invalid, "--env-file " + why) }
                }
                s.envFiles = q.envFiles.flatMap { $0.isEmpty ? nil : $0 }
                if let t = q.tailnet {
                    guard s.port != nil else { throw HostError(.invalid, "--tailnet needs --port: the mapping goes to the service's port") }
                    guard (1...65535).contains(t) else { throw HostError(.invalid, "--tailnet \(t): an HTTPS port, 1–65535") }
                    if let other = file.services.values.first(where: { $0.tailnet == t }) {
                        throw HostError(.exists, "tailnet port \(t) is the service \(other.name)'s mapping already")
                    }
                    guard TailscalePublish.locate() != nil else {
                        throw HostError(.unavailable, "--tailnet: Dozable's tailnet node is not installed — \(CommandName.current) ui publish tailscale sets it up")
                    }
                    s.tailnet = t
                }
            }
            file.services[q.name] = s
            try ServiceStore.write(store, file)
        } catch {
            workspaceGate.unlock("services")
            throw error
        }
        note(MacPlace.name, "service \(s.name) added (\(OwnerWords.of(owner))\(s.managedElsewhere ? ", managed elsewhere by launchd" : ""))")
        if let g = OwnerWords.group(owner) { try? groups.append(g, GroupLogEntry(by: "doz", action: "service-added", reason: s.name)) }
        else if owner != "mac" { try? workspaces.append(owner, WorkspaceLogEntry(by: "doz", action: "service-added", reason: s.name)) }
        defer { workspaceGate.unlock("services") }
        if s.managedElsewhere || q.start == false { return ServiceDone(service: await serviceRow(s)) }
        // 792 (SV-F1): a service whose first start fails is not added — nothing is left behind (its record, its session).
        do {
            let done = try await serviceStart(s)
            if let code = await macExitedAtOnce(s.session) {
                let last = await mac.keepFinalScreen(s.session) ?? mac.endedScreen(s.session)
                let lines = last.map { Self.lastLines($0.text) } ?? []
                throw HostError(.failed, "\(s.name) exited at once (\(code.map { "exit \($0)" } ?? "exit code unknown"))"
                                + (lines.isEmpty ? "" : " — its last lines:\n" + lines.map { "  " + $0 }.joined(separator: "\n")))
            }
            return done
        } catch {
            _ = try? await serviceRemove(ServiceStore.read(store).services[s.name] ?? s)
            note(MacPlace.name, "service \(s.name) not added: its start failed")
            let e = HostError.from(error)
            throw HostError(e.code, e.message + " — \(s.name) was not added")
        }
    }

    func serviceStart(_ s: ServiceRecord) async throws -> ServiceDone {
        if s.managedElsewhere {
            throw HostError(.invalid, "\(s.name) is managed elsewhere (launchd \(s.launchd!)): Dozable never starts or stops it")
        }
        try serviceUpdate(s.name) { $0.stoppedByYou = nil; $0.pausedUntil = nil; $0.healthFailures = 0 }
        if await mac.isRunning(s.session) {
            await mac.updateRecord(s.session) { r in r.keep = r.keep.map { KeepPolicy.startedByPerson($0, now: Date()) } }
            return ServiceDone(service: await serviceRow(ServiceStore.read(store).services[s.name] ?? s), notice: "\(s.name) runs already")
        }
        try await serviceLaunch(ServiceStore.read(store).services[s.name] ?? s, byKeeper: false)
        let now = ServiceStore.read(store).services[s.name] ?? s
        return ServiceDone(service: await serviceRow(now), notice: serviceTailnetSet(now))
    }

    /// Open the service's session from its record (a person's start, or the keeper's restart): its `--env-file`s read now,
    /// Fenced with its port to listen on and its secret files to read, kept (`restart: always`).
    func serviceLaunch(_ s: ServiceRecord, byKeeper: Bool) async throws {
        var env: [String: String] = [:]
        for e in s.envFiles ?? [] {
            if let why = ServicePolicy.secretFileRefusal(e.path, folder: WorkspaceStore.resolved(s.folder)) {
                throw HostError(.invalid, "\(s.name): --env-file \(why)")
            }
            do { env[e.variable] = ServicePolicy.envValue(try MacFenceHostFS.readRegular(WorkspaceStore.resolved(e.path), maximum: 64 << 10)) }
            catch { throw HostError(.invalid, "\(s.name): --env-file \(e.variable): \(error)") }
        }
        var r = HostRequest(.openSession, name: MacPlace.name)
        r.session = s.session
        r.argv = s.command
        // 792 (SV-F3): it starts in its start folder; Fenced, its service folder stays readable (the start folder is its
        // working folder, with the fence's git protections).
        r.folder = s.cwd ?? s.folder
        r.environment = env.isEmpty ? nil : env
        if s.isolation != "unfenced" {
            let reads = (s.secretFiles ?? []) + (s.cwd != nil ? [s.folder] : [])
            var f = MacFenceRequest(read: reads.isEmpty ? nil : reads, localPorts: s.port.map { [$0] })
            f.keychain = false
            r.macFence = f
        }
        let prior = mac.records().sessions[s.session]?.keep
        _ = try await macOpen(r)
        let now = Date()
        var k = prior ?? MacKeep(since: now)
        k.restart = "always"
        if !byKeeper { k = KeepPolicy.startedByPerson(k, now: now) }
        k.handledPid = nil
        let kept = k
        await mac.updateRecord(s.session) { $0.keep = kept }
        if prior == nil { syncLoginItemForKeepers() }
    }

    /// The tailnet mapping set (`tailscale serve --https=N` → the port). A line for the person when it could not be.
    func serviceTailnetSet(_ s: ServiceRecord) -> String? {
        guard let t = s.tailnet, let p = s.port, s.tailnetSet != true else { return nil }
        guard let b = TailscalePublish.locate() else { return "its tailnet mapping is not set: Dozable's tailnet node is not installed" }
        let run = TailscalePublish.run(TailscalePublish.cli(b, TailscalePublish.paths(store), TailscalePublish.serveServiceArguments(httpsPort: t, port: p)), timeout: 15)
        guard run.ok else { return "its tailnet mapping is not set: \(run.reason)" }
        try? serviceUpdate(s.name) { $0.tailnetSet = true }
        note(MacPlace.name, "service \(s.name): on the tailnet at https port \(t)")
        return nil
    }

    func serviceTailnetClear(_ s: ServiceRecord) -> String? {
        guard let t = s.tailnet, s.tailnetSet == true || ServiceStore.read(store).services[s.name]?.tailnetSet == true else { return nil }
        guard let b = TailscalePublish.locate() else { return "its tailnet mapping could not be cleared: Dozable's tailnet node is not installed" }
        let run = TailscalePublish.run(TailscalePublish.cli(b, TailscalePublish.paths(store), TailscalePublish.serveOffArguments(httpsPort: t)), timeout: 15)
        guard run.ok else { return "its tailnet mapping could not be cleared: \(run.reason)" }
        try? serviceUpdate(s.name) { $0.tailnetSet = nil }
        return nil
    }

    func serviceStop(_ s: ServiceRecord) async throws -> ServiceDone {
        if s.managedElsewhere {
            throw HostError(.invalid, "\(s.name) is managed elsewhere (launchd \(s.launchd!)): Dozable never starts or stops it")
        }
        // A person's stop: marked before the program ends, so its exit is never taken for a crash.
        try serviceUpdate(s.name) { $0.stoppedByYou = Date(); $0.pausedUntil = nil }
        if await mac.isRunning(s.session) {
            var e = HostRequest(.sessionEnd, name: MacPlace.name)
            e.session = s.session
            _ = try await macEnd(e)
        } else {
            await mac.updateRecord(s.session) { r in r.keep = r.keep.map { KeepPolicy.endedByYou($0, now: Date()) } }
            keeperPending.remove(s.session)
        }
        note(MacPlace.name, "service \(s.name) stopped by you — not restarted until you start it")
        return ServiceDone(service: await serviceRow(ServiceStore.read(store).services[s.name] ?? s),
                           notice: "stopped — not restarted until \(CommandName.current) service start \(s.name)")
    }

    /// A deploy window: the keeper waits until `seconds` from now — a death in it is no crash; after it, a service that is
    /// not running is started again (its program left running meanwhile).
    func servicePause(_ s: ServiceRecord, seconds: Int?) async throws -> ServiceDone {
        if s.managedElsewhere { throw HostError(.invalid, "\(s.name) is managed elsewhere: Dozable never pauses it") }
        guard let secs = seconds, secs > 0, TimeInterval(secs) <= ServicePolicy.longestPause else {
            throw HostError(.invalid, "--for: how long, at most a day (10m, 90s, 2h)")
        }
        let until = Date().addingTimeInterval(TimeInterval(secs))
        try serviceUpdate(s.name) { $0.pausedUntil = until }
        await mac.updateRecord(s.session) { r in
            r.keep?.waiting = "paused"
            r.keep?.waitingWhy = "paused for a deploy until \(Self.clock(until)) — not restarted meanwhile"
            r.keep?.nextAt = nil
        }
        keeperPending.remove(s.session)
        note(MacPlace.name, "service \(s.name) paused until \(Self.clock(until))")
        return ServiceDone(service: await serviceRow(ServiceStore.read(store).services[s.name] ?? s),
                           notice: "paused until \(Self.clock(until)): stop, rebuild and start it as you need; after then, Dozable starts it if it is not running")
    }

    nonisolated static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    func serviceRemove(_ s: ServiceRecord) async throws -> ServiceDone {
        var notes: [String] = []
        if !s.managedElsewhere {
            try serviceUpdate(s.name) { $0.stoppedByYou = Date() }
            if let why = serviceTailnetClear(s) { notes.append(why) }
            if await mac.isRunning(s.session) {
                var e = HostRequest(.sessionEnd, name: MacPlace.name)
                e.session = s.session
                _ = try await macEnd(e)
            }
            await sessionGate.lock(MacPlace.name)
            let fence = mac.records().sessions[s.session]?.fence
            if mac.records().sessions[s.session] != nil { await macForget(s.session, fence: fence) }
            sessionGate.unlock(MacPlace.name)
            keeperPending.remove(s.session)
            syncLoginItemForKeepers()
        }
        var f = ServiceStore.read(store)
        f.services[s.name] = nil
        try ServiceStore.write(store, f)
        if s.owner != "mac" { try? workspaces.append(s.owner, WorkspaceLogEntry(by: "doz", action: "service-removed", reason: s.name)) }
        note(MacPlace.name, "service \(s.name) removed")
        return ServiceDone(service: nil, notice: notes.isEmpty ? "removed" : "removed; " + notes.joined(separator: "; "))
    }

    /// A workspace's services at its lifecycle: a finish removes those that live with the run; a delete removes all.
    func servicesAfterLifecycle(_ n: String, _ verb: WorkspaceVerb) async {
        guard verb == .finish || verb == .delete else { return }
        for s in ServiceStore.read(store).services.values where s.owner == n && (verb == .delete || s.lives == "run") {
            do {
                _ = try await serviceRemove(s)
                note(nil, "workspace \(n): its service \(s.name) removed (\(verb == .delete ? "the workspace is deleted" : "it lives with the run"))")
            } catch {
                note(nil, "workspace \(n): its service \(s.name) could not be removed: \(HostError.from(error).message)")
            }
        }
    }

    /// 791e: the ports of `w`'s services, which its agents reach as `host.dozable.internal:PORT` (the host-port list —
    /// never Dozable's own ports: `HostRoute` still refuses those at each connection).
    nonisolated func workspaceServicePorts(_ w: String) -> [UInt16] {
        ServiceStore.read(store).services.values.filter { $0.owner == w && !$0.managedElsewhere }
            .compactMap { $0.port.map { UInt16(clamping: $0) } }.sorted()
    }

    /// `p` with every link in its existing part resolved (the rest as written).
    nonisolated static func realFolderPath(_ p: String) -> String {
        var head = p, tail: [String] = []
        while !FileManager.default.fileExists(atPath: head), head != "/" {
            tail.insert((head as NSString).lastPathComponent, at: 0)
            head = (head as NSString).deletingLastPathComponent
        }
        return ([URL(fileURLWithPath: head).resolvingSymlinksInPath().path] + tail).joined(separator: "/")
    }

    // MARK: the tick

    /// The services' own tick (15 s; `DOZ_TEST_SERVICE_TICK` in a guarded run): the health probes, a deploy window's end.
    public nonisolated func runServices() async {
        let every = ServicePolicy.tick(ProcessInfo.processInfo.environment)
        try? await Task.sleep(for: .seconds(1))
        while !Task.isCancelled {
            await serviceTick()
            try? await Task.sleep(for: .milliseconds(Int(every * 1000)))
        }
    }

    func serviceTick(now: Date = Date()) async {
        guard !readOnly, !handingOver else { return }
        for s in ServiceStore.read(store).services.values where !s.managedElsewhere {
            // A deploy window's end: the keeper back, and the service started when it is not running.
            if let until = s.pausedUntil {
                guard until <= now else { continue }
                try? serviceUpdate(s.name) { $0.pausedUntil = nil }
                await mac.updateRecord(s.session) { r in
                    if r.keep?.waiting == "paused" { r.keep?.waiting = nil; r.keep?.waitingWhy = nil }
                }
                if s.stoppedByYou == nil, !(await mac.isRunning(s.session)) {
                    note(MacPlace.name, "service \(s.name): its deploy window ended and it was not running — started")
                    try? await serviceLaunch(s, byKeeper: false)
                }
                continue
            }
            guard s.stoppedByYou == nil, await mac.isRunning(s.session) else { continue }
            guard let ok = await serviceProbe(s) else { continue }
            var after = s
            let restart: Bool
            (after, restart) = ServicePolicy.probed(s, ok: ok, now: now)
            let healed = after
            try? serviceUpdate(s.name) { r in r.healthAt = healed.healthAt; r.healthOK = healed.healthOK; r.healthFailures = healed.healthFailures }
            if restart {
                note(MacPlace.name, "service \(s.name): \(ServicePolicy.healthFailuresToRestart) health checks failed in a row — restarted")
                // Its program ended (never "by you"): the keeper's exit, backoff and cap follow.
                if let pid = mac.records().sessions[s.session]?.pid, pid > 1 { kill(pid_t(pid), SIGTERM) }
            }
        }
    }

    /// One probe (nil: the service has none — its process alone is its health).
    func serviceProbe(_ s: ServiceRecord) async -> Bool? {
        guard let h = s.health else { return nil }
        if h == "tcp", let p = s.port { return HealthProbe.tcp(p) }
        if h.hasPrefix("http:"), let p = s.port { return await HealthProbe.http(p, path: String(h.dropFirst(5))) }
        if h.hasPrefix("command:") { return HealthProbe.command(String(h.dropFirst(8)), folder: s.folder) }
        return nil
    }
}
