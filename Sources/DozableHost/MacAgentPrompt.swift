import DozableKit
import Foundation

/// 683 — the facts a Claude Code session on this Mac gets about where it runs: ONE `--append-system-prompt`, combined with
/// every one the person's own argv gives (Claude Code keeps only the last — the sandbox launcher's rule): never for a
/// subcommand, never when the argv replaces the prompt (`--system-prompt…`) or names a prompt file (it is not read here),
/// and not again when a value already holds the facts. `mac.agent_prompt`: `fenced` (default — fenced sessions only),
/// `always` (every session on this Mac), `off`. The recorded argv is the person's; the facts are added at each open.
public enum MacAgentPrompt {
    public static let values = ["fenced", "always", "off"]
    /// The facts' first line (how a value that already holds them is recognised).
    public static let firstLine = "You are running on the person's own Mac, in a session Dozable holds (doz run @mac)."
    static let subcommands: Set<String> = ["mcp", "plugin", "plugins", "setup-token", "doctor", "update", "upgrade", "install", "config",
                                           "migrate-installer", "auth", "agents"]

    /// Whether a session gets the facts: its program is Claude Code, and the setting says so for its mode.
    public static func applies(argv: [String], fenced: Bool, setting: String) -> Bool {
        guard MacPlace.isClaude(argv) else { return false }
        switch setting {
        case "off": return false
        case "always": return true
        default: return fenced
        }
    }

    /// The facts for a session — fenced (`fence`, its agent setup) or not.
    public static func facts(fence f: MacFence?, agent: MacAgentSetup?, workdir: String) -> String {
        var l: [String] = [firstLine]
        guard let f else {
            l.append("- Nothing is around it: it runs as the person — their files, Keychain and network. Work in \(DisplayPath.tilde(workdir)).")
            return l.joined(separator: "\n")
        }
        l.append("- It is FENCED (macOS Seatbelt). It may read and write \(DisplayPath.tilde(f.workdir))"
                 + (f.writable.isEmpty ? "" : " and " + f.writable.map { DisplayPath.tilde($0) }.joined(separator: ", "))
                 + (f.readable.isEmpty ? "" : "; read " + f.readable.map { DisplayPath.tilde($0) }.joined(separator: ", "))
                 + "; read the system and the person's tools. The rest of the home (secrets, configs, other projects) is closed.")
        l.append("- Its own temp folder ($TMPDIR) and caches are per session (they start empty); write nothing to /tmp. Use `swift build --disable-sandbox --cache-path \"$XDG_CACHE_HOME/swiftpm\"` for Swift packages.")
        l.append("- The Keychain is " + (f.keychain ? "OPEN (signing works)." : "closed: code signing, notarisation and saved logins are not available."))
        if f.proxyPort != nil {
            let words = f.presetName ?? "custom"
            l.append("- The network goes only through Dozable's proxy (HTTPS_PROXY is set), by its permissions (\(words)); a refused site answers 403 with the reason. DNS is closed (the proxy resolves names). This Mac's own addresses are never reachable"
                     + (f.anyLocalPort ? "; it may listen on any port and connect to any localhost port (its own servers on a free port) — never Dozable's own (\(f.dozablePorts.map(String.init).joined(separator: ", ")))."
                        : f.localPorts.isEmpty ? "; it may not listen on any port." : "; it may listen on and connect to localhost:" + f.localPorts.map(String.init).joined(separator: ", ") + " only."))
            // 691: services on this Mac it may reach, by name, through the proxy.
            if !f.hostPorts.isEmpty {
                l.append("- Of this Mac it may reach only " + f.hostPorts.map { "port \($0.port) as http://\(HostRoute.hostName):\($0.port)" }.joined(separator: ", ")
                         + " (through the proxy; 127.0.0.1 and localhost stay closed). More ports are the person's choice (doz net allow @mac --session \(f.session) host:PORT).")
            }
            // 692: the secrets it was given — a placeholder each, swapped only on requests to their one destination.
            for s in f.secrets { l.append("- \(s.facts); the secret itself never enters the session, and the placeholder is refused anywhere else.") }
        } else {
            l.append("- It has no network.")
        }
        l.append(gitLine(f))
        if f.xcode {
            l.append("- Swift packages here: `swift build` and `swift test` with `\(MacBuildCommands.swiftFlags)` (SwiftPM's own sandbox cannot nest; add `\(MacBuildCommands.scratchFlag)` to build into the session's own folder — the default `.build` works too).")
            l.append("- Xcode: build with `xcodebuild … -derivedDataPath \"$DOZ_DERIVED\" -scmProvider system` (Xcode's own DerivedData is closed). "
                     + (f.profile == "simulator" ? "The Simulator and LaunchServices are open (what they launch runs outside the fence)." : "The Simulator and LaunchServices are closed."))
        }
        l.append("- Not available: sudo, open, osascript, launchctl, ps, Docker and other container tools; a headless browser needs --no-sandbox.")
        // 821
        l.append(f.chrome
                 ? "- Chrome and Chromium may run (headless or not): start them with --no-sandbox (the fence is their sandbox — Puppeteer needs args: ['--no-sandbox']; Playwright does it by default). They open no other app. A browser kept outside the project, ~/.cache/puppeteer and ~/Library/Caches/ms-playwright cannot be read: it stops at its start (exit 133) — ask the person to open its folder (doz config set mac.fence_read .cache/NAME) or keep the browser in the project."
                 : "- Chrome and Chromium cannot start here (LaunchServices is closed); a session started with --chrome may run them.")
        l.append("- A git config change outside a short list (remotes, branches, a few core keys) stops the session until the person resumes it; git hooks cannot be written.")
        if let a = agent {
            l.append(a.isPrivate
                     ? "- Its settings folder is its own (\(a.config.homeEnv)): the person's instructions and skills are read-only, and changes to its settings are refused. Its conversations are copied back to the person's when it ends."
                     : "- Its settings folder is the person's own \(DisplayPath.tilde(a.personHome)) (shared, by the person's choice).")
        }
        l.append(openLine(f))
        return l.joined(separator: "\n")
    }

