import CryptoKit
import Darwin
import Foundation

/// 942 — a session on this Mac whose holder (`deckhold-mac`, the process that owns its terminal and runs its program) is
/// older than the running doz: the holder keeps the build it started with until the session restarts. Pure, no I/O — the
/// decision (`judge`), the words, and the version a holder's own path names (`versionFromHolderPath`).
///
/// "Current" is this daemon's version and the sha256 of the holder a restart would use (`MacDeckhold.locate()`, beside the
/// daemon's own program). The version decides when the record knows it (the owner: "older than the running doz"); the
/// holder's sha only for records written before the version was recorded, and for two builds of one version.

/// What a restart would start a session's holder from now: this daemon's version and the located holder's file's sha256.
public struct MacHolderBuild: Equatable, Sendable {
    public var version: String
    /// nil: no holder beside doz (then nothing is judged).
    public var sha256: String?
    public init(version: String, sha256: String?) { self.version = version; self.sha256 = sha256 }
}

/// What a session's row says of its holder's build (`SessionRow.holder`, `SessionWatchRow.holder`). Absent where it is not
/// judged (an ended or gone session, a record that says nothing, no holder beside doz). Fields are only ever added.
public struct MacHolderRow: Codable, Equatable, Sendable {
    /// The doz version its holder runs, when known (the record's, else the folder its holder runs from).
    public var version: String?
    /// The doz version running now (this daemon's).
    public var current: String
    /// Its holder is older than the running doz: a restart brings it up to date.
    public var behind: Bool
    /// Behind, and of the same version: another build of it (two builds of one version, or a dev build).
    public var sameVersion: Bool?
    /// Its holder runs a NEWER doz than the running one (a daemon of an older build answers): never marked, never restarted
    /// by `--outdated`.
    public var newer: Bool?

    public init(version: String?, current: String, behind: Bool, sameVersion: Bool? = nil, newer: Bool? = nil) {
        self.version = version; self.current = current; self.behind = behind
        self.sameVersion = sameVersion == true ? true : nil
        self.newer = newer == true ? true : nil
    }
}

public enum MacHolderAge {
    /// Is the holder a record describes older than `build`? nil: not judged (no holder beside doz, or a record that says
    /// neither its version nor its holder's sha).
    ///
    /// | current sha | record version          | record sha | result                                   |
    /// |-------------|-------------------------|------------|------------------------------------------|
    /// | nil         | any                     | any        | nil                                      |
    /// | known       | older than the build    | any        | behind, its version                      |
    /// | known       | equal                   | differs    | behind, another build of that version    |
    /// | known       | equal                   | equal/nil  | current                                  |
    /// | known       | newer                   | any        | not behind (`newer`)                     |
    /// | known       | nil / unparseable       | nil        | nil                                      |
    /// | known       | nil / unparseable       | differs    | behind, version unknown                  |
    /// | known       | nil / unparseable       | equal      | current                                  |
    public static func judge(recordVersion: String?, recordSHA: String?, build: MacHolderBuild) -> MacHolderRow? {
        guard let current = build.sha256 else { return nil }
        if let v = recordVersion, let order = SemVer.compare(v, build.version) {
            switch order {
            case .orderedAscending:
                return MacHolderRow(version: v, current: build.version, behind: true)
            case .orderedDescending:
                return MacHolderRow(version: v, current: build.version, behind: false, newer: true)
            case .orderedSame:
                if let s = recordSHA, s != current {
                    return MacHolderRow(version: v, current: build.version, behind: true, sameVersion: true)
                }
                return MacHolderRow(version: v, current: build.version, behind: false)
            }
        }
        guard let s = recordSHA else { return nil }
        return MacHolderRow(version: nil, current: build.version, behind: s != current)
    }

