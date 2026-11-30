import DozableKit
import Foundation

// 791m — the consent model, rethought (ActingFor.swift has the rules and their words). Keeping is consenting: whoever may
// start an agent the way it runs (rule 2) keeps it, and that IS the consent for Dozable to restart it and to start it at
// login — no second step. Raising its privilege clears "kept" (rule 3); every keep says who made it (rule 4); a person
// alone makes an agent trusted, and revoking that suspends what it kept (rule 5). What agents did as you is listed in Done
// for you (`<store>/done-for-you.jsonl`, this Mac only), each undoable where it can be by exactly one HostOp.

/// One act an agent did as you.
public struct DoneForYouEntry: Codable, Equatable, Sendable {
    public var v = 1
    public var id: String
    public var at: Date
    /// Who (`Acting.words`).
    public var by: String
    /// What, in words ("kept ed running (No fence, bypassed)").
    public var act: String
    /// The agent or role it was about (`@mac/S`, `W/NAME`).
    public var subject: String
    /// It goes in the daily digest: a No-fence agent kept, a role granted, the daemon restarted, an upgrade.
    public var highImpact: Bool?
    /// Its undo, as the one HostOp it is: `session-keep` (`session`, keep false) or `permissions-revoke` (`agent`, `role`).
    public var undoOp: String?
    public var undoSession: String?
    public var undoAgent: String?
    public var undoRole: String?
    public var undoneAt: Date?
    public init(id: String, at: Date, by: String, act: String, subject: String) {
        self.id = id; self.at = at; self.by = by; self.act = act; self.subject = subject
    }
    public var undoable: Bool { undoOp != nil && undoneAt == nil }
}

/// `done-for-you`'s answer.
public struct DoneForYouList: Codable, Equatable, Sendable {
    public var entries: [DoneForYouEntry]
    public var notice: String?
    public init(entries: [DoneForYouEntry], notice: String? = nil) { self.entries = entries; self.notice = notice }
}

public enum DoneForYou {
    public static func url(_ store: DozableStore) -> URL { store.root.appendingPathComponent("done-for-you.jsonl") }

    /// Every entry, newest first; an undo is a later line with the same id and `undoneAt` (the newest line of an id wins).
    public static func read(_ store: DozableStore) -> [DoneForYouEntry] {
        guard let d = try? Data(contentsOf: url(store)) else { return [] }
        var byID: [String: DoneForYouEntry] = [:]
        for line in d.split(separator: 10) {
            if let e = try? HostWire.decoder.decode(DoneForYouEntry.self, from: Data(line)) { byID[e.id] = e }
        }
        return byID.values.sorted { $0.at > $1.at }
    }

    public static func append(_ store: DozableStore, _ e: DoneForYouEntry) {
        guard var d = try? HostWire.encoder.encode(e) else { return }
        d = Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\n", with: "").utf8)
        d.append(10)
        let u = url(store)
        if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let h = try? FileHandle(forWritingTo: u) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: d)
    }

    /// The day's high-impact acts (pure): the digest's lines.
    public static func digest(_ entries: [DoneForYouEntry], since: Date) -> [String] {
        entries.filter { $0.highImpact == true && $0.at >= since && $0.undoneAt == nil }.reversed().map { "\($0.by): \($0.act)" }
    }
}

extension HostCore {
    // MARK: who acts

    /// Who acts in `r` (rule 4's words; rule 2's ceiling): an agent by its token, a Claude Code tool shell, else you.
    nonisolated func acting(_ r: HostRequest) -> Acting {
        if let a = r.actAs, case .agent(let w, let n)? = try? Caller.of(r) {
            _ = a
            return .agent(workspace: w, name: n, trusted: isTrusted(workspace: w, name: n))
        }
        if r.actor?.from == "browser" { return .you }
        guard r.actor?.claudeCode == true else { return .you }
        if let id = r.actor?.claudeSession {
            for (s, rec) in mac.records().sessions where rec.claudeSessionID == id || (rec.claudeSessionIDs ?? []).contains(id) {
                if let w = workspaces.membership()["mac:" + s], let name = workspaceAgentName(w, session: s) { return .runsAsYou(name) }
                return .runsAsYou(s)
            }
        }
        return .claudeCode(r.actor?.claudeSession)
    }

    /// The agent holds the trusted role (`superadmin`, everywhere) — by its own name or its bot's.
    nonisolated func isTrusted(workspace w: String, name n: String) -> Bool {
        let grants = (try? grantStore.read().grants) ?? []
        let bot = (try? workspaces.read(w))?.agents.last { $0.name == n && $0.endedAt == nil }?.bot
        let subjects = [GrantSubject.agent(w, n).stored] + (bot.map { [GrantSubject.bot($0).stored] } ?? [])
        let now = Date()
        return grants.contains { subjects.contains($0.subject) && $0.effectiveRole == "superadmin" && $0.scope == GrantScope.everywhere.stored && ($0.until.map { $0 > now } ?? true) }
    }