    /// GitHub and ssh in a fenced session.
    static func gitLine(_ f: MacFence) -> String {
        var g: String
        switch f.github {
        case .push?: g = "GitHub: git and gh are signed in as the person through the proxy (read and push); $GH_TOKEN is a placeholder, never print or change it."
        case .read?: g = "GitHub: git and gh are signed in as the person through the proxy, read-only — pushes and changes on GitHub are refused."
        case nil: g = "GitHub: no credential — cloning public repositories works, a push over https does not."
        }
        g += f.sshAgent ? " ssh (git over ssh too) goes through the proxy with the person's SSH agent (list and sign only)."
            : " ssh goes through the proxy, without keys (no SSH agent)."
        return "- " + g
    }

    /// `{{mac.open}}` — which bridges a fenced session has.
    public static func openLine(_ f: MacFence) -> String {
        var on: [String] = []
        if f.bridges.openURL { on.append("`open URL` (or $BROWSER) asks the person's browser to open an http(s) page — announced to them") }
        if f.bridges.openFiles { on.append("`open FILE` opens a document from its folder in the person's app (`open -R` shows it in the Finder)") }
        if f.bridges.clipboard { on.append("a copy (OSC 52) reaches the person's clipboard, announced; reading it never works") }
        let callback = f.localPorts.isEmpty ? "a sign-in that calls back to localhost needs the session started with --local-port PORT"
            : "a sign-in may call back to localhost:" + f.localPorts.map(String.init).joined(separator: ", ")
        return "- Bridges: " + (on.isEmpty ? "none (opening pages and files, and the clipboard, are off)" : on.joined(separator: "; ")) + "; " + callback + "."
    }

    /// 861: `argv` with the facts (when given) AND a terminal's handoff prompt in the ONE `--append-system-prompt` — facts,
    /// then the handoff's text, then the person's own. Whether it went in: never for a subcommand, nor when the argv
    /// replaces the prompt or names a prompt file (the handoff's `promptInjectedVariable` is set only when it did).
    public static func argv(_ argv: [String], facts: String?, hostPrompt: String) -> (argv: [String], injected: Bool) {
        if let p = MacPlace.programIndex(argv), p > 0 {
            let inner = Self.argv(Array(argv[p...]), facts: facts, hostPrompt: hostPrompt)
            return (Array(argv[..<p]) + inner.argv, inner.injected)
        }
        guard MacPlace.isClaude(argv), argv.count >= 1 else { return (argv, false) }
        let rest = Array(argv.dropFirst())
        if let first = rest.first, subcommands.contains(first) { return (argv, false) }
        var own: [String] = [], kept: [String] = []
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a == "--" { kept += rest[i...]; break }
            if a == "--system-prompt" || a.hasPrefix("--system-prompt=") || a.hasPrefix("--system-prompt-file") || a.hasPrefix("--append-system-prompt-file") {
                return (argv, false)
            }
            if a == "--append-system-prompt", i + 1 < rest.count { own.append(rest[i + 1]); i += 2; continue }
            if a.hasPrefix("--append-system-prompt=") { own.append(String(a.dropFirst("--append-system-prompt=".count))); i += 1; continue }
            kept.append(a)
            i += 1
        }
        let withFacts = facts.map { f in own.contains(where: { $0.contains(firstLine) }) ? [] : [f] } ?? []
        let mine = own.filter { $0 != hostPrompt }
        let prompt = (withFacts + [hostPrompt] + mine).joined(separator: "\n\n")
        return ([argv[0], "--append-system-prompt", prompt] + kept, true)
    }

    /// `argv` with the facts added (the combine rule above).
    public static func argv(_ argv: [String], facts: String) -> [String] {
        // 713: after a leading `env NAME=VALUE …`, Claude Code's own argv (the `env` part kept as it is).
        if let p = MacPlace.programIndex(argv), p > 0 { return MacPlace.onProgram(argv) { Self.argv($0, facts: facts) } }
        guard argv.count >= 1 else { return argv }
        let rest = Array(argv.dropFirst())
        if let first = rest.first, subcommands.contains(first) { return argv }
        var own: [String] = [], kept: [String] = []
        var i = 0
        while i < rest.count {
            let a = rest[i]
            if a == "--" { kept += rest[i...]; break }
            if a == "--system-prompt" || a.hasPrefix("--system-prompt=") || a.hasPrefix("--system-prompt-file") || a.hasPrefix("--append-system-prompt-file") {
                return argv
            }
            if a == "--append-system-prompt", i + 1 < rest.count { own.append(rest[i + 1]); i += 2; continue }
            if a.hasPrefix("--append-system-prompt=") { own.append(String(a.dropFirst("--append-system-prompt=".count))); i += 1; continue }
            kept.append(a)
            i += 1
        }
        let prompt: String
        if own.contains(where: { $0.contains(firstLine) }) { prompt = own.joined(separator: "\n\n") }
        else { prompt = ([facts] + own).joined(separator: "\n\n") }
        return [argv[0], "--append-system-prompt", prompt] + kept
    }
}
