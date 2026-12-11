import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 855: a session's reference (`SessionReference`), how a copy reaches the clipboard (`CopyOut`), and a running
/// program's live folder (`MacSessions.liveFolder`).
final class SessionReferenceTests: XCTestCase {
    private let mac = SessionReference.Input(place: "@mac", session: "claude", folder: "/Users/someone/code/app", program: "Claude Code",
                                             fenced: true)

    func testEachKind() throws {
        let t = { (k: SessionReference.Kind) in SessionReference.text(k, self.mac, command: "doz") }
        XCTAssertEqual(t(.name), "@mac/claude")
        XCTAssertEqual(t(.folder), "/Users/someone/code/app", "copied absolute")
        XCTAssertEqual(t(.attach), "doz attach @mac claude --watch")
        XCTAssertEqual(t(.commands), """
            doz sessions screen @mac claude
            doz sessions send @mac claude --text "…" --enter
            doz sessions wait @mac claude --until idle
            doz attach @mac claude --watch
            """)
        XCTAssertEqual(t(.agent), "A doz session `claude` (Claude Code) runs on this Mac, fenced, in /Users/someone/code/app. "
            + "Read its screen: `doz sessions screen @mac claude`. Type into it: `doz sessions send @mac claude --text \"…\" --enter`. "
            + "Wait for its turn: `doz sessions wait @mac claude --until idle`. Watch it: `doz attach @mac claude --watch`. "
            + "More: `doz skill show doz`.")
        var unfenced = mac
        unfenced.fenced = false
        XCTAssertTrue(try XCTUnwrap(SessionReference.text(.agent, unfenced, command: "doz")).contains("runs on this Mac, with no fence, in "))
        // A sandbox's: its name with the sandbox, its folder on the Mac.
        let box = SessionReference.Input(place: "react19", session: "claude", folder: "/Users/someone/code/react19", program: "Claude Code")
        XCTAssertEqual(SessionReference.text(.name, box), "react19/claude")
        let a = try XCTUnwrap(SessionReference.text(.agent, box, command: "doz"))
        XCTAssertTrue(a.contains("runs in the sandbox react19 (its folder on the Mac: /Users/someone/code/react19; /workspace inside it)"), a)
        XCTAssertTrue(a.contains("`doz sessions screen react19 claude`"), a)
        // No folder known: no folder kind; the others stand.
        let isolated = SessionReference.Input(place: "lab", session: "main")
        XCTAssertNil(SessionReference.text(.folder, isolated))
        XCTAssertEqual(SessionReference.all(isolated, command: "doz").map(\.kind), [.agent, .commands, .attach, .name])
        XCTAssertEqual(SessionReference.all(mac).map(\.kind), SessionReference.Kind.allCases)
        // The command name follows the build's (a dev build's doz-dev).
        XCTAssertEqual(SessionReference.text(.attach, mac, command: "doz-dev"), "doz-dev attach @mac claude --watch")
    }

    func testNamesAreQuotedOnlyWhenNeeded() {
        XCTAssertEqual(SessionReference.word("claude-2.x_a"), "claude-2.x_a")
        XCTAssertEqual(SessionReference.word("@mac"), "@mac")
        XCTAssertEqual(SessionReference.word("my box"), "'my box'")
        XCTAssertEqual(SessionReference.word("it's"), "'it'\\''s'")
        XCTAssertEqual(SessionReference.word("$(x)"), "'$(x)'")
        XCTAssertEqual(SessionReference.word(""), "''")
        let i = SessionReference.Input(place: "@mac", session: "a b")
        XCTAssertEqual(SessionReference.text(.attach, i, command: "doz"), "doz attach @mac 'a b' --watch")
    }

    /// The input has no field for argv, environment, tokens or links — only the five things a reference is made of — and a
    /// row full of secrets gives a reference with none of them.
    func testNoArgvEnvironmentOrLinkCanReachAReference() {
        let fields = Set(Mirror(reflecting: mac).children.compactMap(\.label))
        XCTAssertEqual(fields, ["place", "session", "folder", "program", "fenced"])
        var row = SessionRow(SessionInfo(name: "claude", command: "claude --api-key SECRET-ARG-VALUE"))
        row.argv = ["/usr/local/bin/claude", "--api-key", "SECRET-ARG-VALUE", "--url", "http://127.0.0.1:7777/?t=TOKEN-IN-LINK"]
        row.folder = "/Users/someone/code/app"
        row.fenced = true
        let input = SessionReference.Input(place: "@mac", row: row)
        XCTAssertEqual(input.program, "Claude Code")
        for (kind, text) in SessionReference.all(input) {
            for secret in ["SECRET-ARG-VALUE", "TOKEN-IN-LINK", "--api-key", "127.0.0.1", "http://", "https://"] {
                XCTAssertFalse(text.contains(secret), "\(kind): \(secret)")
            }
        }
        // A program that is not Claude Code is named by its file name, never its arguments.
        var sh = SessionRow(SessionInfo(name: "s", command: "/bin/sh -c 'export TOKEN=abc'"))
        sh.argv = ["/bin/sh", "-c", "export TOKEN=abc"]
        XCTAssertEqual(SessionReference.Input(place: "@mac", row: sh).program, "sh")
        // The live folder wins when the program moved.
        row.cwd = "/Users/someone/code/app/sub"
        XCTAssertEqual(SessionReference.Input(place: "@mac", row: row).folder, "/Users/someone/code/app/sub")
    }

