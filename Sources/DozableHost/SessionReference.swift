import Foundation

/// 855: a session's reference — what a person copies to hand a session to someone else, most often another AI agent: a
/// paragraph that agent can act on, the commands alone, the watch command, the session's name, its folder. One pure
/// builder (`SessionReferenceTests`), used by `doz sessions ref` and the attach client's Ctrl-] y (and, later, the
/// dashboard).
///
/// **What it may say.** Its input holds the place, the session's name, its folder, its program's NAME and whether it is
/// fenced — and nothing else: there is no field for the session's argv, its environment, a launch secret, a token or a
/// dashboard link, so none can reach a copied text (`make test-cli-host` CR6 proves it end to end).
public enum SessionReference {
    /// The five kinds, in the order they are offered.
    public enum Kind: String, CaseIterable, Codable, Sendable {
        /// One paragraph another AI agent can act on (the default).
        case agent
        /// The four commands alone: read the screen, type into it, wait for its turn, watch it.
        case commands
        /// The watch command (read-only first; Ctrl-] c takes control).
        case attach
        /// `@mac/claude`, or `react19/claude` for a sandbox's.
        case name
        /// The folder it runs in, absolute.
        case folder

        /// The words a person chooses it by (the Ctrl-] panel, the toast).
        public var label: String {
            switch self {
            case .agent: "for an agent"
            case .commands: "its commands"
            case .attach: "the watch command"
            case .name: "its name"
            case .folder: "its folder"
            }
        }
    }

    /// Everything a reference is made of. Nothing else of a session is ever given to the builder.
    public struct Input: Equatable, Sendable {
        /// `@mac`, or the sandbox's name.
        public var place: String
        public var session: String
        /// The folder it runs in on this Mac, absolute (a sandbox's: its folder on the Mac, `/workspace` inside it).
        public var folder: String?
        /// Its program's name ("Claude Code", "bash") — never its command line.
        public var program: String?
        /// A session on this Mac: whether it runs fenced (nil: a sandbox's, or not known).
        public var fenced: Bool?

        public init(place: String, session: String, folder: String? = nil, program: String? = nil, fenced: Bool? = nil) {
            self.place = place; self.session = session; self.folder = folder; self.program = program; self.fenced = fenced
        }

        /// From a session's row: the live folder when it moved (`cwd`), else the one it started in; the program's name from
        /// its argv (only the name is kept). `sandboxFolder`: a sandbox's folder on the Mac (its rows name none).
        public init(place: String, row: SessionRow, sandboxFolder: String? = nil) {
            let argv = row.argv ?? row.command.split(separator: " ").map(String.init)
            self.init(place: place, session: row.name,
                      folder: MacPlace.isPlace(place) ? (row.cwd ?? row.folder) : sandboxFolder,
                      program: NotRunning.programName(argv),
                      fenced: MacPlace.isPlace(place) ? (row.fenced == true) : nil)
        }
    }

    /// A word for a command line: as it is when it is plain, else single-quoted.
    static func word(_ s: String) -> String {
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "-_./=:@%+,".unicodeScalars.contains($0) }) {
            return s
        }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The four commands, one per line.
    public static func commands(_ i: Input, command: String = CommandName.current) -> [String] {
        let at = word(i.place) + " " + word(i.session)
        return ["\(command) sessions screen \(at)",
                "\(command) sessions send \(at) --text \"…\" --enter",
                "\(command) sessions wait \(at) --until idle",
                "\(command) attach \(at) --watch"]
    }

    /// The text of one kind. nil: there is none (`folder` for a session whose folder is not known).
    public static func text(_ kind: Kind, _ i: Input, command: String = CommandName.current) -> String? {
        let at = word(i.place) + " " + word(i.session)
        switch kind {
        case .name:
            return i.place + "/" + i.session
        case .folder:
            return i.folder
        case .attach:
            return "\(command) attach \(at) --watch"
        case .commands:
            return commands(i, command: command).joined(separator: "\n")
        case .agent:
            let c = commands(i, command: command)
            var where_: String
            if MacPlace.isPlace(i.place) {
                where_ = "runs on this Mac" + (i.fenced == true ? ", fenced" : i.fenced == false ? ", with no fence" : "")
                if let f = i.folder { where_ += ", in \(f)" }
            } else {
                where_ = "runs in the sandbox \(i.place)" + (i.folder.map { " (its folder on the Mac: \($0); /workspace inside it)" } ?? "")
            }
            let what = i.program.map { " (\($0))" } ?? ""
            return "A doz session `\(i.session)`\(what) \(where_). Read its screen: `\(c[0])`. Type into it: `\(c[1])`. "
                + "Wait for its turn: `\(c[2])`. Watch it: `\(c[3])`. More: `\(command) skill show doz`."
        }
    }

    /// Every kind that has a text, in order.
    public static func all(_ i: Input, command: String = CommandName.current) -> [(kind: Kind, text: String)] {
        Kind.allCases.compactMap { k in text(k, i, command: command).map { (k, $0) } }
    }
}
