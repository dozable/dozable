import Darwin
import DozableKit
import Foundation

/// 928: a FENCED agy's own home — `<session>/agy-home`, its `HOME`. Found on this Mac (agy 1.6.5; the workspace's
/// `changes/928-*/928.05-*`): agy keeps everything under `$HOME/.gemini/antigravity-cli` (there is no variable for that
/// folder — `ANTIGRAVITY_GEMINI_DIR`, `GEMINI_HOME` and `ANTIGRAVITY_APP_DATA_DIR` are not it), reads its
/// `installation_id` there at start and exits when it cannot ("CLI failed to start"), and WRITES its logs, crash reports,
/// conversations, summaries, presence locks and its server's records there. The person's `~/.gemini` stays closed to a
/// fence (a secret place): what a fenced agy writes is never loaded by the person's own agy, and its `bin/` is never
/// written. So a fenced agy gets a home of its own, made and re-seeded by the daemon at every open (`MacFenceHostFS` only):
///
/// - `.gemini/antigravity-cli/` holds COPIES of the person's `seeds` (each a regular file of theirs, no link, at most
///   `maximumSeedBytes`; a missing one is skipped) — their settings, keys, installation id and finished onboarding, so it
///   starts as theirs and asks nothing — written over at every open (their file wins; the person's own is only read, never
///   written); the rest is agy's own state and is KEPT across restarts (its `-c` continues its conversation there);
/// - with `--keychain`, `Library/Keychains` is a link to the person's `~/Library/Keychains`: agy signs in through
///   `/usr/bin/security`, which finds the login keychain under `$HOME` — without the link the sign-in is not found. The
///   profile reads the Keychain only under `--keychain` (Seatbelt judges the link's target), so without it the link is
///   not made, and one left from an earlier open is removed (as a link, never followed).
///
/// What else a fenced agy needs is not a file, and the fence does not give it by default (`refusal`, `notes`): its language
/// server listens on a free port of this Mac's loopback and agy connects to it (`--any-local-port`), its sign-in is in the
/// Keychain (`--keychain`), and it talks to Google's hosts (`hosts`, by the session's permissions).
public enum MacAgyHome {
    /// The folder's name in the session folder.
    public static let folderName = "agy-home"
    /// agy's own folder inside a home.
    public static let appFolder = ".gemini/antigravity-cli"
    /// What of the person's `~/.gemini/antigravity-cli` is copied in at every open.
    public static let seeds = ["installation_id", "settings.json", "keybindings.json", "cache/onboarding.json", "cache/nux_state.json"]
    public static let maximumSeedBytes = 256 << 10
    /// Google's hosts a fenced agy calls (seen on agy 1.6.5 through the fence's proxy): its model and account
    /// (`daily-cloudcode-pa`, `aicode`, `www.googleapis.com`), the sign-in's renewal (`oauth2`), its Remote Control
    /// (`jetski-webchannel`) and its usage reports (`play`).
    public static let hosts = ["daily-cloudcode-pa.googleapis.com", "aicode.googleapis.com", "www.googleapis.com", "oauth2.googleapis.com",
                               "jetski-webchannel.googleapis.com", "play.googleapis.com"]

    /// Whether `argv` runs agy (its adapter: `agy`, also after `env NAME=VALUE …`).
    public static func applies(argv: [String]) -> Bool { VendorAgents.adapter(argv: argv) is AntigravityAgent }

    public static func home(sessionFolder: String) -> String { sessionFolder + "/" + folderName }

    /// Why a fenced agy cannot start (nil: it can): its language server needs a port of this Mac's loopback to listen on
    /// and connect to, which only `--any-local-port` gives a fence (pure).
    public static func refusal(anyLocalPort: Bool) -> String? {
        guard !anyLocalPort else { return nil }
        return "a fenced agy needs --any-local-port: its language server listens on a free port of this Mac's loopback and agy connects to it, "
            + "which a fence allows only with --any-local-port (other programs' local services become reachable to it; Dozable's own stay closed) — "
            + "\(CommandName.current) hold agy --fenced --any-local-port --keychain, or \(CommandName.current) hold agy (No fence)"
    }

    /// What the start says about a fenced agy (pure): its sign-in without `--keychain`, and Google's hosts its permissions
    /// refuse (`allowed`: the session's policy for a host on 443).
    public static func notes(session: String, keychain: Bool, allowed: (String) -> Bool) -> [String] {
        var out: [String] = []
        if !keychain {
            out.append("agy is not signed in inside the fence: its sign-in is in your Keychain, which the fence closes — --keychain opens it (the whole Keychain)")
        }
        let refused = hosts.filter { !allowed($0) }
        if !refused.isEmpty {
            out.append("its permissions refuse Google's hosts agy talks to (\(refused.joined(separator: ", "))) — "
                       + "\(CommandName.current) net allow @mac --session \(session) " + refused.map { "site:" + $0 }.joined(separator: " "))
        }
        return out
    }

    /// Make and re-seed the home (`home` resolved, inside the session folder) from `personHome` (the person's home,
    /// resolved). Returns notes (a seed not copied, and why).
    @discardableResult
    public static func prepare(home: String, personHome: String, keychain: Bool) throws -> [String] {
        var notes: [String] = []
        let app = home + "/" + appFolder
        try MacFenceHostFS.ensureDirectory(home)
        chmod(home, 0o700)
        for d in [home + "/.gemini", app, app + "/cache"] {
            if let k = MacFenceHostFS.kind(d), k != S_IFDIR { try MacFenceHostFS.remove(d) }
            try MacFenceHostFS.ensureDirectory(d)
        }
        for seed in seeds {
            let source = personHome + "/" + appFolder + "/" + seed
            let at = app + "/" + seed
            let dir = (at as NSString).deletingLastPathComponent, name = (at as NSString).lastPathComponent
            guard MacFencePaths.lstatKind(source) != nil else { continue }
            let data: Data
            do { data = try MacFenceHostFS.readRegular(source, maximum: maximumSeedBytes) } catch let r as MacFenceHostFS.Refusal {
                notes.append("agy's \(seed) not copied in: \(r.why)")
                continue
            }
            // What the program put there instead (a link, a folder) goes, as itself — never followed.
            if let k = MacFenceHostFS.kind(at), k != S_IFREG { try MacFenceHostFS.remove(at) }
            try MacFenceHostFS.writeAtomically(data, dir: dir, name: name, mode: 0o600)
        }
        // The Keychain's link, only with --keychain.
        let library = home + "/Library", link = library + "/Keychains"
        if let k = MacFenceHostFS.kind(library), k != S_IFDIR { try MacFenceHostFS.remove(library) }
        if MacFenceHostFS.kind(link) != nil { try MacFenceHostFS.remove(link) }
        if keychain {
            try MacFenceHostFS.ensureDirectory(library)
            let dfd = try MacFenceHostFS.openDirectory(library)
            defer { close(dfd) }
            if symlinkat(personHome + "/Library/Keychains", dfd, "Keychains") != 0 {
                notes.append("agy's way to your Keychain could not be made (\(String(cString: strerror(errno)))) — it will ask you to sign in")
            }
        }
        return notes
    }
}