    // MARK: CopyOut

    func testCopyOutRoutes() {
        let guarded = ["DOZ_TEST_GUARD": "1", "DOZ_TEST_PASTEBOARD": "/tmp/x-board"]
        XCTAssertEqual(CopyOut.route(environment: guarded, terminal: true), .pasteboard, "this Mac's own terminal: the pasteboard")
        XCTAssertEqual(CopyOut.route(environment: guarded.merging(["SSH_CONNECTION": "10.0.0.2 5 10.0.0.1 22"]) { $1 }, terminal: true), .osc52,
                       "over ssh: the person's own terminal")
        XCTAssertEqual(CopyOut.route(environment: guarded.merging(["SSH_TTY": "/dev/ttys009"]) { $1 }, terminal: true), .osc52)
        XCTAssertEqual(CopyOut.route(environment: guarded.merging(["DOZ_TTY": "/dev/ttys004"]) { $1 }, terminal: true), .osc52,
                       "inside a doz session: the daemon's bridge takes it")
        if case .refused = CopyOut.route(environment: guarded, terminal: false) {} else { XCTFail("no terminal: refused") }
        if case .refused = CopyOut.route(environment: guarded.merging(["SSH_TTY": "/dev/ttys009"]) { $1 }, terminal: false) {} else {
            XCTFail("ssh with no terminal: refused")
        }
        // A guarded run without its own pasteboard file never reaches the real clipboard.
        if case .refused(let why) = CopyOut.route(environment: ["DOZ_TEST_GUARD": "1"], terminal: true) {
            XCTAssertTrue(why.contains("DOZ_TEST_PASTEBOARD"))
        } else { XCTFail("a guarded run without the seam: refused") }
    }

    func testOSC52Bytes() {
        XCTAssertEqual(CopyOut.osc52("hi"), Array("\u{1B}]52;c;aGk=\u{07}".utf8))
        let text = "doz attach @mac 'a b' --watch\nnext — ✓"
        let b = CopyOut.osc52(text)
        XCTAssertEqual(Array(b.prefix(7)), Array("\u{1B}]52;c;".utf8))
        XCTAssertEqual(b.last, 0x07)
        let payload = String(decoding: b.dropFirst(7).dropLast(), as: UTF8.self)
        XCTAssertEqual(Data(base64Encoded: payload).map { String(decoding: $0, as: UTF8.self) }, text)
        XCTAssertFalse(b.dropFirst(7).dropLast().contains { $0 < 0x20 }, "no control character inside the sequence")
    }

    func testCopyOutWritesWhereItsRouteSays() throws {
        let board = FileManager.default.temporaryDirectory.appendingPathComponent("doz-copyout-\(getpid())")
        defer { try? FileManager.default.removeItem(at: board) }
        let env = ["DOZ_TEST_GUARD": "1", "DOZ_TEST_PASTEBOARD": board.path]
        var written: [UInt8] = []
        XCTAssertEqual(CopyOut.copy("local", route: .pasteboard, environment: env) { written += $0; return true }, .copied)
        XCTAssertEqual(try String(contentsOf: board, encoding: .utf8), "local")
        XCTAssertTrue(written.isEmpty, "the pasteboard route writes nothing to the terminal")
        XCTAssertEqual(CopyOut.copy("remote", route: .osc52, environment: env) { written += $0; return true }, .sent)
        XCTAssertEqual(written, CopyOut.osc52("remote"))
        XCTAssertEqual(try String(contentsOf: board, encoding: .utf8), "local", "the OSC 52 route leaves this Mac's pasteboard alone")
        XCTAssertEqual(CopyOut.copy("x", route: .osc52, environment: env) { _ in false }, .failed)
        XCTAssertEqual(CopyOut.copy("x", route: .refused("no terminal"), environment: env) { _ in true }, .refused("no terminal"))
        XCTAssertEqual(CopyOut.Outcome.sent.words, "sent to your terminal's clipboard (if it allows it)")
    }

    // MARK: the live folder

    func testTheLiveFolderComesFromThePidReader() {
        let started = "/tmp/doz-ref-start"
        XCTAssertNil(MacSessions.liveFolder(pid: 42, started: started) { _ in "/tmp/doz-ref-start" }, "the same folder: none")
        XCTAssertNil(MacSessions.liveFolder(pid: 42, started: "/tmp") { _ in "/private/tmp" }, "the same folder through a link: none")
        XCTAssertEqual(MacSessions.liveFolder(pid: 42, started: started) { p in p == 42 ? "/tmp/doz-ref-start/sub" : nil }, "/tmp/doz-ref-start/sub")
        XCTAssertNil(MacSessions.liveFolder(pid: 42, started: started) { _ in nil }, "not readable: none")
        XCTAssertEqual(MacSessions.liveFolder(pid: 42, started: nil) { _ in "/x" }, "/x")
        // The real reader on this process: its own folder.
        XCTAssertEqual(MacSessions.processFolder(Int(getpid())).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       URL(fileURLWithPath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path)
        XCTAssertNil(MacSessions.processFolder(0))
    }
}
