import Foundation

/// An agent program's own background traffic — its error reports and the like, not the task it was given. Pure;
/// `AgentHousekeepingTests`.
///
/// Two things, both for Claude Code only:
/// - `quiet(_:argv:)`: a Claude Code agent Dozable starts fenced on this Mac, or in a proxied sandbox, is started with
///   `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` (its own switch: no telemetry, no error reports, no external plugin
///   fetch, no feature flags) — unless its command asks for Remote Control (`--remote-control`), which that switch turns
///   off in Claude Code, or the variable is set already. 795 (D-F2): and ALWAYS (Remote Control or not) with
///   `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL=1`: the first switch does not cover the official plugin
///   marketplace's automatic registration — Claude Code's env-vars page: "Official plugin marketplace auto-install isn't
///   covered; disable it with `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL`" — which a fresh agent folder (each
///   fenced session's private one) does at its first interactive launch by cloning the marketplace from github.com, and the
///   proxy refused it ("github.com was refused … 3 times in 10 minutes" on every restarted worker). It touches neither
///   Remote Control nor a marketplace the person registered. Both are deliberate entries: the environment allowlist never
///   carries the daemon's own `CLAUDE_CODE_*` (CLAUDE.md), and these are not those — they are Dozable's own values.
/// - `isHousekeeping(host:program:)`: a refused connection to one of the program's own reporting hosts is kept out of a
///   room's feed (the daemon logs one quiet line instead). The list is small and exact — host names, never a wildcard —
///   and a refusal of any other host is never hidden. GitHub is NOT on it: an agent's task may need it.
public enum AgentHousekeeping {
    public static let quietVariable = "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"
    /// 795: Claude Code's documented switch for the official plugin marketplace's automatic registration (and so its clone
    /// from github.com) — not covered by `quietVariable`, and it leaves Remote Control on.
    public static let marketplaceVariable = "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL"
    public static let claudeCode = "claude-code"

    /// Each program's own reporting hosts, exact. Claude Code: its two Datadog error-reporting intakes (the
    /// `error-reports` permission's hosts) and its feature-flag service.
    public static let hosts: [String: Set<String>] = [
        claudeCode: ["http-intake.logs.us5.datadoghq.com", "browser-intake-us5-datadoghq.com", "statsig.anthropic.com"],
    ]

    /// Whether a refused `host` is `program`'s own housekeeping (exact, case and a final dot ignored).
    public static func isHousekeeping(host: String, program: String?) -> Bool {
        guard let program, let set = hosts[program] else { return false }
        var h = host.lowercased()
        if h.hasSuffix(".") { h.removeLast() }
        return set.contains(h)
    }

    /// The program's own word in `argv` (after an `env NAME=VALUE …` prefix).
    static func program(_ argv: [String]) -> String? {
        var i = 0
        if let f = argv.first, (f as NSString).lastPathComponent == "env" {
            i = 1
            while i < argv.count, !argv[i].hasPrefix("-"), argv[i].contains("=") { i += 1 }
        }
        return i < argv.count ? argv[i] : nil
    }

    /// Whether `argv` starts Claude Code.
    public static func isClaude(_ argv: [String]) -> Bool {
        program(argv).map { ($0 as NSString).lastPathComponent == "claude" } ?? false
    }

    /// Whether `argv` asks for Remote Control, which needs Claude Code's nonessential traffic.
    public static func asksRemoteControl(_ argv: [String]) -> Bool {
        argv.contains { $0 == "--remote-control" || $0.hasPrefix("--remote-control=") }
    }

    /// `env` with the quiet switch added for a Claude Code `argv` that does not ask for Remote Control, and the official
    /// marketplace's auto-install switched off for every Claude Code `argv` (a value already there is kept).
    public static func quiet(_ env: [String: String], argv: [String]) -> [String: String] {
        guard isClaude(argv) else { return env }
        var out = env
        if out[marketplaceVariable] == nil { out[marketplaceVariable] = "1" }
        if !asksRemoteControl(argv), out[quietVariable] == nil { out[quietVariable] = "1" }
        return out
    }
}