    nonisolated var agentsActAsYou: Bool { ActingFor.agentsActAsYou(mac.hostEnvironment) }

    // MARK: rule 2 — who may keep it

    /// Why `who` may not keep session `s` as it runs (nil: it may).
    func keepRefusal(_ who: Acting, session s: String, rec: MacSessionRecord) -> String? {
        let (_, _, eff) = consentFacts(rec)
        return ActingFor.keepRefusal(who, agent: keptName(s), fenced: rec.fence != nil, bypass: eff.bypass, agentsActAsYou: agentsActAsYou)
    }

    /// The keep of session `s` is recorded as `who`'s (rule 4), for its command now (rule 3), in the log and — an agent's —
    /// in Done for you.
    func recordKeep(_ s: String, by who: Acting) async {
        guard let rec = mac.records().sessions[s] else { return }
        let (_, cmd, eff) = consentFacts(rec)
        var agentSubject: String?
        if case .agent(let w, let n, _) = who { agentSubject = w + "/" + n }
        await mac.updateRecord(s) { r in
            r.keep?.keptBy = who.words
            r.keep?.keptByAgent = agentSubject
            if r.keep?.workspace == nil { r.keep?.keptCommand = cmd }
            r.keep?.suspendedAt = nil
            r.keep?.suspendedWhy = nil
        }
        note(MacPlace.name, "\(keptWho(s)) is kept running — kept by \(who.words)")
        guard who.isAgent else { return }
        let noFence = rec.fence == nil
        var e = DoneForYouEntry(id: String(UUID().uuidString.prefix(8)).lowercased(), at: Date(), by: who.words,
                                act: "kept \(keptName(s)) running" + (noFence ? " (No fence" + (eff.bypass ? ", permissions bypassed)" : ")") : ""),
                                subject: consentSubject(session: s))
        e.highImpact = noFence ? true : nil
        e.undoOp = HostOp.sessionKeep.rawValue
        e.undoSession = s
        DoneForYou.append(store, e)
    }

    // MARK: rule 3 — more power clears "kept"

    /// Whether session `s`'s keep was voided because its command is now more powerful than the one it was kept for (and so
    /// it is no longer kept: said, in Needs you). A keep with no recorded command records it now.
    func keepVoidedIfRaised(_ s: String) async -> Bool {
        guard let rec = mac.records().sessions[s], let k = rec.keep else { return false }
        // A service is kept by its own record (its command is the service's, started from it each time): not this rule's.
        if ServiceStore.forSession(store, s) != nil { return false }
        let (_, cmd, _) = consentFacts(rec)
        // Only a keep that recorded its command (a person's or an agent's keep of a loose agent) is compared: a workspace's
        // agent is started from its workspace's record (its fence is the workspace's), whose own changes decide.
        guard let kept = k.keptCommand, k.workspace == nil else { return false }
        guard let why = ActingFor.raised(from: kept, to: cmd) else {
            if kept != cmd { await mac.updateRecord(s) { $0.keep?.keptCommand = cmd } }   // narrowed: the narrower one now
            return false
        }
        await mac.updateRecord(s) { $0.keep = nil }
        keeperPending.remove(s)
        if let w = k.workspace, let name = workspaceAgentName(w, session: s) {
            _ = try? await workspaceUpdate(w) { r in try Self.applyKeepEdits(&r, keep: [], unkeep: [name]) }
        }
        let text = "\(keptName(s)) is no longer kept: \(why) since it was kept by \(k.keptBy ?? "you") — keep it again (\(CommandName.current) sessions keep @mac \(s)) if that is meant"
        note(MacPlace.name, text)
        await keeperNeedsYou(s, kind: "health.keep-voided", title: "\(keptName(s)) is no longer kept: it became more powerful", text: text)
        syncLoginItemForKeepers()
        return true
    }

    // MARK: 790b's consents, folded in

    /// `consents.json` read once at the daemon's start: each valid consent's kept agent is "kept by you (given … through …)";
    /// one waiting for consent is restarted. The file is left as it is (read-only here; nothing else reads it now).
    func foldConsents() async {
        guard !readOnly else { return }
        let file = StartConsent.read(store)
        let f = DateFormatter(); f.dateFormat = "d MMM"
        for (s, rec) in mac.records().sessions {
            guard rec.keep != nil else { continue }
            let subject = consentSubject(session: s)
            if rec.keep?.keptBy == nil, let c = file.consents.last(where: { $0.subject == subject }) {
                let words = "you (given \(f.string(from: c.at)) through the \(c.by))"
                await mac.updateRecord(s) { $0.keep?.keptBy = words }
            }
            if rec.keep?.waiting == "consent" {
                await mac.updateRecord(s) { $0.keep?.waiting = nil; $0.keep?.waitingWhy = nil; $0.keep?.nextAt = Date() }
                note(MacPlace.name, "\(keptWho(s)): keeping is consenting now — restarting it")
            }
        }
    }

    // MARK: rule 5 — a trusted role taken away

