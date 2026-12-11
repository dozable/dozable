import ArgumentParser
import Darwin
import Foundation
import DozableKit
import DozableHost

/// 855: `doz sessions ref PLACE SESSION [--as KIND] [--copy] [--json]` — a session's reference, to hand it to someone else
/// (most often another AI agent). Read-only: answered in-process when no daemon runs, never starting one.
struct SessionsRef: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "ref",
        abstract: "A session's reference, to hand it to another agent or a person: a paragraph an agent can act on, its commands, the watch command, its name or its folder.",
        discussion: """
            doz sessions ref @mac claude prints a paragraph another AI agent can act on: where the session runs and the \
            commands that read its screen, type into it, wait for its turn and watch it. --as commands prints those \
            commands alone, --as attach the watch command, --as name its name (@mac/claude, or SANDBOX/SESSION), --as \
            folder its folder. --copy also copies it: to this Mac's clipboard in this Mac's own terminal; over ssh, or \
            inside a doz session, to your terminal's clipboard (OSC 52 — if your terminal allows it). The text is always \
            printed too. --json gives every kind. A reference never holds the session's command line, its environment, a \
            secret or a dashboard link. In an attached terminal, Ctrl-] y offers the same choices. An ended session can be \
            referred to (its record still names it). A sandbox named ref needs doz sessions ls ref.
            """)
    @OptionGroup var g: GlobalOptions
    @Argument(help: "@mac, or a sandbox.") var name: String
    @Argument(help: "The session.") var session: String
    @Option(name: .customLong("as"), help: "agent (the default), commands, attach, name or folder.") var kind: String = "agent"
    @Flag(name: .long, help: "Copy it too: this Mac's clipboard, or over ssh your terminal's (OSC 52).") var copy = false

    func validate() throws {
        if SessionReference.Kind(rawValue: kind) == nil {
            throw ValidationError("--as \(kind): one of \(SessionReference.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
    }

    /// `--json`: every kind (one missing when it has no text — a folder not known), and what a copy did.
    struct Answer: Codable {
        var place: String
        var session: String
        var references: [String: String]
        var copied: String?
    }

    func run() async throws {
        let input = try await Self.input(place: name, session: session, g)
        let k = SessionReference.Kind(rawValue: kind) ?? .agent
        guard let text = SessionReference.text(k, input) else {
            throw fail(HostError(.notFound, "\(session) \(MacCLI.inPlace(name)) has no folder that is known"), g)
        }
        var outcome: CopyOut.Outcome?
        if copy {
            let term = CopyOut.commandTerminal()
            let route = CopyOut.route(environment: ProcessInfo.processInfo.environment, terminal: term.fd >= 0)
            outcome = CopyOut.copy(text, route: route) { bytes in
                guard term.fd >= 0 else { return false }
                return UnixSocket.writeAll(term.fd, Data(bytes))
            }
            if term.owned { close(term.fd) }
        }
        if g.json {
            var refs: [String: String] = [:]
            for (kind, t) in SessionReference.all(input) { refs[kind.rawValue] = t }
            Out.json(Answer(place: name, session: session, references: refs, copied: outcome.map { $0.done ? $0.words : nil } ?? nil))
        } else {
            Out.stdout(text + "\n")
        }
        if let outcome {
            if !g.json, !g.quiet || !outcome.done { Out.stderr("doz: \(k.label) — \(outcome.words)\n") }
            if !outcome.done { throw ExitCode(DozableExit.failed) }
        }
    }

    /// The reference's input from what the store says of the session (in-process when no daemon runs). A session that is
    /// not there: not found (exit 2). A sandbox's folder is its folder on the Mac.
    static func input(place: String, session: String, _ g: GlobalOptions) async throws -> SessionReference.Input {
        let rows = try decode(try await query(HostRequest(.sessions, name: place), g), [SessionRow].self, g)
        guard let row = rows.first(where: { $0.name == session }) else {
            throw fail(HostError(.notFound, "no session \(session) \(MacCLI.inPlace(place))"), g)
        }
        var folder: String?
        if !MacPlace.isPlace(place) {
            var ls = HostRequest(.ls)
            ls.withSessions = false
            folder = (try? decode(try await query(ls, g), [SandboxInfo].self, g))?.first { $0.name == place }?.folder
        }
        return SessionReference.Input(place: place, row: row, sandboxFolder: folder)
    }
}
