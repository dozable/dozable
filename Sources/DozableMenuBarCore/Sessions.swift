import Foundation

/// 879: one session, by where it runs and its name — what `doz attach PLACE SESSION` takes.
public struct SessionRef: Equatable, Sendable, Encodable {
    /// `@mac` or a sandbox's name.
    public var place: String
    public var name: String
    public init(place: String, name: String) { self.place = place; self.name = name }

    /// A place and a session name the store allows (`@mac` or a sandbox's name, starting with a letter or digit; a session
    /// 1–64 of `[A-Za-z0-9._-]`) — the only ones the menu puts in a command (after `--`: never read as an option).
    public static func isValid(place: String, name: String) -> Bool {
        (place == "@mac" || (validName(place) && place.first.map { $0.isLetter || $0.isNumber } == true)) && validName(name)
    }

    static func validName(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9._-]{1,64}$"#, options: .regularExpression) != nil }
}

/// 879: one session as the menu shows it — `doz attach --json`'s row (the session picker's, in its order: waiting on you
/// first, longest wait at the top, then your turn, then the rest).
public struct SessionEntry: Equatable, Sendable {
    public var ref: SessionRef
    /// The daemon's attention value (`waiting`, `your-turn`, `working`, `idle`); nil: none reported.
    public var state: String?
    /// The picker's words for it ("waiting on you · permission", "your turn", "working", …).
    public var words: String
    public init(ref: SessionRef, state: String? = nil, words: String) { self.ref = ref; self.state = state; self.words = words }
}

/// What `doz attach --json` (no name) says, as the menu reads it: every field optional, unknown ones ignored, a row
/// whose place or name is not one the store allows left out. nil: not a listing.
public struct DozSessionListing: Decodable, Sendable {
    public var sessions: [Row]?

    public struct Row: Decodable, Sendable {
        public var place: String?
        public var session: String?
        public var state: String?
        public var words: String?
    }

    public static func decode(_ data: Data) -> [SessionEntry]? {
        guard let l = try? JSONDecoder().decode(DozSessionListing.self, from: data), let rows = l.sessions else { return nil }
        return rows.compactMap { r in
            guard let p = r.place, let n = r.session, SessionRef.isValid(place: p, name: n) else { return nil }
            let words = (r.words ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return SessionEntry(ref: SessionRef(place: p, name: n), state: r.state, words: String(words.prefix(60)))
        }
    }
}

/// 879: a terminal running doz — Open in Terminal (`doz attach PLACE SESSION`) and Sessions… (`doz attach`, the picker).
/// A `.command` script, opened by the app that opens `.command` files (Terminal unless the person chose another): it
/// removes itself first, sets the dev flavour's variables (`MenuBarFlavour.childEnvironment` — doz-dev's settings and store,
/// never the release app's), then execs doz by the ABSOLUTE path the menu runs. Every word is single-quoted.
public enum TerminalLaunch {
    /// `s` single-quoted for sh (a `'` inside becomes `'\''`).
    public static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

    /// The words after doz: `attach -- PLACE SESSION`, or `attach` alone (the picker). `--`: a name is never an option.
    public static func attachArguments(_ ref: SessionRef?) -> [String] {
        guard let ref else { return ["attach"] }
        return ["attach", "--", ref.place, ref.name]
    }

    /// The script's text (nil: doz is not an absolute path, or a variable's name is not a plain one).
    public static func script(doz: String, arguments: [String], environment: [String: String] = [:]) -> String? {
        guard doz.hasPrefix("/") else { return nil }
        var lines = ["#!/bin/sh", "# Dozable: opened from the menu bar (this file removes itself).", #"rm -f -- "$0""#]
        for (k, v) in environment.sorted(by: { $0.key < $1.key }) {
            guard k.range(of: #"^[A-Z_][A-Z0-9_]*$"#, options: .regularExpression) != nil else { return nil }
            lines.append("export \(k)=\(shellQuote(v))")
        }
        lines.append("exec " + ([doz] + arguments).map(shellQuote).joined(separator: " "))
        return lines.joined(separator: "\n") + "\n"
    }

    /// Write `script` into `directory` as a new `dozable-attach-<id>.command`, readable and runnable by its owner only.
    public static func write(_ script: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("dozable-attach-\(UUID().uuidString.lowercased()).command")
        guard FileManager.default.createFile(atPath: url.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }
}
