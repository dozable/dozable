import Foundation
import DozableKit

/// 612: the agents' status — what each session's program says it is doing (OSC 7501).
///
/// deckhold (in the guest) answers the protocol's query, keeps each session's records and pushes the ROOT
/// record to a status WATCHER (`Sandbox.watchStatus` — `deckhold pipe` + WATCH: no size, no screen, not a
/// viewer). The host holds one watcher per session of a RUNNING sandbox: opened when a session is opened or
/// attached and, after the sandbox comes to run (a boot, a wake, a resume), for every session `deckhold ls`
/// lists; dropped when it sleeps or stops (the library detaches every connection), re-opened at the next run.
/// What they report is kept in memory (`statuses`) — `ls` reads it, never the guest (a poller never runs a
/// guest command) — and each change is ONE `session-status` event, deduplicated. host.log gets the metadata
/// (state, kind, app), never the program's text.
///
/// Lifetimes (the spec's): `working` and `blocked` end when the program does; `done` and `error` survive it
/// (until the session is opened again, or the sandbox stops). A holder older than this build (a session that
/// was started before an update keeps its own deckhold) drops a WATCH: that session is not asked again until
/// it restarts or the sandbox runs again.
extension HostCore {
    /// The key of `statusWatches` and its companions (648: `HostCore+Grids` asks over the same watchers).
    static func key(_ sandbox: String, _ session: String) -> String { sandbox + "\u{0}" + session }

    /// Open a watcher on `session` unless one runs, is being opened, or its holder cannot answer.
    func watchStatus(_ name: String, session: String) async {
        // @mac (this Mac) has no `Managed`: its holders are always "running" and watched on their sockets.
        let onMac = MacPlace.isPlace(name)
        guard !readOnly, onMac || managed[name] != nil else { return }
        let key = Self.key(name, session)
        guard statusWatches[key] == nil, !statusOpening.contains(key), !statusUnsupported.contains(key) else { return }
        if let m = managed[name], !onMac { guard await m.sandbox.phase == .running else { return } }
        statusOpening.insert(key)
        defer { statusOpening.remove(key) }
        let conn: SessionConnection
        if onMac {
            conn = mac.watchStatus(session)
        } else {
            guard let m = managed[name] else { return }
            do { conn = try await m.sandbox.watchStatus(session) } catch { return }
        }
        statusWatches[key] = conn
        statusWatchEpochs[key] = sessionRegistry.entry(name, session)?.epoch     // 635: what its `.ended` may remove
        // 859: a program runs (again): an auth block is never "waiting" within the start grace of this.
        statusWatchedSince[key] = Date()
        if programEnded.remove(key) != nil { settleAttention(name, session: session) }
        Task.detached { [weak self] in
            var last: SessionOutput?
            for await out in conn.output {
                switch out {
                case .status(let p): await self?.statusReported(name, session: session, p)
                case .continued(let n): await self?.sessionContinued(name, session: session, count: n)
                case .ended, .detached: last = out
                case .snapshot, .data: break
                }
            }
            await self?.statusWatchEnded(name, session: session, conn, last)
        }
    }

