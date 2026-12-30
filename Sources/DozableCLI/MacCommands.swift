import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

/// `@mac` on the command line: the commands that take it as their PLACE, the one refusal for every other, and how its
/// sessions are shown.
enum MacCLI {
    /// The commands that take `@mac`.
    static let takes: Set<ObjectIdentifier> = Set([Run.self, Attach.self, SessionsList.self, SessionsEnd.self, SessionsRestart.self,
                                                   SessionsKeep.self, SessionsUnkeep.self, SessionsConsentGive.self, SessionsConsentRevoke.self,
                                                   SessionsStatus.self, SessionsFindConversation.self, SessionsAnswer.self, SessionsRef.self,
                                                   SessionsSend.self, SessionsScreen.self, SessionsWait.self, SessionsWatch.self, SessionsResume.self, SessionsFg.self, SessionsBridges.self,
                                                   // a FENCED session's network: doz net … @mac --session S
                                                   NetShow.self, NetAllow.self, NetDeny.self, NetPolicyCommand.self, NetLog.self,
                                                   // a workspace's agents: @mac/SESSION (bare @mac is refused by the daemon, naming the form)
                                                   WorkspaceNew.self, WorkspaceAdopt.self, WorkspaceRelease.self]
                                                  .map { ObjectIdentifier($0 as Any.Type) })

    /// The refusal for a parsed command that names `@mac` (before any `--`) and does not take it; nil otherwise.
    static func refusal(_ command: any ParsableCommand, args: [String]) -> HostError? {
        let before = Array(args.prefix { $0 != "--" })
        guard before.contains(MacPlace.name), !takes.contains(ObjectIdentifier(type(of: command) as Any.Type)) else { return nil }
        let words = before.prefix { $0 != MacPlace.name }.filter { !$0.hasPrefix("-") }
        return MacPlace.refusal("doz " + (words.isEmpty ? "this command" : words.joined(separator: " ")))
    }

    /// `doz ls`'s last line — nil when this Mac holds no session (read from the socket folder: no host is asked).
    static func summaryLine(_ store: DozableStore) async -> String? {
        let rows = await MacSessions(store: store, readOnly: true).rows()
        guard !rows.isEmpty else { return nil }
        let running = rows.filter { !$0.ended }.count
        let gone = rows.filter { $0.gone == true }.count
        let ended = rows.count - running - gone
        let fenced = rows.filter { !$0.ended && $0.fenced == true }.count
        var parts = ["\(running) session\(running == 1 ? "" : "s") running"]
        let kept = rows.filter { $0.keep != nil }.count
        if kept > 0 { parts.append("\(kept) kept") }
        if gone > 0 { parts.append("\(gone) gone") }
        if ended > 0 { parts.append("\(ended) ended") }
        let how = fenced == 0 ? "no isolation" : fenced == running ? "fenced" : "\(fenced) fenced, \(running - fenced) no isolation"
        return "this Mac: " + parts.joined(separator: ", ") + " (\(how)) — \(CommandName.current) sessions @mac"
    }

    /// The sessions on this Mac that run now (read from the socket folder; no host asked).
    static func running(_ store: DozableStore) async -> [String] {
        await MacSessions(store: store, readOnly: true).rows().filter { !$0.ended }.map(\.name)
    }

    /// End each through the host (`session-end`; a host is started when none runs). Returns the ones that ended.
    static func endAll(_ names: [String], _ g: GlobalOptions) -> [String] {
        var ended: [String] = []
        for s in names {
            var r = HostRequest(.sessionEnd, name: MacPlace.name)
            r.session = s
            if let m = try? HostClient.request(r, store: g.dozableStore, autostart: true), m.ok == true { ended.append(s) }
        }
        return ended
    }

    /// Remove the store's socket folder — only when it is ours (a folder, not a link, our own, 0700).
    static func removeSocketFolder(_ store: DozableStore) {
        let dir = MacPlace.socketDirectory(store: store)
        guard MacPlace.folderProblem(dir) == nil else { return }
        try? FileManager.default.removeItem(atPath: dir)
    }

    /// Ask on the terminal; no terminal: no.
    static func ask(_ question: String) -> Bool {
        let fd = open("/dev/tty", O_RDWR)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let prompt = "\(question) [y/N] "
        _ = prompt.withCString { write(fd, $0, strlen($0)) }
        var buf = [UInt8](repeating: 0, count: 64)
        let n = read(fd, &buf, buf.count)
        let a = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : ""
        return a == "y" || a == "yes"
    }

    /// "in NAME", or "on this Mac".
    static func inPlace(_ name: String) -> String { MacPlace.isPlace(name) ? "on this Mac" : "in \(name)" }

    /// A session's state in words (`doz sessions @mac`).
    static func state(_ s: SessionRow) -> String {
        var t = s.gone == true ? "gone (the Mac restarted, or its holder was killed)"
            : s.ended ? "ended (exit \(s.exitCode.map(String.init) ?? "?"))" : "running"
        if let f = s.fence {
            t += " · " + f.state
            if !s.ended, f.network == "waiting (no daemon)" { t += " · network waiting (no daemon)" }
        } else if !s.ended { t += " · no isolation" }
        if s.bypassed == true { t += " · " + (s.fence != nil ? "permissions bypassed — fenced" : MacPlace.bypassedMark) }
        if let b = s.bypassFrom { t += " (\(b))" }                    // 790c (F6)
        for m in s.claudeMarks ?? [] { t += " · " + m }                // 790c
        if let k = s.keep { t += " · " + k.words() }          // 790a
        if !s.ended, let h = MacHolderAge.stateWords(s.holder) { t += " · " + h }      // 942: its holder's doz
        // 790b: left in an older login; a kept No-fence bypass agent's standing consent.
        if s.oldLogin == true { t += " · left in the old login (restart it)" }
        if s.consentNeeded == true, s.keep?.waiting != "consent" { t += s.consent != nil ? " · starts by itself (your consent)" : " · starts by itself only with your consent" }
        return t
    }

    /// 942: the one stderr line under a listing of this Mac's sessions when any runs on an older doz (nil: none does).
    static func outdatedFooter(_ rows: [SessionRow]) -> String? {
        let behind = rows.filter { !$0.ended && $0.holder?.behind == true }
        guard let current = behind.first?.holder?.current else { return nil }
        return MacHolderAge.footer(behind: behind.count, current: current)
    }

    /// `doz sessions @mac`'s table.
    static func table(_ rows: [SessionRow]) -> String {
        var t = [["SESSION", "PID", "STATE", "AGENT", "ATTENTION", "FOLDER", "COMMAND"]]
        for s in rows {
            t.append([s.name, s.pid.map(String.init) ?? "—", state(s), s.status?.label ?? "—", AttentionColumn.words(s.status),
                      s.folder.map { DisplayPath.tilde($0) } ?? "—", s.command])
        }
        return Out.table(t)
    }
}

/// 859: the ATTENTION column of the session tables — what the agent needs from you ("waiting on you · permission", "your
/// turn", "working", "idle"), the daemon's settled value; "—" for a program that reports nothing (or an older daemon).
/// AGENT stays the program's own word beside it, so a script that matches "done" keeps working.
enum AttentionColumn {
    static func words(_ s: SessionStatus?) -> String { s?.attention?.words ?? "—" }
}
