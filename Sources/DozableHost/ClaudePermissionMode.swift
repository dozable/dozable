import Darwin
import Foundation

/// 790c (F6) — whether a Claude Code agent on this Mac runs with its permissions bypassed, and what says so. Its argv is
/// not the whole truth: Claude's own settings (`permissions.defaultMode`, user → project → local, the nearer winning) can
/// set `bypassPermissions` for every session, and its footer then says "bypass permissions on" (seen on the owner's Mac:
/// every held Claude, whatever its argv). Any ONE of three says bypass:
///   (a) its command (`--dangerously-skip-permissions`, `--permission-mode bypassPermissions`) — an explicit
///       `--permission-mode` of another mode decides against (b);
///   (b) its effective settings: `<claude config>/settings.json`, `<folder>/.claude/settings.json`,
///       `<folder>/.claude/settings.local.json` — READ ONLY, regular files of at most 1 MiB, never a link, never written;
///   (c) its screen's footer (`ClaudeScreenSignals.Read.bypassOn`), recorded once seen (`MacSessionRecord.bypassFrom`).
/// A guarded run reads no real settings: its user folder is the seam `DOZ_TEST_CLAUDE_CONFIG` (else the parent of
/// `DOZ_TEST_CLAUDE_PROJECTS`), or none.
public enum ClaudePermissionMode {
    public struct Effective: Equatable, Sendable {
        /// The permission mode in effect (nil: Claude's default).
        public var mode: String?
        public var bypass: Bool
        /// What decided bypass: `command`, `settings`, `screen` (nil: not bypassed).
        public var from: String?
        public init(mode: String?, bypass: Bool, from: String?) { self.mode = mode; self.bypass = bypass; self.from = from }

        /// "bypass: from its settings".
        public var words: String? { from.map { "bypass: from its " + ($0 == "command" ? "command" : $0) } }
    }

    /// Claude's user settings folder for `env` (nil: none may be read).
    public static func configDir(_ env: [String: String]) -> String? {
        if TestSafety.guarded(env) {
            if let c = env["DOZ_TEST_CLAUDE_CONFIG"], c.hasPrefix("/") { return c }
            if let p = env["DOZ_TEST_CLAUDE_PROJECTS"], p.hasPrefix("/") { return (p as NSString).deletingLastPathComponent }
            return nil
        }
        if let c = env["CLAUDE_CONFIG_DIR"], c.hasPrefix("/") { return c }
        return (env["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()) + "/.claude"
    }

    /// The `permissions.defaultMode` of one settings file (nil: none, unreadable, or not one).
    static func defaultMode(_ path: String) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= 1 << 20 else { return nil }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let d = try? h.readToEnd(), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let p = o["permissions"] as? [String: Any], let m = p["defaultMode"] as? String, !m.isEmpty else { return nil }
        return m
    }

    /// The settings' mode, nearer winning: local, project, user.
    public static func settingsMode(workdir: String, configDir: String?) -> String? {
        let files = [workdir + "/.claude/settings.local.json", workdir + "/.claude/settings.json"] + (configDir.map { [$0 + "/settings.json"] } ?? [])
        for f in files { if let m = defaultMode(f) { return m } }
        return nil
    }

    /// The command's own mode (nil: it names none).
    public static func commandMode(_ argv: [String]) -> String? {
        if MacPlace.bypassesPermissions(argv) { return "bypassPermissions" }
        return StartConsent.normalise(argv: argv, workdir: "/", fenced: false).permissionMode
    }

    /// The effective mode of a Claude agent run as `argv` in `workdir` (not Claude: its command alone decides).
    public static func effective(argv: [String], workdir: String, environment env: [String: String], screenBypass: Bool = false) -> Effective {
        let own = commandMode(argv)
        if own == "bypassPermissions" { return Effective(mode: own, bypass: true, from: "command") }
        if let own { return Effective(mode: own, bypass: false, from: nil) }
        guard MacPlace.isClaude(argv) else { return Effective(mode: nil, bypass: false, from: nil) }
        let set = settingsMode(workdir: workdir, configDir: configDir(env))
        if set == "bypassPermissions" { return Effective(mode: set, bypass: true, from: "settings") }
        if screenBypass { return Effective(mode: "bypassPermissions", bypass: true, from: "screen") }
        return Effective(mode: set, bypass: false, from: nil)
    }
}