    /// The doz version a holder's executable path names — only a Homebrew keg's
    /// `…/Cellar/{doz,doz-beta,doz-canary}/<version>/libexec/doz/deckhold-mac` (the path stays readable from the process
    /// after Homebrew deleted the folder). nil: any other path, or a folder name that is not a version. Words only — never
    /// the decision.
    public static func versionFromHolderPath(_ path: String) -> String? {
        guard let k = StableExecutable.keg(of: path), k.rest == "libexec/doz/" + MacDeckhold.fileName,
              SemVer.parse(k.version) != nil else { return nil }
        return k.version
    }

    // MARK: words (no internal numbers: a person reads them)

    /// `doz sessions ls @mac`'s STATE words for the row's holder (after the keep words), nil: nothing to say.
    public static func stateWords(_ h: MacHolderRow?) -> String? {
        guard let h else { return nil }
        if h.behind {
            if h.sameVersion == true, let v = h.version { return "on another build of \(v)" }
            return h.version.map { "on an older doz (\($0))" } ?? "on an older doz"
        }
        if h.newer == true { return h.version.map { "on a newer doz (\($0))" } ?? "on a newer doz" }
        return nil
    }

    /// The one stderr line under a listing with any session behind (nil: none behind).
    public static func footer(behind: Int, current: String, command: String = CommandName.current) -> String? {
        guard behind > 0 else { return nil }
        let who = behind == 1 ? "1 session runs" : "\(behind) sessions run"
        return "\(who) an older doz than \(current) — \(command) sessions restart @mac --outdated restarts "
            + (behind == 1 ? "it (it continues its conversation)" : "them (each continues its conversation)")
            + "; one: \(command) sessions restart @mac NAME"
    }

    /// `doz attach`'s note before it takes the terminal (nil: not behind).
    public static func attachNote(session: String, _ h: MacHolderRow?, command: String = CommandName.current) -> String? {
        guard let h, h.behind else { return nil }
        let runs = h.sameVersion == true ? "runs another build of doz \(h.version ?? h.current)"
            : h.version.map { "runs doz \($0)" } ?? "runs an older doz"
        return "\(session) \(runs) — Ctrl-] r (or \(command) sessions restart @mac \(session)) restarts it on \(h.current)"
    }

    /// What the holder a person reads about runs, in a phrase: "doz 0.60.87", "an older doz", "another build of doz 0.60.92".
    public static func runsWords(_ h: MacHolderRow) -> String {
        if h.sameVersion == true { return "another build of doz \(h.version ?? h.current)" }
        return h.version.map { "doz \($0)" } ?? "an older doz"
    }
}

/// 942: this daemon's `MacHolderBuild`, the located holder's sha256 worked out again only when its file changed (its
/// device, inode, size and mtime) — `MacSessions` asks for it at every listing. Thread-safe (a lock).
public final class MacHolderBuildCache: @unchecked Sendable {
    public let version: String
    private let locate: @Sendable () -> URL?
    private let lock = NSLock()
    private var cached: (path: String, stamp: [Int64], sha: String?)?

    public init(version: String, locate: @escaping @Sendable () -> URL? = { MacDeckhold.locate().url }) {
        self.version = version
        self.locate = locate
    }

    /// The build now (`sha256` nil: no holder beside doz).
    public func current() -> MacHolderBuild {
        guard let url = locate() else { return MacHolderBuild(version: version, sha256: nil) }
        var st = stat()
        guard stat(url.path, &st) == 0 else { return MacHolderBuild(version: version, sha256: nil) }
        let stamp: [Int64] = [Int64(st.st_dev), Int64(bitPattern: UInt64(st.st_ino)), Int64(st.st_size),
                              Int64(st.st_mtimespec.tv_sec), Int64(st.st_mtimespec.tv_nsec)]
        if let c = lock.withLock({ cached }), c.path == url.path, c.stamp == stamp { return MacHolderBuild(version: version, sha256: c.sha) }
        let sha = (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
        lock.withLock { cached = (url.path, stamp, sha) }
        return MacHolderBuild(version: version, sha256: sha)
    }
}
