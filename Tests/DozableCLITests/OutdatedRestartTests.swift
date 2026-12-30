import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 942: `doz sessions restart @mac --outdated` — the judge of one look (Claude Code by its screen, an OSC 7501 program by
/// what it reports, a program that reports nothing never), the two looks, the answer's keys and the command's arguments.
final class OutdatedRestartTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/claude-screens")
    func screen(_ name: String) throws -> String {
        try String(contentsOf: Self.fixtures.appendingPathComponent(name + ".txt"), encoding: .utf8)
    }
    func judge(_ argv: [String], _ look: OutdatedRestart.Look, isSelf: Bool = false) -> OutdatedRestart.Verdict {
        OutdatedRestart.judge(session: "s", argv: argv, look: look, isSelf: isSelf, command: "doz")
    }
    func reason(_ v: OutdatedRestart.Verdict) -> String? { if case .skip(let r, _) = v { return r }; return nil }

    /// Claude Code: restarted only when its screen is idle; every other screen is a skip that says why.
    func testClaudeCodeByItsScreen() throws {
        let claude = ["claude", "--remote-control"]
        XCTAssertEqual(judge(claude, .init(text: try screen("done-idle"))), .restart)
        XCTAssertEqual(judge(claude, .init(text: try screen("idle-placeholder"))), .restart, "Claude's own placeholder is idle")
        XCTAssertEqual(judge(claude, .init(text: try screen("working"))), .skip(reason: "working", why: "it is working"))
        XCTAssertEqual(judge(claude, .init(text: try screen("unsent-input"))),
                       .skip(reason: "unsent", why: "its prompt holds text you have not sent"))
        XCTAssertEqual(reason(judge(claude, .init(text: try screen("trust")))), "question")
        XCTAssertEqual(reason(judge(claude, .init(text: try screen("bypass-question")))), "question")
        XCTAssertEqual(reason(judge(claude, .init(text: try screen("security-notes")))), "question")
        XCTAssertEqual(judge(claude, .init(text: "fake-claude --resume x\n")),
                       .skip(reason: "unreadable", why: "its screen can't be read as idle"))
        XCTAssertEqual(reason(judge(claude, .init(text: nil))), "unreadable", "no screen: never restarted")
        // Its OSC 7501 report does not decide for Claude Code: its screen does.
        XCTAssertEqual(reason(judge(claude, .init(text: try screen("working"), state: .idle))), "working")
        XCTAssertEqual(judge(["env", "FOO=1", "claude"], .init(text: try screen("done-idle"))), .restart, "through a leading env")
    }

    /// A program that reports its state (OSC 7501): idle or done with nothing unsent.
    func testAProgramThatReportsItsState() {
        let agy = ["agy"]
        let quiet = "ATT-READY\nSTEP 1\n\n"
        XCTAssertEqual(judge(agy, .init(text: quiet, cursorY: 2, state: .idle)), .restart)
        XCTAssertEqual(judge(agy, .init(text: quiet, cursorY: 2, state: .done)), .restart)
        XCTAssertEqual(judge(agy, .init(text: quiet, cursorY: 2, state: .working)), .skip(reason: "working", why: "it is working"))
        XCTAssertEqual(judge(agy, .init(text: quiet, cursorY: 2, state: .blocked, kind: "permission")),
                       .skip(reason: "waiting", why: "it waits for you (blocked: permission)"))
        XCTAssertEqual(judge(agy, .init(text: quiet, cursorY: 2, state: .error)),
                       .skip(reason: "error", why: "it stopped with an error — look at it first"))
        XCTAssertEqual(reason(judge(agy, .init(text: "> half a sentence\n", cursorY: 0, state: .idle))), "unsent", "text on the cursor's row")
        XCTAssertEqual(reason(judge(agy, .init(text: quiet, cursorY: nil, state: .idle))), "unsent", "no cursor row: never a guess")
        // A screen's text has no trailing blank rows: the cursor below them is on a blank row.
        XCTAssertEqual(judge(agy, .init(text: "OSC-READY\nSTEP 1", cursorY: 2, state: .idle)), .restart)
        XCTAssertEqual(reason(judge(agy, .init(text: "OSC-READY\n> typed", cursorY: 1, state: .idle))), "unsent")
        XCTAssertEqual(reason(judge(agy, .init(text: nil, state: .idle))), "unreadable")
    }

    /// A program that reports nothing (a shell, an editor) is never restarted — doz can't tell busy or unsent.
    func testAProgramThatReportsNothing() {
        let v = judge(["/bin/zsh", "-l"], .init(text: "% \n", cursorY: 0))
        XCTAssertEqual(reason(v), "unknown-state")
        if case .skip(_, let why) = v {
            XCTAssertEqual(why, "it reports no state, so doz can't tell whether it is busy or holds unsent text — restart it yourself: doz sessions restart @mac s (or Ctrl-] r there)")
        }
    }

    func testTheSessionThatAskedIsNeverRestarted() throws {
        XCTAssertEqual(judge(["claude"], .init(text: try screen("done-idle")), isSelf: true),
                       .skip(reason: "self", why: "it is the session that asked"))
    }

    func testTwoLooks() {
        let skip = OutdatedRestart.Verdict.skip(reason: "working", why: "it is working")
        XCTAssertEqual(OutdatedRestart.both(.restart, .restart), .restart)
        XCTAssertEqual(OutdatedRestart.both(.restart, skip), skip, "busy at the second look: skipped")
        XCTAssertEqual(OutdatedRestart.both(skip, .restart), skip)
    }

    /// The answer's keys, as `--json` gives them.
    func testTheAnswersKeys() throws {
        let a = SessionsRestartedOutdated(dryRun: false, current: "0.60.93", restart: ["a"],
                                          restarted: [.init(session: "a", from: "0.60.92", resumed: true)],
                                          skipped: [.init(session: "b", from: "0.60.92", reason: "working", why: "it is working")],
                                          failed: [.init(session: "c", error: "it exited at once")])
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(a)) as? [String: Any])
        XCTAssertEqual(Set(o.keys), ["dryRun", "current", "restart", "restarted", "skipped", "failed"])
        let s = try XCTUnwrap((o["skipped"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(s.keys), ["session", "from", "reason", "why"])
        XCTAssertEqual(Set(try XCTUnwrap((o["restarted"] as? [[String: Any]])?.first).keys), ["session", "from", "resumed"])
        XCTAssertEqual(Set(try XCTUnwrap((o["failed"] as? [[String: Any]])?.first).keys), ["session", "error"])
        XCTAssertEqual(OutdatedRestart.question(["a", "b"]), "Restart a, b? Each continues its conversation; what they do now is lost")
    }

    /// The command's arguments: one session without --outdated; --outdated is this Mac's and takes no way of restarting
    /// that changes what runs, nor an attach; --dry-run only with it.
    func testTheArguments() throws {
        func refusal(_ s: [String] = [], name: String = "@mac", outdated: Bool = true, dry: Bool = false, fresh: Bool = false,
                     conversation: Bool = false, folder: Bool = false, attach: Bool = false) -> String? {
            SessionsRestart.outdatedRefusal(name: name, sessions: s, outdated: outdated, dryRun: dry, fresh: fresh,
                                            conversation: conversation, folder: folder, attach: attach)
        }
        XCTAssertNil(refusal())
        XCTAssertNil(refusal(["a", "b"]), "names narrow it")
        XCTAssertNil(refusal(dry: true))
        XCTAssertNotNil(refusal(name: "box"), "a sandbox: refused")
        XCTAssertEqual(refusal(fresh: true), "--fresh does not go with --outdated — it restarts each on its own conversation and never attaches")
        XCTAssertNotNil(refusal(conversation: true))
        XCTAssertNotNil(refusal(folder: true))
        XCTAssertNotNil(refusal(attach: true))
        XCTAssertNotNil(refusal(["a"], outdated: false, dry: true), "--dry-run alone")
        XCTAssertNotNil(refusal(outdated: false), "no session and no --outdated")
        XCTAssertNotNil(refusal(["a", "b"], outdated: false), "two sessions without --outdated")
        XCTAssertNil(refusal(["a"], name: "box", outdated: false))
        // The parser: the single restart as before, --outdated with names, -d accepted (it never attaches anyway).
        let one = try XCTUnwrap(DozableCommand.parseAsRoot(["sessions", "restart", "box", "codex", "--fresh", "-d"]) as? SessionsRestart)
        XCTAssertEqual(one.sessions, ["codex"])
        let all = try XCTUnwrap(DozableCommand.parseAsRoot(["sessions", "restart", "@mac", "--outdated", "a", "b", "--dry-run", "-d"]) as? SessionsRestart)
        XCTAssertTrue(all.outdated && all.dryRun)
        XCTAssertEqual(all.sessions, ["a", "b"])
        XCTAssertThrowsError(try DozableCommand.parseAsRoot(["sessions", "restart", "@mac", "--outdated", "--fresh"]))
        XCTAssertThrowsError(try DozableCommand.parseAsRoot(["sessions", "restart", "box"]), "a session is still needed without --outdated")
    }

    /// The protocol: the op carries its own version, an older daemon answers "version"; it is Dozable's own for an agent.
    func testTheProtocolAndItsClass() {
        XCTAssertEqual(HostProtocol.outdatedVersion, 8)
        XCTAssertGreaterThanOrEqual(HostProtocol.accepted, HostProtocol.outdatedVersion)
        XCTAssertTrue(MacPlace.operations.contains(.sessionsRestartOutdated))
        XCTAssertEqual(ActionClasses.classify(HostRequest(.sessionsRestartOutdated, name: MacPlace.name)), .dozableOwn)
    }

    /// `doz daemon restart`'s line and the doctor's warning.
    func testTheDaemonsLine() throws {
        var st = HostStatus(version: "0.60.93", protocolVersion: HostProtocol.version, pid: 42, startedAt: Date(), store: "/s",
                            idleTimeoutMinutes: 0, liveSandboxes: [], connections: 0)
        XCTAssertNil(outdatedLine(st))
        st.outdatedMacSessions = ["a", "b"]
        XCTAssertEqual(outdatedLine(st)?.hasPrefix("2 sessions on this Mac still run an older doz (a, b) — "), true)
        XCTAssertEqual(outdatedLine(st)?.hasSuffix("sessions restart @mac --outdated"), true)
    }
}
