import Darwin
import Foundation

/// 791m — the conversations Claude Code keeps for a folder, read for re-discovery (`doz sessions find-conversation`) and for
/// a second holder (M6). Claude Code's files are its own, internal and changing: everything here is READ-ONLY and defensive —
/// a file is opened with no link anywhere in its path (`MacFenceHostFS`), only a regular file of this user's is read, at most
/// its first and last 64 KiB, at most `maximumFiles` files a folder, each line parsed alone (a line that is not JSON, or not
/// the shape expected, is skipped, never an error). Nothing here writes or removes anything of Claude's.
///
/// The shapes read: `<projects>/<the folder's name>/<id>.jsonl` (one JSON object a line: `type` `user` | `assistant` with a
/// `message.content` string or list of `{type: text, text}`; `cwd`; a `custom-title` line's `customTitle` — the name `/rename`
/// gives), and `<sessions>/<pid>.json` (`sessionId`: which process holds which conversation).
public enum ClaudeConversations {
    /// One conversation that could be the agent's.
    public struct Candidate: Codable, Equatable, Sendable {
        public var id: String
        /// The folder it belongs to: the transcript's own `cwd` when it says one, else the folder asked about.
        public var folder: String
        public var modifiedAt: Date
        public var bytes: Int
        /// Its name as Claude shows it (the newest `/rename`), when it has one.
        public var name: String?
        /// The first thing said in it (a person's message), and the last (either side), one line each, at most 160 characters.
        public var firstLine: String?
        public var lastLine: String?
        /// A live process holds it now (its pid) — resuming it would make two Claudes write one conversation.
        public var heldBy: Int?
        /// It is the conversation the agent's record names.
        public var current: Bool?
        public init(id: String, folder: String, modifiedAt: Date, bytes: Int) {
            self.id = id; self.folder = folder; self.modifiedAt = modifiedAt; self.bytes = bytes
        }
    }

    /// `session-find-conversation`'s answer.
    public struct Listing: Codable, Equatable, Sendable {
        public var session: String?
        /// The folders looked in (as asked; each one's conversations are under Claude's name for it).
        public var folders: [String]
        /// Newest first.
        public var candidates: [Candidate]
        /// How one is resumed (`doz sessions restart @mac S --conversation ID`), when there is a session.
        public var resume: String?
        public var notice: String?
        public init(session: String?, folders: [String], candidates: [Candidate], resume: String? = nil, notice: String? = nil) {
            self.session = session; self.folders = folders; self.candidates = candidates; self.resume = resume; self.notice = notice
        }
    }

    public static let headBytes = 64 << 10
    public static let tailBytes = 64 << 10
    public static let maximumFiles = 200
    public static let lineCharacters = 160

    // MARK: reading