    /// The sandbox came to run: watch every live session (one `deckhold ls`, once per transition — never on a poll).
    func refreshStatusWatches(_ name: String) async {
        guard !readOnly, let m = managed[name] else { return }
        for k in statusUnsupported where k.hasPrefix(name + "\u{0}") { statusUnsupported.remove(k) }
        // Wait out the operation that made it run (a wake's guest fixes), at most a minute.
        for _ in 0..<300 {
            if !(await m.sandbox.status.busy) { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let mark = sessionRegistry.epoch
        guard await m.sandbox.phase == .running, let list = try? await m.sandbox.sessions() else { return }
        reconcileSessions(name, list, mark: mark)                     // 635: this run's authoritative set
        let live = Set(list.filter { !$0.isEnded }.map(\.name))
        // A program that ended while nobody watched: what ends with it is over.
        for (session, s) in statuses[name] ?? [:] where !live.contains(session) && s.state.endsWithProgram {
            setStatus(name, session: session, nil)
        }
        for s in list where !s.isEnded { await watchStatus(name, session: s.name) }
    }

    /// 865: the session's holder continued its program after a Ctrl-Z (a suspend nothing here can `fg`): one line in host.log
    /// (never the screen's text), and the session's attached terminals are told (`HostServer.startContinuedPush`).
    func sessionContinued(_ name: String, session: String, count: Int) {
        guard managed[name] != nil || MacPlace.isPlace(name) else { return }
        let program = MacPlace.isPlace(name) ? (mac.records().sessions[session]?.argv.first.map { ($0 as NSString).lastPathComponent } ?? session) : session
        var e = HostEvent(kind: .note, sandbox: name, text: "session \(session): \(program) was suspended (Ctrl-Z) — continued; nothing here can fg it")
        e.session = session
        e.notice = "continued"
        hub.yield(e)
        if !readOnly { HostLog.line(e.line + " (\(count) so far)") }
        keepHostEvent(e)
    }

    /// 865: what a terminal attached to `session` shows when its program was continued after a Ctrl-Z (nil: another session's).
    nonisolated static func continuedNotice(_ e: HostEvent, place: String, session: String) -> BridgeNotice? {
        guard e.notice == "continued", e.sandbox == place, e.session == session, let text = e.text else { return nil }
        let prefix = "session \(session): "
        return BridgeNotice("continued", text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text)
    }

    func statusReported(_ name: String, session: String, _ p: ProgramStatus?) {
        guard managed[name] != nil || MacPlace.isPlace(name) else { return }
        statusRetries[Self.key(name, session)] = nil
        setStatus(name, session: session, p.map { SessionStatus(session: session, $0) })
    }

    /// Keep `s` (nil: none) and tell it — once per change of the report (its age is not a change).
    func setStatus(_ name: String, session: String, _ s: SessionStatus?) {
        let old = statuses[name]?[session]
        switch (old, s) {
        case (nil, nil): return
        case (let o?, let n?) where o.sameReport(as: n): return
        default: break
        }
        statuses[name, default: [:]][session] = s
        if statuses[name]?.isEmpty == true { statuses[name] = nil }
        // 859: what it needs from a person, kept on the record (every reader gets it stamped) — the event below carries it.
        if s != nil { settleAttention(name, session: session) } else { attentionTimers.removeValue(forKey: Self.key(name, session))?.cancel() }
        statusTimes(name, session: session, from: old?.state, to: s?.state)
        // 685 M1: a Claude Code session on this Mac that turned idle may hold another conversation now.
        if MacPlace.isPlace(name), !readOnly { macStatusChanged(session, from: old?.state, to: s?.state) }
        // 678 B7: a session at work means no memory balloon (given back now; a wake's inflate waits for idle).
        // (each task sends the state as it is when it runs, so two changes in a row cannot land in the wrong order)
        if let sb = managed[name]?.sandbox {
            Task { await sb.setSessionsBusy(await self.sessionsWorking(name)) }
        }
        // A space's frames: its state may have changed (the label names the session and its activity, never its message).
        spaceFramesPoke(nil, "\(session): \(SpaceStateBuilder.activity(s))")
        let now = statuses[name]?[session]
        var e = HostEvent(kind: .sessionStatus, sandbox: name, text: now?.logLine ?? "session \(session): no status")
        e.session = session
        e.sessionStatus = now
        hub.yield(e)
        if !readOnly { HostLog.line(e.line) }
    }

    private func statusWatchEnded(_ name: String, session: String, _ conn: SessionConnection, _ last: SessionOutput?) async {
        let key = Self.key(name, session)
        var epoch: UInt64?
        if statusWatches[key] === conn { statusWatches[key] = nil; epoch = statusWatchEpochs.removeValue(forKey: key) }
        switch last {
        case .ended:
            // 635: the program it watched ended — unless the name was opened again since (a restart: a newer
            // epoch), which then gets a watcher of its own.
            if let e = epoch, let now = sessionRegistry.entry(name, session)?.epoch, now != e {
                await watchStatus(name, session: session)
                return
            }
            if let e = epoch { sessionRegistry.ended(name, session, ifEpoch: e) }
            // 859: no program runs: what it said is idle now (a done one's "your turn" with it).
            programEnded.insert(key)
            // The program exited (or there is no such session): working/blocked end with it.
            if let s = statuses[name]?[session], s.state.endsWithProgram { setStatus(name, session: session, nil) }
            else { refreshAttention(name, session: session) }
            // 882: a `session-watch` stream's `ended` line (after the status the end cleared).
            sessionEnded(name, session: session)
            // 749: a workspace agent's program on this Mac that exited non-zero, no end asked: its crash, in its log.
            if MacPlace.isPlace(name), case .ended(let code) = last { await macProgramEnded(session, exitCode: code) }
        case .detached(.sandboxStopped):
            clearStatuses(name)
        case .detached(.transportLost):
            if !conn.sawStatus {
                statusUnsupported.insert(key)          // an older holder: it dropped the WATCH
                return
            }
            // The pipe died under a running sandbox: once more, a moment later.
            let tries = (statusRetries[key] ?? 0) + 1
            statusRetries[key] = tries
            guard tries <= 3 else {
                // 882: its holder is gone for good — a `session-watch` stream's `ended` line.
                if MacPlace.isPlace(name) { sessionEnded(name, session: session) }
                return
            }
            try? await Task.sleep(for: .seconds(1))
            await watchStatus(name, session: session)
        case .detached(.sandboxSleeping), .detached(.closedByClient), .status, .continued, .snapshot, .data, nil:
            break                                      // kept: the next run's watcher says what is current
        }
    }

    /// For the usage statistics' agent status and working time — written to the local metrics: a status was reported
    /// ("agent status"), and how long a program stayed `working` ("agent working", from when it began).
    private func statusTimes(_ name: String, session: String, from: ProgramStatus.State?, to: ProgramStatus.State?) {
        guard let metrics, let m = managed[name] else { return }
        let key = Self.key(name, session)
        if from == nil, to != nil {
            _ = metrics.record(run: metricsRun, action: "agent status", sandbox: name, image: m.config.image, startedAt: Date(), durationMs: 0)
        }
        if to == .working, from != .working { workingSince[key] = Date() }
        if from == .working, to != .working, let since = workingSince.removeValue(forKey: key) {
            _ = metrics.record(run: metricsRun, action: "agent working", sandbox: name, image: m.config.image, startedAt: since,
                               durationMs: Date().timeIntervalSince(since) * 1000)
        }
    }

    /// 678 B7: a session of `name` reports `working`.
    func sessionsWorking(_ name: String) -> Bool { statuses[name]?.values.contains { $0.state == .working } ?? false }

    /// The sandbox stopped (or was deleted): its programs are gone, and so is what they said.
    func clearStatuses(_ name: String) {
        for (session, s) in statuses[name] ?? [:] where s.state == .working { statusTimes(name, session: session, from: .working, to: nil) }
        statuses[name] = nil
        clearAttention(name)
        for k in statusUnsupported where k.hasPrefix(name + "\u{0}") { statusUnsupported.remove(k) }
        for k in statusRetries.keys where k.hasPrefix(name + "\u{0}") { statusRetries[k] = nil }
        for k in statusWatchEpochs.keys where k.hasPrefix(name + "\u{0}") { statusWatchEpochs[k] = nil }
    }

    /// `ls`'s fields, from memory.
    func statusFields(_ name: String, into i: inout SandboxInfo) {
        guard let all = statuses[name]?.values, !all.isEmpty else { return }
        let list = all.sorted { $0.session < $1.session }
        i.sessionStatuses = list
        i.agentStatus = SessionStatus.mostUrgent(list)
        i.agentWorking = list.contains { $0.state == .working }
    }

    /// `sessions`' rows: a live session's status as deckhold says it now (the INFO line), an ended or saved
    /// one's as the host kept it (`done`/`error` survive the program).
    func withStatuses(_ name: String, _ rows: [SessionRow], live: [SessionInfo]?) -> [SessionRow] {
        let infos = Dictionary((live ?? []).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        return rows.map { row in
            var r = row
            if let info = infos[row.name], !info.isEnded, r.saved != true {
                r.status = info.status.map { SessionStatus(session: row.name, $0) }
                // The host's own copy, when it has the same report, keeps its time (and its attention, 859).
                if let kept = statuses[name]?[row.name], let now = r.status, kept.sameReport(as: now) { r.status = kept }
                else { r.status = stampedStatus(name, session: row.name, r.status) }
            } else {
                r.status = statuses[name]?[row.name]
            }
            return r
        }
    }
}
