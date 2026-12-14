import Foundation
import DozableKit

/// 859: what each session's agent needs from a person — `SessionAttention`, settled HERE so every client agrees (the
/// terminal frame, `doz sessions`, the dashboard). The value lives on the status record itself (`statuses[…].attention`),
/// so every reader of a status gets it stamped; the program never sets it and `sameReport` ignores it.
///
/// - Worked out by `Attention.of` (pure) from the record, when a person last looked (`lookedAt`), when the status watcher
///   began (`statusWatchedSince`) and whether the program ended (`programEnded`).
/// - A debounce that runs out fires the session's ONE timer (`attentionTimers`); a change of value, or a look, sends one
///   more `session-status` event carrying the same report (an older client only refreshes its poll).
/// - "Looked" is memory only: an attach (controller or watcher; never a web pane's background attach), a person's key or
///   a focus-in, the dashboard showing the session's tab in a focused window (`session-looked`).
extension HostCore {
    /// The value for `s` (a status of `name`'s `session`) now.
    func attentionFor(_ name: String, session: String, _ s: SessionStatus?, now: Date = Date()) -> (value: SessionAttention?, nextChange: Date?) {
        let key = Self.key(name, session)
        return Attention.of(status: s, now: now, lookedAt: lookedAt[key], watchedSince: statusWatchedSince[key],
                            running: !programEnded.contains(key))
    }

    /// `s` with the attention it has now (the kept record's when it is the same report, else worked out now).
    func stampedStatus(_ name: String, session: String, _ s: SessionStatus?) -> SessionStatus? {
        guard var s else { return nil }
        if let kept = statuses[name]?[session], kept.sameReport(as: s), let a = kept.attention {
            s.attention = a
        } else {
            s.attention = attentionFor(name, session: session, s).value
        }
        return s
    }

    /// Work the session's attention out again and keep it on its record; arm its timer. Returns true when the value
    /// changed (the caller sends the event, or `refreshAttention` does).
    @discardableResult
    func settleAttention(_ name: String, session: String, now: Date = Date()) -> Bool {
        let key = Self.key(name, session)
        attentionTimers.removeValue(forKey: key)?.cancel()
        guard let s = statuses[name]?[session] else { return false }
        let (value, next) = attentionFor(name, session: session, s, now: now)
        let changed: Bool
        switch (s.attention, value) {
        case (nil, nil): changed = false
        case (let a?, let b?): changed = !a.sameValue(as: b)
        default: changed = true
        }
        if changed || s.attention?.since != value?.since { statuses[name]?[session]?.attention = value }
        if let next {
            let wait = max(0, next.timeIntervalSince(now)) + 0.02
            attentionTimers[key] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                await self?.refreshAttention(name, session: session)
            }
        }
        return changed
    }

    /// The attention may have changed by itself (a debounce ran out) or by a look: settled again, and when it changed, one
    /// `session-status` event with the same report (its attention stamped).
    func refreshAttention(_ name: String, session: String, force: Bool = false) {
        guard settleAttention(name, session: session) || force, let s = statuses[name]?[session] else { return }
        var e = HostEvent(kind: .sessionStatus, sandbox: name, text: s.logLine)
        e.session = session
        e.sessionStatus = s
        hub.yield(e)
        if MacPlace.isPlace(name) { sessionsWatch.status(session, s) }        // 883
        if !readOnly { HostLog.line(e.line) }
    }

    /// A person looked at `session` of `name` (an attach, a key, a focus-in, the dashboard's tab). Its "your turn" is over.
    func sessionLooked(_ name: String, session: String, at: Date = Date()) {
        let key = Self.key(name, session)
        lookedAt[key] = at
        refreshAttention(name, session: session)
    }

    /// Forget what attention keeps for `name` (the sandbox stopped, or was removed).
    func clearAttention(_ name: String) {
        let prefix = name + "\u{0}"
        for k in attentionTimers.keys where k.hasPrefix(prefix) { attentionTimers.removeValue(forKey: k)?.cancel() }
        for k in statusWatchedSince.keys where k.hasPrefix(prefix) { statusWatchedSince[k] = nil }
        for k in programEnded where k.hasPrefix(prefix) { programEnded.remove(k) }
    }

    /// Every session that waits on you (longest first) and how many are your turn — all places, from memory (`attention`).
    func attentionSummary() -> AttentionSummary {
        var out = AttentionSummary()
        for (place, sessions) in statuses {
            for (session, s) in sessions {
                guard let a = s.attention else { continue }
                switch a.state {
                case .waiting: out.waiting.append(.init(place: place, session: session, reason: a.reason, since: a.since))
                case .yourTurn: out.yourTurn += 1; out.yourTurnSessions.append(place + "/" + session)
                case .working, .idle: break
                }
            }
        }
        out.waiting.sort { $0.since != $1.since ? $0.since < $1.since : ($0.place, $0.session) < ($1.place, $1.session) }
        out.yourTurnSessions.sort()
        return out
    }

    /// The `attention` notice for a terminal attached to `name`'s `session`: its value and the others that wait.
    func attentionNotice(_ name: String, session: String) -> AttentionNotice {
        let here = statuses[name]?[session]?.attention
        let others = attentionSummary().waiting.filter { !($0.place == name && $0.session == session) }
        return AttentionNotice(here: here, others: others.count, firstOther: others.first.map { $0.place + "/" + $0.session })
    }
}
