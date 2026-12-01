import Darwin
import Foundation
import Security

/// 679 B6: can THIS process read the login keychain? A host started over ssh runs in the ssh session's security
/// session, where the login keychain is locked: every sandbox it serves then shows its Mac account `unreadable` — while
/// `doz doctor`, run from the logged-in session, reads the login fine. Seen on a Mac where `doz image bake claude-code`
/// over ssh left such a host behind. So the host records its own session at start, and says why where it shows.
public enum HostSessionKind {
    /// What a session's attributes say.
    public struct Attributes: Equatable, Sendable {
        /// The session can show a GUI (a console login) — its login keychain is unlocked with it.
        public var hasGraphicAccess: Bool
        /// The session came in over the network (ssh).
        public var isRemote: Bool
        /// `SSH_CONNECTION` is in the environment.
        public var sshEnvironment: Bool

        public init(hasGraphicAccess: Bool, isRemote: Bool, sshEnvironment: Bool) {
            self.hasGraphicAccess = hasGraphicAccess
            self.isRemote = isRemote
            self.sshEnvironment = sshEnvironment
        }
    }

    /// 797 (D-F14): the reason when the session is your live desktop login and only the login keychain is locked.
    public static let keychainLockedReason = "keychain locked"

    /// Why the login keychain is out of reach (nil: it is in reach).
    public static func lockedReason(_ a: Attributes) -> String? {
        if a.isRemote || (a.sshEnvironment && !a.hasGraphicAccess) { return "ssh" }
        if !a.hasGraphicAccess { return "no login session" }
        return nil
    }

    /// This process's session (`SessionGetInfo` of the caller's security session).
    public static func current(environment env: [String: String] = ProcessInfo.processInfo.environment) -> Attributes {
        var sid = SecuritySessionId()
        var bits = SessionAttributeBits()
        let ok = SessionGetInfo(SecuritySessionId(bitPattern: -1), &sid, &bits) == errSessionSuccess
        return Attributes(hasGraphicAccess: ok && bits.contains(.sessionHasGraphicAccess),
                          isRemote: ok && bits.contains(.sessionIsRemote),
                          sshEnvironment: !(env["SSH_CONNECTION"] ?? "").isEmpty)
    }

    /// Why this process cannot read the login keychain (nil: it can). TEST SEAM (guarded runs only):
    /// `DOZ_TEST_KEYCHAIN_LOCKED=1` says `ssh`, whatever the session is.
    /// 792 (AD-F2): the refusal a daemon gives when its OWN session cannot read the login keychain — it names the daemon
    /// (the person's terminal may well be at the Mac) and the way out.
    public static func daemonLockedWords(_ why: String) -> String {
        if why == keychainLockedReason { return "the daemon's " + ClaudeLogin.keychainLockedWords }
        let how = why == "ssh" ? "the daemon was started over ssh" : "the daemon was started outside your login session (\(why))"
        return "\(how), so its login keychain is locked — restart it from the Mac's own session (a terminal on the Mac: \(CommandName.current) daemon restart, or the menu bar's Restart Dozable)"
    }

    public static func lockedReason(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if env["DOZ_TEST_KEYCHAIN_LOCKED"] == "1", TestSafety.guarded(env) { return "ssh" }
        // A guarded run never looks at the real Mac's login, so its session is no reason to warn.
        if TestSafety.guarded(env) { return nil }
        let a = current(environment: env)
        guard let first = lockedReason(a) else { return nil }
        // A test run (DOZ_TEST_REAL_MAC included) never asks launchd or the Keychain: the first look stands.
        if TestSafety.testRun(env) { return first }
        return decide(a, login: LoginGeneration.state(environment: env).0, keychainUnlocked: loginKeychainUnlocked())
    }

    /// 790c (F8): the session's attributes are only a first look — a tool shell (Claude Code's, no tty) in your live
    /// desktop login can carry no graphic-access bit and still read the keychain. So: your live login (790b's decider,
    /// `managername` Aqua plus the user lookup) AND a login keychain that is unlocked is a good session, whatever the
    /// attributes said; otherwise the attributes' reason (pure — `HostSessionKindTests`).
    public static func decide(_ a: Attributes, login: LoginGeneration.State, keychainUnlocked: Bool?) -> String? {
        guard let why = lockedReason(a) else { return nil }
        if login == .live, keychainUnlocked == true { return nil }
        // 797 (D-F14): in your live desktop login the reason is the keychain itself, never "ssh" — the menu bar said
        // "started from ssh" beside `login: live` for a daemon whose login keychain was merely locked.
        if login == .live, keychainUnlocked == false { return keychainLockedReason }
        return why
    }

    /// Whether this process's default (login) keychain is unlocked — asked of the Keychain, never read (nil: not known).
    public static func loginKeychainUnlocked() -> Bool? {
        var kc: SecKeychain?
        guard SecKeychainCopyDefault(&kc) == errSecSuccess, let kc else { return nil }
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(kc, &status) == errSecSuccess else { return nil }
        return status & UInt32(kSecUnlockStateStatus) != 0
    }

    /// What to do about it, said where an account shows (`account ls`, `ls`, doctor).
    public static func hostAdvice(pid: Int32, startedAt: Date, reason: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        f.amSymbol = "am"
        f.pmSymbol = "pm"
        return "the doz daemon (pid \(pid), started \(f.string(from: startedAt))) was started from a session where the login keychain is locked (\(reason)) — "
            + "run doz daemon restart from a logged-in session"
    }

    /// What a command says before it STARTS a host from such a session.
    public static func startWarning(_ reason: String) -> String {
        "doz: starting the doz daemon from a session where the login keychain is locked (\(reason)) — sandboxes it serves cannot "
            + "use this Mac's Claude login (or anything else in the keychain). Start it from a logged-in session instead "
            + "(doz daemon restart there fixes one started here)."
    }
}
