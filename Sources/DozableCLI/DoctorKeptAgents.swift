import Darwin
import Foundation
import DozableKit
import DozableHost

/// 790c: doctor's rows for a Mac that keeps agents running — what would stop them coming back by themselves: sleep,
/// auto-login, FileVault, Claude's folder trust and the Remote Control login. Read only; never a token. A guarded run
/// looks at none of the Mac's own (`facts` says "not looked at").
struct KeptAgentFacts: Equatable {
    /// System sleep in minutes (0: never); nil: not known.
    var sleepMinutes: Int?
    /// The user macOS logs in at boot (nil: none, or not known — `autoLoginKnown`).
    var autoLoginUser: String?
    var autoLoginKnown: Bool
    var fileVaultOn: Bool?
    /// Kept Claude agents' folders Claude has not been told to trust.
    var untrustedFolders: [String]
    /// The Mac's Claude login, in words (`signed in as x`, `expired`, `signed out`), and whether it is good.
    var claudeLogin: String?
    var claudeLoginGood: Bool?
    /// A kept agent asked for Remote Control.
    var remoteControl: Bool
    /// F9: kept FENCED Claude agents that bypass by their settings or screen — Claude asks them to accept bypass at every
    /// start (a fenced home is fresh), and waits.
    var bypassQuestion: [String] = []
}

extension Doctor {
    /// The rows (pure — `MacKeepDoctorTests`).
    static func keptAgentChecks(_ f: KeptAgentFacts) -> [DoctorCheck] {
        var out: [DoctorCheck] = []
        switch f.sleepMinutes {
        case 0?: out.append(DoctorCheck(check: "sleep", status: .ok, detail: "this Mac never sleeps by itself: kept agents keep running"))
        case let m?: out.append(DoctorCheck(check: "sleep", status: .warn,
                                             detail: "this Mac sleeps after \(m) min idle — kept agents pause while it sleeps (System Settings › Energy, or caffeinate)"))
        case nil: out.append(DoctorCheck(check: "sleep", status: .ok, detail: "not known"))
        }
        if f.autoLoginKnown {
            if let u = f.autoLoginUser {
                out.append(DoctorCheck(check: "auto-login", status: .ok, detail: "macOS logs \(u) in at startup: kept agents come back after a restart"))
            } else {
                out.append(DoctorCheck(check: "auto-login", status: .warn,
                                       detail: "nobody is logged in at startup — after a restart kept agents wait until you log in (System Settings › Users & Groups › Automatically log in)"))
            }
        }
        if f.fileVaultOn == true {
            out.append(DoctorCheck(check: "FileVault", status: f.autoLoginUser == nil ? .ok : .warn,
                                   detail: "on — after a restart the Mac waits for your password before anything starts, so kept agents come back only after you log in"))
        } else if f.fileVaultOn == false {
            out.append(DoctorCheck(check: "FileVault", status: .ok, detail: "off"))
        }
        if !f.untrustedFolders.isEmpty {
            out.append(DoctorCheck(check: "folder trust", status: .warn,
                                   detail: "Claude Code will ask whether to trust " + f.untrustedFolders.map { DisplayPath.tilde($0) }.joined(separator: ", ")
                                       + " — a kept agent waits on that question after a restart (Dozable never answers it): open claude there once and answer"))
        } else {
            out.append(DoctorCheck(check: "folder trust", status: .ok, detail: "every kept Claude agent's folder is trusted"))
        }
        if !f.bypassQuestion.isEmpty {
            out.append(DoctorCheck(check: "bypass question", status: .warn,
                                   detail: f.bypassQuestion.joined(separator: ", ") + (f.bypassQuestion.count == 1 ? " is" : " are")
                                       + " kept Fenced and bypasses its permissions by its Claude settings: its fenced home is fresh at each start, so Claude asks you to accept bypass permissions every time and the agent waits until you answer in it, or with \(CommandName.current) sessions answer @mac " + (f.bypassQuestion.first ?? "S") + " bypass"))
        }
        if f.remoteControl {
            switch f.claudeLoginGood {
            case true?: out.append(DoctorCheck(check: "Remote Control login", status: .ok, detail: "this Mac's Claude login: \(f.claudeLogin ?? "signed in")"))
            case false?: out.append(DoctorCheck(check: "Remote Control login", status: .warn,
                                                detail: "this Mac's Claude login is \(f.claudeLogin ?? "not good") — Remote Control needs it: claude, then /login, on the Mac"))
            case nil: out.append(DoctorCheck(check: "Remote Control login", status: .ok, detail: "not known"))
            }
        }
        return out
    }