    /// The trusted role of `subject` (`W/NAME` or a bot) was revoked: every agent it kept is suspended — not restarted until
    /// someone allowed keeps it again (one keep each), in Needs you.
    func trustedRoleRevoked(_ subject: GrantSubject) async {
        var names: [String] = []
        for (s, rec) in mac.records().sessions {
            guard let by = rec.keep?.keptByAgent else { continue }
            let parts = by.split(separator: "/").map(String.init)
            guard parts.count == 2 else { continue }
            let bot = (try? workspaces.read(parts[0]))?.agents.last { $0.name == parts[1] }?.bot
            guard subject == .agent(parts[0], parts[1]) || bot.map({ subject == .bot($0) }) == true else { continue }
            let why = "\(parts[1]) kept it and is no longer trusted"
            await mac.updateRecord(s) { $0.keep?.suspendedAt = Date(); $0.keep?.suspendedWhy = why; $0.keep?.nextAt = nil }
            keeperPending.remove(s)
            await keeperNeedsYou(s, kind: "health.keep-suspended", title: "\(keptName(s)) is suspended: \(why)",
                                 text: "\(keptName(s)) is not restarted until it is kept again — \(CommandName.current) sessions keep @mac \(s)")
            names.append(s)
        }
        if !names.isEmpty {
            note(MacPlace.name, "trusted role taken from \(subject.display): \(names.count) kept agent\(names.count == 1 ? "" : "s") suspended (\(names.sorted().joined(separator: ", ")))")
            syncLoginItemForKeepers()
        }
    }

    // MARK: Done for you

    func doneForYouList(_ r: HostRequest) async throws -> DoneForYouList {
        if let id = r.needsYouID {
            guard !readOnly else { throw HostError(.unavailable, "an undo needs the daemon") }
            return try await doneForYouUndo(id, r)
        }
        let all = DoneForYou.read(store)
        return DoneForYouList(entries: Array(all.prefix(200)), notice: all.isEmpty ? "nothing was done for you by an agent" : nil)
    }

    /// An undo: exactly the one HostOp the entry names, as you.
    func doneForYouUndo(_ id: String, _ r: HostRequest) async throws -> DoneForYouList {
        guard var e = DoneForYou.read(store).first(where: { $0.id == id }) else { throw HostError(.notFound, "nothing done for you has the id \(id.prefix(20))") }
        guard e.undoable else { throw HostError(.invalid, e.undoneAt != nil ? "it was undone already" : "this one can't be undone from here") }
        var op = HostRequest(.sessionKeep, name: MacPlace.name)
        switch e.undoOp {
        case HostOp.sessionKeep.rawValue:
            op.session = e.undoSession
            op.keep = false
            op.v = HostProtocol.keepVersion
        case HostOp.permissionsRevoke.rawValue:
            op = HostRequest(.permissionsRevoke)
            var p = PermissionsRequest()
            p.agent = e.undoAgent
            p.words = e.undoRole.map { [$0] }
            p.everywhere = true
            op.permissionsRequest = p
        default:
            throw HostError(.invalid, "this one can't be undone from here")
        }
        op.actor = r.actor
        let m = await handle(op)
        if m.ok != true { throw m.error ?? HostError(.failed, "the undo failed") }
        e.undoneAt = Date()
        DoneForYou.append(store, e)
        note(MacPlace.name, "undone (by you): \(e.act), done by \(e.by)")
        return DoneForYouList(entries: [e], notice: "undone: \(e.act)")
    }

    /// The daily digest (rule 4's peer addition): once a day, the high-impact acts done for you since the last one, as one
    /// informational notice in This Mac's Needs you (and the log). Nothing when there were none.
    func doneForYouDigestTick(now: Date = Date()) {
        guard !readOnly else { return }
        // A daemon's first look only starts the day's count (a restarted daemon never repeats yesterday's digest at once).
        if lastDigestAt == .distantPast { lastDigestAt = now; return }
        guard now.timeIntervalSince(lastDigestAt) >= 86_400 else { return }
        let since = lastDigestAt
        lastDigestAt = now
        let lines = DoneForYou.digest(DoneForYou.read(store), since: since)
        guard !lines.isEmpty else { return }
        var item = FeedNeedsYou(at: now, feed: "health", kind: "trust.digest", title: "Done for you today: \(lines.count) act\(lines.count == 1 ? "" : "s") that matter",
                                text: lines.prefix(10).joined(separator: "; ") + (lines.count > 10 ? "; and \(lines.count - 10) more" : "")
                                    + " — \(CommandName.current) daemon done-for-you lists and undoes them",
                                source: "this Mac", id: "digest-" + String(Int(now.timeIntervalSince1970)))
        item.dismissible = true
        feedNeedsYou[MacPlace.name] = Array(((feedNeedsYou[MacPlace.name] ?? []).filter { $0.kind != "trust.digest" } + [item]).suffix(20))
        note(nil, "done for you since \(Self.hhmm(since)): " + lines.joined(separator: "; "))
    }
}
