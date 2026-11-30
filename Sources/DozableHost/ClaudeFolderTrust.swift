import Darwin
import Foundation

// 792 (owner, 2026-11-30: "pre-trust"): a No-fence Claude Code agent runs with the person's own ~/.claude.json, where
// Claude asks "Do you trust the files in this folder?" the first time it runs in a folder — and a worker started by an
// agent waits there with nobody to answer. Whoever may start an agent the way it runs may trust its folder (791.03 rule 2's
// ceiling: you, an agent that runs as you, a trusted agent), so before such an agent starts Dozable writes the ONE key
// `projects[<folder>].hasTrustDialogAccepted = true` into that file:
//
//   · read-modify-write of the whole document, every other key kept as it was (its value, its type);
//   · atomic: a new file beside it (`O_CREAT|O_EXCL|O_NOFOLLOW`, the same mode), renamed over the old one — and only when
//     the file is still the one read (its inode, size and time unchanged), else read again (Claude writes it too);
//   · never a link, never a file that is not a regular file of yours, never one that does not read as a JSON object, never
//     created (Claude has not run on this Mac yet: nothing to answer) — each is a skip with its reason, the file untouched;
//   · a test run reaches only `DOZ_TEST_CLAUDE_JSON` (no seam: nothing is looked at).
public enum ClaudeFolderTrust {
    /// The most of ~/.claude.json read (it holds every project's history; a few MB is usual).
    public static let maximumBytes = 64 << 20

    /// The person's Claude Code config file; nil in a guarded run without the seam `DOZ_TEST_CLAUDE_JSON` (absolute).
    public static func configFile(_ env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        if TestSafety.guarded(env) {
            guard let p = env["DOZ_TEST_CLAUDE_JSON"], p.hasPrefix("/") else { return nil }
            return p
        }
        return TestSafety.realHome.path + "/.claude.json"
    }

    public enum Outcome: Equatable, Sendable {
        /// The folder is now trusted (the key written).
        case written
        /// It was trusted already: nothing written.
        case alreadyTrusted
        /// Not written, and why (the file untouched).
        case skipped(String)
    }

    /// Whether `folder` is trusted in `file` (nil: the file cannot be read as Claude's config).
    public static func isTrusted(folder: String, file: String) -> Bool? {
        guard case .success(let r) = read(file), let root = r.root else { return nil }
        return ((root["projects"] as? [String: Any])?[folder] as? [String: Any])?["hasTrustDialogAccepted"] as? Bool == true
    }

    /// Mark `folder` (absolute) trusted in `file`.
    public static func preTrust(folder: String, file: String) -> Outcome {
        guard folder.hasPrefix("/") else { return .skipped("not an absolute folder") }
        for _ in 0..<3 {
            let r: Read
            switch read(file) {
            case .success(let x): r = x
            case .failure(let why): return .skipped(why)
            }
            guard var root = r.root else { return .skipped("\(shown(file)) does not read as a JSON object — not written") }
            var projects: [String: Any]
            switch root["projects"] {
            case nil: projects = [:]
            case let p as [String: Any]: projects = p
            default: return .skipped("\(shown(file)): its projects is not an object — not written")
            }
            var entry: [String: Any]
            switch projects[folder] {
            case nil: entry = [:]
            case let e as [String: Any]: entry = e
            default: return .skipped("\(shown(file)): its entry for the folder is not an object — not written")
            }
            if entry["hasTrustDialogAccepted"] as? Bool == true { return .alreadyTrusted }
            entry["hasTrustDialogAccepted"] = true
            projects[folder] = entry
            root["projects"] = projects
            guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .withoutEscapingSlashes]) else {
                return .skipped("\(shown(file)) could not be written back as JSON — not written")
            }
            switch replace(file, with: data + Data("\n".utf8), ifStill: r.stamp, mode: r.mode) {
            case .done: return .written
            case .changed: continue                       // Claude wrote it meanwhile: read it again
            case .failed(let why): return .skipped(why)
            }
        }
        return .skipped("\(shown(file)) kept changing while it was written — not written")
    }

    // MARK: the file

    struct Stamp: Equatable { var dev: dev_t; var ino: ino_t; var size: off_t; var mtime: timespec
        static func == (a: Stamp, b: Stamp) -> Bool {
            a.dev == b.dev && a.ino == b.ino && a.size == b.size && a.mtime.tv_sec == b.mtime.tv_sec && a.mtime.tv_nsec == b.mtime.tv_nsec
        }
    }
    struct Read { var root: [String: Any]?; var stamp: Stamp; var mode: mode_t }

    static func shown(_ file: String) -> String { DisplayPath.tilde(file) }

    static func stamp(_ st: stat) -> Stamp { Stamp(dev: st.st_dev, ino: st.st_ino, size: st.st_size, mtime: st.st_mtimespec) }

    enum Got { case success(Read), failure(String) }

    static func read(_ file: String) -> Got {
        var lst = stat()
        if lstat(file, &lst) != 0 {
            return .failure(errno == ENOENT ? "Claude Code has not run on this Mac yet (no \(shown(file)))" : "\(shown(file)) cannot be read")
        }
        if (lst.st_mode & S_IFMT) == S_IFLNK { return .failure("\(shown(file)) is a link — not written") }
        guard (lst.st_mode & S_IFMT) == S_IFREG else { return .failure("\(shown(file)) is not a regular file — not written") }
        guard lst.st_uid == getuid() else { return .failure("\(shown(file)) is not yours — not written") }
        let fd = open(file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .failure("\(shown(file)) cannot be opened") }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, stamp(st) == stamp(lst) else { return .failure("\(shown(file)) changed while it was opened") }
        guard st.st_size <= off_t(maximumBytes) else { return .failure("\(shown(file)) is over \(maximumBytes >> 20) MB — not written") }
        var data = Data(capacity: Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 { if errno == EINTR { continue }; return .failure("\(shown(file)) cannot be read") }
            if n == 0 { break }
            data.append(buf, count: n)
            if data.count > maximumBytes { return .failure("\(shown(file)) is over \(maximumBytes >> 20) MB — not written") }
        }
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return .success(Read(root: root, stamp: stamp(st), mode: st.st_mode & 0o7777))
    }

    enum Replaced { case done, changed, failed(String) }

    /// The new bytes in a file of their own beside `file`, then renamed over it — only while `file` is still `was`.
    static func replace(_ file: String, with data: Data, ifStill was: Stamp, mode: mode_t) -> Replaced {
        let dir = (file as NSString).deletingLastPathComponent
        let tmp = dir + "/." + (file as NSString).lastPathComponent + ".doz-\(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode == 0 ? 0o600 : mode)
        guard fd >= 0 else { return .failed("a new copy of \(shown(file)) could not be made beside it — not written") }
        var ok = data.withUnsafeBytes { p -> Bool in
            var off = 0
            while off < p.count {
                let n = write(fd, p.baseAddress! + off, p.count - off)
                if n < 0 { if errno == EINTR { continue }; return false }
                off += n
            }
            return true
        }
        ok = ok && fchmod(fd, mode == 0 ? 0o600 : mode) == 0 && fsync(fd) == 0
        close(fd)
        guard ok else { unlink(tmp); return .failed("the new copy of \(shown(file)) could not be written — not written") }
        var now = stat()
        guard lstat(file, &now) == 0, (now.st_mode & S_IFMT) == S_IFREG, stamp(now) == was else { unlink(tmp); return .changed }
        guard rename(tmp, file) == 0 else { unlink(tmp); return .failed("\(shown(file)) could not be replaced — not written") }
        return .done
    }
}