    /// The facts, read only (nil: not looked at — a guarded run).
    static func keptAgentFacts(records: MacSessionRecords, accounts: [AccountRow],
                               environment env: [String: String] = ProcessInfo.processInfo.environment) -> KeptAgentFacts? {
        guard !TestSafety.guarded(env) else { return nil }
        let kept = records.sessions.values.filter { $0.keep != nil && $0.keep?.endedByYou == nil }
        var f = KeptAgentFacts(sleepMinutes: nil, autoLoginUser: nil, autoLoginKnown: false, fileVaultOn: nil, untrustedFolders: [],
                               claudeLogin: nil, claudeLoginGood: nil,
                               remoteControl: kept.contains { $0.argv.contains { $0 == "--remote-control" || $0.hasPrefix("--remote-control=") } })
        if let o = run("/usr/bin/pmset", ["-g"]) {
            for line in o.split(separator: "\n") {
                let p = line.split(separator: " ", omittingEmptySubsequences: true)
                if p.first == "sleep", p.count >= 2, let m = Int(p[1]) { f.sleepMinutes = m }
            }
        }
        if let o = run("/usr/bin/defaults", ["read", "/Library/Preferences/com.apple.loginwindow", "autoLoginUser"], okOnly: false) {
            f.autoLoginKnown = true
            let u = o.trimmingCharacters(in: .whitespacesAndNewlines)
            f.autoLoginUser = u.isEmpty || u.contains("does not exist") ? nil : u
        }
        if let o = run("/usr/bin/fdesetup", ["status"]) { f.fileVaultOn = o.contains("FileVault is On") }
        // Claude's own record of trusted folders (read only).
        let file = ClaudeLogin.configFile(configDir: env["CLAUDE_CONFIG_DIR"])
        let projects = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["projects"] as? [String: Any] ?? [:]
        for r in kept where MacPlace.isClaude(r.argv) {
            let p = (projects[r.workdir] as? [String: Any]) ?? (projects[URL(fileURLWithPath: r.workdir).resolvingSymlinksInPath().path] as? [String: Any])
            if p?["hasTrustDialogAccepted"] as? Bool != true { f.untrustedFolders.append(r.workdir) }
        }
        for (s, r) in records.sessions.sorted(by: { $0.key < $1.key }) where r.keep != nil && r.keep?.endedByYou == nil && r.fence != nil && MacPlace.isClaude(r.argv) {
            let eff = ClaudePermissionMode.effective(argv: r.argv, workdir: r.workdir, environment: env, screenBypass: r.bypassFrom == "screen")
            if eff.bypass, eff.from != "command" { f.bypassQuestion.append(s) }
        }
        if let mac = accounts.first(where: { $0.kind == AccountKind.mac.rawValue }) {
            f.claudeLoginGood = mac.state == "ok"
            f.claudeLogin = mac.state == "ok" ? "signed in" + (mac.identity.map { " as " + $0 } ?? "") : mac.state
        }
        return f
    }

    /// A read-only system command's output (nil: it failed, or `okOnly` and it exited non-zero).
    private static func run(_ path: String, _ args: [String], okOnly: Bool = true) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if okOnly && p.terminationStatus != 0 { return nil }
        if !okOnly && p.terminationStatus != 0 { return "" }
        return String(decoding: d, as: UTF8.self)
    }
}