    /// The first and last bytes of a regular file of this user's (no link anywhere in its path), its size and its time.
    static func headTail(_ path: String) -> (head: Data, tail: Data, size: Int, modified: Date)? {
        guard let fd = try? MacFenceHostFS.open(path, O_RDONLY | O_NONBLOCK) else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else { return nil }
        let size = Int(st.st_size)
        func readAt(_ offset: Int, _ count: Int) -> Data {
            var d = Data(count: count)
            var got = 0
            while got < count {
                let n = d.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + got, count - got, off_t(offset + got)) }
                if n <= 0 { if n < 0, errno == EINTR { continue }; break }
                got += n
            }
            return d.prefix(got)
        }
        let head = readAt(0, min(size, headBytes))
        let tail = size > headBytes ? readAt(max(headBytes, size - tailBytes), min(tailBytes, size - headBytes)) : Data()
        let m = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        return (head, tail, size, m)
    }

    /// What a transcript's first and last bytes say (pure — `ClaudeConversationsTests`): its first person's message, its last
    /// message, its newest name and its folder. A cut line at either edge is skipped.
    public static func summary(head: Data, tail: Data) -> (first: String?, last: String?, name: String?, cwd: String?) {
        let headLines = lines(head, dropLast: !tail.isEmpty)
        let tailLines = tail.isEmpty ? [] : lines(tail, dropFirst: true)
        var first: String?, cwd: String?, name: String?, last: String?
        for o in headLines {
            if cwd == nil, let c = o["cwd"] as? String, c.hasPrefix("/") { cwd = c }
            if first == nil, (o["type"] as? String) == "user", o["isMeta"] as? Bool != true, let t = text(o) { first = t }
            if cwd != nil, first != nil { break }
        }
        for o in (headLines + tailLines).reversed() {
            if name == nil, (o["type"] as? String) == "custom-title", let n = o["customTitle"] as? String, !n.isEmpty { name = oneLine(n) }
            if last == nil, ["user", "assistant"].contains(o["type"] as? String ?? ""), o["isMeta"] as? Bool != true, let t = text(o) { last = t }
            if name != nil, last != nil { break }
        }
        return (first, last, name, cwd)
    }

    static func lines(_ d: Data, dropFirst: Bool = false, dropLast: Bool = false) -> [[String: Any]] {
        var parts = d.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        if dropFirst, !parts.isEmpty { parts.removeFirst() }
        if dropLast, !parts.isEmpty, d.last != UInt8(ascii: "\n") { parts.removeLast() }
        return parts.compactMap { p in
            guard !p.isEmpty, p.count <= headBytes else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(p))) as? [String: Any]
        }
    }

    /// A message's text, one line: a string content, or its first text part. Markup Claude Code adds of its own (a line
    /// starting `<`: a command's name or output, a reminder) is not what anyone said.
    static func text(_ o: [String: Any]) -> String? {
        guard let m = o["message"] as? [String: Any] else { return nil }
        var t: String?
        if let s = m["content"] as? String { t = s }
        else if let parts = m["content"] as? [[String: Any]] {
            t = parts.first { ($0["type"] as? String) == "text" && ($0["text"] as? String)?.isEmpty == false }?["text"] as? String
        }
        guard let s = t?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !s.hasPrefix("<") else { return nil }
        return oneLine(s)
    }

    static func oneLine(_ s: String) -> String {
        let flat = s.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        let clean = String(flat.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7f }.map(Character.init))
        return clean.count > lineCharacters ? String(clean.prefix(lineCharacters - 1)) + "…" : clean
    }

    /// The conversations of `folders` (each as given and resolved), newest first, at most `limit`.
    public static func list(folders: [String], projects: String, holders: [String: [Int]] = [:], current: String? = nil,
                            limit: Int = 20) -> [Candidate] {
        var seen = Set<String>()
        var out: [Candidate] = []
        var dirs: [(folder: String, path: String)] = []
        for f in folders {
            for n in MacPlace.folderForms(f) where seen.insert(MacPlace.claudeProjectFolderName(n)).inserted {
                dirs.append((f, projects + "/" + MacPlace.claudeProjectFolderName(n)))
            }
        }
        let root = MacFencePaths.resolve(projects) ?? projects
        for d in dirs {
            let path = root + "/" + (d.path as NSString).lastPathComponent
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { continue }
            for file in names.filter({ $0.hasSuffix(".jsonl") }).sorted().prefix(maximumFiles) {
                guard let id = MacPlace.claudeSessionID(String(file.dropLast(".jsonl".count))),
                      let ht = headTail(path + "/" + file) else { continue }
                let s = summary(head: ht.head, tail: ht.tail)
                var c = Candidate(id: id, folder: s.cwd ?? d.folder, modifiedAt: ht.modified, bytes: ht.size)
                c.name = s.name; c.firstLine = s.first; c.lastLine = s.last
                c.heldBy = holders[id]?.first
                c.current = current == id ? true : nil
                out.append(c)
            }
        }
        return Array(out.sorted { $0.modifiedAt > $1.modifiedAt }.prefix(max(1, limit)))
    }

    /// Which live process holds which conversation (`<sessions>/<pid>.json` whose process is alive): id → pids.
    public static func holders(sessions: String, alive: (Int) -> Bool = { kill(pid_t($0), 0) == 0 || errno == EPERM }) -> [String: [Int]] {
        let dir = MacFencePaths.resolve(sessions) ?? sessions
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [:] }
        var out: [String: [Int]] = [:]
        for n in names.filter({ $0.hasSuffix(".json") }).prefix(maximumFiles) {
            guard let pid = Int(n.dropLast(".json".count)), pid > 1, alive(pid),
                  let id = MacPlace.claudeHeldSessionID(sessions: dir, pid: pid) else { continue }
            out[id, default: []].append(pid)
        }
        return out
    }

    /// The display name Claude shows for conversation `id` (its newest `/rename`) — nil: none, or not readable.
    public static func displayName(id: String, workdir: String, projects: String) -> String? {
        list(folders: [workdir], projects: projects, limit: maximumFiles).first { $0.id == id }?.name
    }
}
