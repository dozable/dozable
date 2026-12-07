import Darwin
import Foundation
import XCTest
@testable import DozableKit
@testable import DozableHost
@testable import DozableCLI

// 791n — `doz agent new NAME --from VENDOR:ID`. No test here reads the real ~/.claude, scans the real process table or
// signals a process it did not start: the sessions folder is a scratch one (`DOZ_TEST_CLAUDE_PROJECTS`), the "terminal
// Claude" is the test's own `sh` script under `DOZ_TEST_PROCESS_ROOT`, and the move's state machine runs on a fake system.

let probeRecord = """
{"pid":12345,"sessionId":"00000000-0000-4000-8000-000000000001","cwd":"/Users/USER/work/project","startedAt":1795990770049,
 "version":"2.1.332","kind":"interactive","entrypoint":"cli","messagingSocketPath":"/tmp/cc-socks/12345.sock","name":"cl1",
 "nameSource":"user","status":"idle","bridgeSessionId":"session_EXAMPLE"}
"""

final class VendorResumeClaudeTests: XCTestCase {
    let id = "00000000-0000-4000-8000-000000000001"

    func testTheVendorsAndTheirLimits() throws {
        let (v, i) = try VendorResume.parse("claude:" + id.uppercased())
        XCTAssertEqual(v, "claude"); XCTAssertEqual(i, id, "lower-cased")
        for other in ["codex", "gemini", "grok", "cursor", "antigravity", "pi", "whatever"] {
            XCTAssertThrowsError(try VendorResume.parse("\(other):\(id)")) { e in
                let h = e as! HostError
                XCTAssertEqual(h.code, .unavailable, other)
                XCTAssertTrue(h.message.contains("not supported yet for \(other)"), h.message)
            }
        }
        XCTAssertTrue(VendorResume.refusal(vendor: "gemini")!.contains("not one by id"))
        XCTAssertThrowsError(try VendorResume.parse("claude:nope")) { XCTAssertEqual(($0 as! HostError).code, .usage) }
        XCTAssertThrowsError(try VendorResume.parse(id)) { XCTAssertEqual(($0 as! HostError).code, .usage) }
    }

    func testTheProbesRecordIsRead() throws {
        let h = try XCTUnwrap(ClaudeResume.record(Data(probeRecord.utf8)))
        XCTAssertEqual(h.conversation, id)
        XCTAssertEqual(h.cwd, "/Users/USER/work/project")
        XCTAssertEqual(h.name, "cl1"); XCTAssertEqual(h.nameSource, "user")
        XCTAssertEqual(h.status, "idle"); XCTAssertEqual(h.remote, "session_EXAMPLE"); XCTAssertEqual(h.kind, "interactive")
        XCTAssertNil(ClaudeResume.record(Data("{\"sessionId\":\"x\"}".utf8)), "no UUID: not a record")
        XCTAssertNil(ClaudeResume.record(Data("not json".utf8)))
    }

    func testIdleIsTheRecordsOwnWordAndCantTellIsNeverIdle() {
        var h = ConversationHolder(pid: 5, conversation: id)
        XCTAssertEqual(ClaudeResume.idle(h), .cantTell("its Claude Code records no status — an older version"))
        XCTAssertFalse(ClaudeResume.idle(h).isIdle)
        h.status = "idle"; XCTAssertTrue(ClaudeResume.idle(h).isIdle)
        h.status = "busy"; XCTAssertEqual(ClaudeResume.idle(h), .working("busy"))
        h.status = "waiting"; XCTAssertFalse(ClaudeResume.idle(h).isIdle, "a question for the person is not idle")
        // 792 (AD-F1): an agent at its prompt with a background Bash task or a Monitor: its turn is over — idle.
        h.status = "shell"; XCTAssertTrue(ClaudeResume.idle(h).isIdle, "a background shell is not a turn")
        h.status = "monitor"; XCTAssertTrue(ClaudeResume.idle(h).isIdle)
    }

    func testTheCommandFromHowItRuns() {
        XCTAssertEqual(ClaudeResume.command(["claude", "--model", "opus"]), ["claude", "--model", "opus"])
        XCTAssertEqual(ClaudeResume.command(["/bin/sh", "/x/bin/claude", "-n", "gm"]), ["/x/bin/claude", "-n", "gm"])
        XCTAssertEqual(ClaudeResume.command(["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js", "-c"]), ["claude", "-c"])
        XCTAssertNil(ClaudeResume.command(["node", "/srv/app.js"]))
        XCTAssertNil(ClaudeResume.command(["codex"]))
    }

    /// Every generated argv: every flag but the conversation's kept in order, exactly one `--resume ID`, never
    /// `--fork-session`, `--continue` or a bypass flag the source did not have.
    func testTheResumeArgvInvariants() {
        let pieces: [[String]] = [["--remote-control", "gm"], ["--name", "gm"], ["--model", "opus"], ["--continue"], ["-c"],
                                  ["--session-id", "11111111-2222-3333-4444-555555555555"], ["--resume", "22222222-2222-3333-4444-555555555555"],
                                  ["--fork-session"], ["--permission-mode", "acceptEdits"], ["--dangerously-skip-permissions"], ["--verbose"],
                                  ["-r"], ["--resume=33333333-2222-3333-4444-555555555555"], ["--add-dir", "/tmp"]]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            var src = ["claude"]
            for _ in 0..<Int.random(in: 0...5, using: &rng) { src += pieces.randomElement(using: &rng)! }
            let out = ClaudeResume.resumeArgv(src, id: id, shown: nil)
            XCTAssertEqual(out.filter { $0 == "--resume" }.count, 1, "\(src) → \(out)")
            XCTAssertEqual(out[out.firstIndex(of: "--resume")! + 1], id)
            XCTAssertFalse(out.contains("--fork-session")); XCTAssertFalse(out.contains("--continue")); XCTAssertFalse(out.contains("-c"))
            XCTAssertFalse(out.contains("--session-id"))
            XCTAssertEqual(MacPlace.bypassesPermissions(out), MacPlace.bypassesPermissions(src), "never adds or drops a bypass")
            let conv: Set<String> = ["--continue", "-c", "--fork-session", "--session-id", "--resume", "-r", id,
                                     "11111111-2222-3333-4444-555555555555", "22222222-2222-3333-4444-555555555555"]
            let kept = src.filter { !conv.contains($0) && !$0.hasPrefix("--resume=") }
            XCTAssertEqual(out.filter { !conv.contains($0) }, kept, "every other word kept, in order: \(src) → \(out)")
        }
        // The name Claude shows (a /rename) replaces the command's.
        XCTAssertEqual(ClaudeResume.resumeArgv(["claude", "--name", "old"], id: id, shown: ("gm", "user")), ["claude", "--name", "gm", "--resume", id])
        XCTAssertEqual(ClaudeResume.resumeArgv(["claude"], id: id, shown: ("folder-ab12", "auto")), ["claude", "--resume", id], "a name Claude made up is not carried")
    }

    func testWhatIsRefused() {
        XCTAssertNotNil(ClaudeResume.refusal(argv: ["claude"], environment: ["CLAUDECODE": "1"], kind: "interactive"))
        XCTAssertNotNil(ClaudeResume.refusal(argv: ["claude", "-p", "hi"], environment: [:], kind: "interactive"))
        XCTAssertTrue(ClaudeResume.refusal(argv: ["claude"], environment: [:], kind: "background")!.contains("background"))
        XCTAssertNil(ClaudeResume.refusal(argv: ["claude", "--remote-control", "gm"], environment: ["CLAUDE_CODE_EFFORT": "high"], kind: "interactive"))
    }

    /// Zero, one or two holders from a scratch sessions folder; a dead pid and another conversation (`/clear`) are not
    /// holders; the `.key` beside a record is never opened.
    func testHoldersFromTheSessionsFolder() throws {
        let dir = URL(fileURLWithPath: "/tmp/doz-afh-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func rec(_ pid: Int, _ conv: String) throws {
            try Data(probeRecord.replacingOccurrences(of: "00000000-0000-4000-8000-000000000001", with: conv).utf8)
                .write(to: dir.appendingPathComponent("\(pid).json"))
        }
        let alive: (Int) -> Bool = { [4012, 4388, 5000].contains($0) }
        XCTAssertEqual(ClaudeResume.holders(id, sessions: dir.path, alive: alive), [])
        try rec(4012, id)
        // A secret beside it, unreadable: never opened (it would throw or be listed otherwise).
        let key = dir.appendingPathComponent("4012.abcdef.key")
        try Data("SECRET".utf8).write(to: key)
        chmod(key.path, 0)
        XCTAssertEqual(ClaudeResume.holders(id, sessions: dir.path, alive: alive).map(\.pid), [4012])
        try rec(5000, "99999999-0000-4000-8000-000000000001")
        try rec(7777, id)
        XCTAssertEqual(ClaudeResume.holders(id, sessions: dir.path, alive: alive).map(\.pid), [4012], "dead pid and /clear ignored")
        try rec(4388, id)
        XCTAssertEqual(ClaudeResume.holders(id, sessions: dir.path, alive: alive).map(\.pid).sorted(), [4012, 4388])
    }
}

final class CarriedEnvironmentTests: XCTestCase {
    func testWhatIsCarriedAndWhatIsDropped() {
        let env = ["HOME": "/Users/x", "PATH": "/a:/b", "FOO": "bar", "CLAUDE_CODE_EFFORT": "high", "TERM": "xterm-ghostty",
                   "TERM_PROGRAM": "iTerm.app", "ITERM_SESSION_ID": "w0", "SHLVL": "2", "PWD": "/x", "_": "/usr/bin/claude",
                   "__CFBundleIdentifier": "com.x", "XPC_SERVICE_NAME": "0", "COLORTERM": "truecolor", "CHAT_URL": "http://old",
                   "DECKHOLD_DIR": "/x", "CLAUDECODE": "1", "ANTHROPIC_MODEL": "opus"]
        let (carried, dropped) = CarriedEnvironment.split(env)
        XCTAssertEqual(Set(carried.keys), ["HOME", "PATH", "FOO", "CLAUDE_CODE_EFFORT", "ANTHROPIC_MODEL"])
        XCTAssertEqual(Set(dropped), ["TERM", "TERM_PROGRAM", "ITERM_SESSION_ID", "SHLVL", "PWD", "_", "__CFBundleIdentifier",
                                      "XPC_SERVICE_NAME", "COLORTERM", "CHAT_URL", "DECKHOLD_DIR", "CLAUDECODE"])
    }

    func testTheSessionEnvironmentTakesThePersonsClaudeSettingsButNeverClaudecode() throws {
        let env = try MacSessionsEnvironment.build(host: ["HOME": "/h"], path: "/usr/bin", extra: [:], carried: ["CLAUDE_CODE_EFFORT": "high", "FOO": "1"])
        XCTAssertEqual(env["CLAUDE_CODE_EFFORT"], "high"); XCTAssertEqual(env["FOO"], "1"); XCTAssertEqual(env["TERM"], "xterm-256color")
        XCTAssertThrowsError(try MacSessionsEnvironment.build(host: [:], path: "/usr/bin", carried: ["CLAUDECODE": "1"]))
        XCTAssertThrowsError(try MacSessionsEnvironment.build(host: [:], path: "/usr/bin", extra: ["CLAUDE_CODE_EFFORT": "x"]), "-e still refuses it")
    }

    func testValuesGoToTheKeychainNamesToTheRecord() throws {
        let k = MemoryKeychain()
        let store = URL(fileURLWithPath: "/tmp/doz-ce-store")
        var env = ["FOO": "bar", "PATH": "/a"]
        for i in 0..<60 { env["V\(i)"] = String(repeating: "x", count: 60) }       // > 1800 bytes: chunked
        try CarriedEnvironment.write(k, store: store, session: "gm", env)
        let fp = CarriedEnvironment.fingerprint(env)
        XCTAssertEqual(CarriedEnvironment.read(k, store: store, session: "gm", fingerprint: fp), env)
        XCTAssertNil(CarriedEnvironment.read(k, store: store, session: "gm", fingerprint: "000000000000"), "another fingerprint: not these")
        XCTAssertGreaterThan(k.items(servicePrefix: "com.dozable.session-env.").count, 1, "chunked over several items")
        CarriedEnvironment.remove(k, store: store, session: "gm")
        XCTAssertNil(CarriedEnvironment.read(k, store: store, session: "gm", fingerprint: nil))
        XCTAssertEqual(k.items(servicePrefix: "com.dozable.session-env.").count, 0)
        // The record holds names and the fingerprint only.
        var r = MacSessionRecord(argv: ["claude"], workdir: "/tmp", openedAt: Date())
        r.carriedEnvironment = CarriedEnvironmentRef(names: env.keys.sorted(), fingerprint: fp)
        let text = String(decoding: try HostWire.encoder.encode(r), as: UTF8.self)
        XCTAssertFalse(text.contains("bar") || text.contains("xxxxxxxx"), "no value in the record")
    }
}

final class AgentMoveWordsTests: XCTestCase {
    func testDurations() {
        XCTAssertEqual(AgentMoveWords.seconds("60"), 60); XCTAssertEqual(AgentMoveWords.seconds("60s"), 60)
        XCTAssertEqual(AgentMoveWords.seconds("5m"), 300); XCTAssertEqual(AgentMoveWords.seconds("1h"), 3600)
        XCTAssertNil(AgentMoveWords.seconds("0")); XCTAssertNil(AgentMoveWords.seconds("2d")); XCTAssertNil(AgentMoveWords.seconds("soon"))
        XCTAssertNil(AgentMoveWords.seconds("25h"))
    }

    func testTheServicesToMakeFirstAndTheHandCommand() {
        let steps = AgentMoveWords.firstSteps([("node", [4319], ["node", "bridge.js"], "/tmp/town"), ("python3", [8080, 8081], nil, nil),
                                               ("logger", [], nil, nil), ("node", [4330], ["node", "two.js"], nil)], folder: "/tmp/town")
        XCTAssertEqual(steps.count, 3, "only programs that listen")
        XCTAssertTrue(steps[0].hasSuffix("service add node --mac --folder /tmp/town --port 4319 --no-fence -- node bridge.js"), steps[0])
        XCTAssertTrue(steps[1].contains("--port 8080"))
        XCTAssertTrue(steps[2].contains("service add node-2 "), "names never collide")
        let hand = AgentMoveWords.handCommand(folder: "/tmp/my town", argv: ["claude", "--resume", "x", "--name", "g m"], carried: ["FOO", "SECRET"])
        XCTAssertEqual(hand, "cd '/tmp/my town' && claude --resume x --name 'g m'   (with its variables FOO, SECRET)")
    }

    func testTheBotRecordKeepsWhereItCameFrom() throws {
        var r = BotRecord(name: "gm", createdAt: Date(timeIntervalSince1970: 0), origin: "continued", agent: "claude-code",
                          isolation: BotIsolation(default: "unfenced"), kind: "claude-session", deliver: "inbox",
                          token: BotTokenState(keeper: "dozable", fingerprint: "f", at: Date(timeIntervalSince1970: 0)))
        r.continuedFrom = BotContinuedFrom(vendor: "claude", conversation: "c", at: Date(timeIntervalSince1970: 1), by: "you", from: "terminal")
        let d = try HostWire.encoder.encode(r)
        let back = try HostWire.decoder.decode(BotRecord.self, from: d)
        XCTAssertEqual(back, r)
        XCTAssertEqual(back.origin, "continued")
        // An older record (no continuedFrom) reads as before.
        var o = try JSONSerialization.jsonObject(with: d) as! [String: Any]
        o["continuedFrom"] = nil
        o["later"] = ["x": 1]
        let older = try HostWire.decoder.decode(BotRecord.self, from: try JSONSerialization.data(withJSONObject: o))
        XCTAssertNil(older.continuedFrom)
        XCTAssertTrue(String(decoding: try HostWire.encoder.encode(older), as: UTF8.self).contains("\"later\""), "unknown fields kept")
    }

    func testTheGuardStopsARealProcessOrARealClaudeFolder() {
        let g = ["DOZ_TEST_GUARD": "1", "DOZ_TEST_PROCESS_ROOT": "/tmp/harness"]
        XCTAssertNil(TestSafety.processViolation(pid: 9, argv: ["/bin/sh", "/tmp/harness/bin/claude"], executable: "/bin/sh", env: g))
        XCTAssertNotNil(TestSafety.processViolation(pid: 9, argv: ["claude"], executable: "/Users/x/.local/share/claude/versions/2", env: g))
        XCTAssertNotNil(TestSafety.processViolation(pid: 9, argv: ["/tmp/harness/bin/claude"], executable: nil, env: ["DOZ_TEST_GUARD": "1"]),
                        "no root set: refused")
        XCTAssertNil(TestSafety.processViolation(pid: 9, argv: ["claude"], executable: nil, env: ["DOZ_TEST_REAL_MAC": "1"]))
        XCTAssertNotNil(TestSafety.claudeFoldersViolation(["DOZ_TEST_GUARD": "1"]))
        XCTAssertNil(TestSafety.claudeFoldersViolation(["DOZ_TEST_GUARD": "1", "DOZ_TEST_CLAUDE_PROJECTS": "/tmp/x/projects"]))
    }
}

final class ProcessLookTests: XCTestCase {
    /// A tiny program of our own that sleeps (macOS hides a SYSTEM binary's environment, `/bin/sh`'s; a program like Claude
    /// Code's shows it to its own user). Compiled once with the system's cc; skipped where there is none.
    static func sleeper(at path: String) throws {
        let src = path + ".c"
        try Data("#include <unistd.h>\nint main(void){ sleep(60); return 0; }\n".utf8).write(to: URL(fileURLWithPath: src))
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        cc.arguments = ["-o", path, src]
        cc.standardError = FileHandle.nullDevice
        do { try cc.run() } catch { throw XCTSkip("no cc here") }
        cc.waitUntilExit()
        guard cc.terminationStatus == 0 else { throw XCTSkip("cc failed") }
    }

    /// The test's own child: every argument (over 16), the environment it was started with, its folder, its parent.
    func testItsOwnChild() throws {
        let dir = URL(fileURLWithPath: WorkspaceStore.resolved("/tmp")).appendingPathComponent("doz-pl-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bin = dir.appendingPathComponent("sleeper").path
        try Self.sleeper(at: bin)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = (1...22).map { "arg\($0)" }
        p.environment = ["FOO": "bar=baz", "EMPTY": "", "PATH": "/usr/bin:/bin"]
        p.currentDirectoryURL = dir
        try p.run()
        defer { p.terminate(); p.waitUntilExit() }
        usleep(200_000)
        let f = try XCTUnwrap(ProcessLook.facts(Int(p.processIdentifier)))
        XCTAssertEqual(f.argv.count, 23, "\(f.argv)")
        XCTAssertEqual(f.argv.last, "arg22")
        XCTAssertEqual(f.environment["FOO"], "bar=baz")
        XCTAssertEqual(f.environment["EMPTY"], "")
        XCTAssertEqual(f.cwd, dir.path)
        XCTAssertEqual(f.ppid, Int(getpid()))
        XCTAssertNotNil(f.startedAt)
        XCTAssertEqual(f.executable, bin)
        XCTAssertNil(ProcessLook.facts(1), "not this user's")
    }

    func testTheBufferParse() throws {
        var b: [UInt8] = []
        withUnsafeBytes(of: Int32(2)) { b += $0 }
        b += Array("/bin/x".utf8) + [0, 0, 0]
        b += Array("x".utf8) + [0] + Array("-a".utf8) + [0]
        b += Array("A=1".utf8) + [0] + Array("B=2=3".utf8) + [0] + [0] + Array("junk".utf8)
        let r = try XCTUnwrap(ProcessLook.parse(b))
        XCTAssertEqual(r.argv, ["x", "-a"]); XCTAssertEqual(r.environment, ["A": "1", "B": "2=3"])
    }
}

/// The move's state machine on a fake system: nothing is ever signalled or started for real.
final class AgentMoveStateTests: XCTestCase {
    let conv = "00000000-0000-4000-8000-000000000001"

    final class World: @unchecked Sendable {
        let lock = NSLock()
        var holders: [ConversationHolder] = []
        var alive: Set<Int> = []
        var signals: [(Int, Int32)] = []
        var diesOn: Set<Int32> = [SIGHUP]
        var started = 0
        var startError: HostError?
        var held: ConversationHolder?
        var heldRunning: Int?
        var ended: [String] = []
        var saved: [AgentMove.State] = []
        var stored: AgentMove?
        var tty: [String] = []
        var clock = Date(timeIntervalSince1970: 1000)
        var busyLooks = 0
        /// 792: statuses the holder's record says at each look, in turn (then `idle`).
        var script: [String] = []
        var looks = 0
        func with<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    }

    func system(_ w: World) -> AgentMoveSystem {
        AgentMoveSystem(
            holders: { _ in w.with {
                if w.busyLooks > 0, !w.holders.isEmpty { w.busyLooks -= 1; var h = w.holders; h[0].status = "busy"; return h }
                if !w.script.isEmpty, !w.holders.isEmpty { w.looks += 1; var h = w.holders; h[0].status = w.script.removeFirst(); return h }
                return w.holders
            } },
            alive: { pid in w.with { w.alive.contains(pid) } },
            signal: { pid, sig in w.with {
                w.signals.append((pid, sig))
                if w.diesOn.contains(sig) { w.alive.remove(pid); w.holders.removeAll { $0.pid == pid } }
            } },
            start: { _ in
                let e: HostError? = w.with { w.started += 1; return w.startError }
                if let e { throw e }
                return 9001
            },
            heldRunning: { _ in w.with { w.heldRunning } },
            heldRecord: { _ in w.with { w.held } },
            endHeld: { s in w.with { w.ended.append(s) } },
            load: { _ in w.with { w.stored } },
            save: { m in w.with { w.saved.append(m.state); w.stored = m } },
            writeTTY: { t, _ in w.with { w.tty.append(t) } },
            sleep: { s in w.with { w.clock = w.clock.addingTimeInterval(s) } },
            now: { w.with { w.clock } })
    }

    func move(_ w: World, state: AgentMove.State = .waitingIdle, remote: String? = "session_A", timeout: Double = 60) -> AgentMove {
        var m = AgentMove(id: "m1", agent: "gm", vendor: "claude", conversation: conv, session: "gm", command: ["claude", "--resume", conv],
                          folder: "/tmp/town", planSHA: "s", state: state, timeout: timeout, by: "you", at: w.clock)
        var src = AgentMoveSource(pid: 4012, kind: "terminal", argv: ["claude"], cwd: "/tmp/town", environmentNames: ["FOO"])
        src.tty = "/dev/ttys003"; src.remote = remote
        m.source = src
        m.deadline = w.clock.addingTimeInterval(timeout)
        m.carriedNames = ["FOO"]
        return m
    }

    func idleWorld() -> World {
        let w = World()
        var h = ConversationHolder(pid: 4012, conversation: conv); h.status = "idle"; h.remote = "session_A"
        w.holders = [h]; w.alive = [4012]
        var r = ConversationHolder(pid: 9001, conversation: conv); r.remote = "session_A"
        w.held = r
        return w
    }

    func testAnIdleMoveEndsWithAHangupThenStartsAndChecksTheSameConversationAndLink() async {
        let w = idleWorld()
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .done, m.steps.map(\.words).joined(separator: "\n"))
        XCTAssertEqual(w.signals.map(\.1), [SIGHUP], "one hang-up, nothing else")
        XCTAssertEqual(w.started, 1)
        XCTAssertEqual(m.outcome?.resumedID, conv)
        XCTAssertEqual(m.outcome?.remoteControl, "same")
        XCTAssertEqual(w.tty, ["/dev/ttys003"], "one line to the old terminal")
        XCTAssertEqual(w.saved.first, .ending, "it waited, then ended the copy")
        XCTAssertEqual(w.saved.last, .done)
    }

    func testABusyOneWaitsAndIsCancelledAtZeroWithNothingDone() async {
        let w = idleWorld()
        w.busyLooks = 1000
        let m = await AgentMoveRunner(system: system(w)).run(move(w, timeout: 10))
        XCTAssertEqual(m.state, .cancelled)
        XCTAssertTrue(m.outcome?.why?.contains("--timeout") == true, m.outcome?.why ?? "")
        XCTAssertTrue(w.signals.isEmpty, "a turn is never cut")
        XCTAssertEqual(w.started, 0)
    }

    /// 792 (AD-F1): an idle agent with a background task (its record says "shell") moves at once — never a wait to the timeout.
    func testAnIdleAgentWithABackgroundTaskMovesAtOnce() async {
        let w = idleWorld()
        w.holders[0].status = "shell"
        let m = await AgentMoveRunner(system: system(w)).run(move(w, timeout: 10))
        XCTAssertEqual(m.state, .done, m.steps.map(\.words).joined(separator: "\n"))
        XCTAssertEqual(w.saved.first, .ending)
    }

    /// 792 (AD-F4): a made agent goes again when its move is cancelled or fails before the start; a bound one, a done
    /// move, or one that started stays.
    func testOnlyAMadeIdentityWhoseMoveNeverStartedIsRemoved() async {
        let w = idleWorld()
        w.busyLooks = 1000
        var m = move(w, timeout: 10)
        m.madeIdentity = true
        let cancelled = await AgentMoveRunner(system: system(w)).run(m)
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertTrue(cancelled.removesMadeIdentity, "made for the move, never started: removed")
        var bound = cancelled; bound.madeIdentity = nil
        XCTAssertFalse(bound.removesMadeIdentity, "a bound agent stays")
        var startedOnce = cancelled; startedOnce.state = .failed; startedOnce.heldPid = 9001
        XCTAssertFalse(startedOnce.removesMadeIdentity, "it started in Dozable: it stays")
        let w2 = idleWorld(); w2.startError = HostError(.failed, "exited at once")
        var m2 = move(w2); m2.madeIdentity = true
        let failed = await AgentMoveRunner(system: system(w2)).run(m2)
        XCTAssertEqual(failed.state, .failed)
        XCTAssertTrue(failed.removesMadeIdentity, "a start that failed: nothing runs as it — removed")
        let w3 = idleWorld(); var m3 = move(w3); m3.madeIdentity = true
        let done = await AgentMoveRunner(system: system(w3)).run(m3)
        XCTAssertFalse(done.removesMadeIdentity)
    }

    /// 792 (AD-F3): an agent moving itself never follows its own move (its turn must end first), --wait or not.
    func testAnAgentMovingItselfIsNeverFollowed() {
        XCTAssertTrue(AgentFromCLI.movesItself(conv, from: "claude:self", env: [:]))
        XCTAssertTrue(AgentFromCLI.movesItself(conv, from: "claude:" + conv, env: ["CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": conv]))
        XCTAssertFalse(AgentFromCLI.movesItself(conv, from: "claude:" + conv, env: ["CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": "00000000-0000-4000-8000-000000000009"]))
        XCTAssertFalse(AgentFromCLI.movesItself(conv, from: "claude:" + conv, env: [:]), "a person's terminal")
    }

    /// 792: idle needs the record idle on looks spanning 2 s; a record that flips to busy between the looks starts the count
    /// over, and one busy at the final re-read right before the hang-up sends it back to waiting — never a signal then.
    func testIdleMustHoldAcrossTheLooksAndAtTheFinalReadBeforeTheHangup() async {
        // Between the looks: idle, idle, busy (a prompt just typed), then idle again — no hang-up before three fresh looks.
        let w = idleWorld()
        w.script = ["idle", "idle", "busy", "idle", "idle", "idle", "idle"]
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .done, m.steps.map(\.words).joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(w.looks, 7, "it looked again after the busy look before acting")
        // Just before acting: idle ×3 (2 s), then the final read says busy → back to waiting, no signal; then idle → done.
        let w2 = idleWorld()
        w2.script = ["idle", "idle", "idle", "busy", "busy", "idle", "idle", "idle", "idle"]
        let m2 = await AgentMoveRunner(system: system(w2)).run(move(w2))
        XCTAssertEqual(m2.state, .done, m2.steps.map(\.words).joined(separator: "\n"))
        XCTAssertTrue(m2.steps.contains { $0.words.contains("began a turn just before the hang-up") })
        XCTAssertEqual(w2.signals.map(\.1), [SIGHUP], "only the one hang-up, after it was idle again")
        // Busy at every final read: never acts, cancelled at the deadline with nothing done.
        let w3 = idleWorld()
        w3.script = Array(repeating: ["idle", "idle", "idle", "busy"], count: 40).flatMap { $0 }
        let m3 = await AgentMoveRunner(system: system(w3)).run(move(w3, timeout: 20))
        XCTAssertEqual(m3.state, .cancelled)
        XCTAssertTrue(w3.signals.isEmpty, "never a signal on an idle that was not idle at the final read")
        // Looks half a second apart: three idle looks span only 1 s — not enough; it looks on (and sees the turn begin).
        var t = AgentMoveRunner.Timing(); t.poll = 0.5
        let w4 = idleWorld()
        w4.script = ["idle", "idle", "idle", "idle", "busy"]
        let m4 = await AgentMoveRunner(system: system(w4), timing: t).run(move(w4))
        XCTAssertEqual(m4.state, .done)
        XCTAssertGreaterThanOrEqual(w4.looks, 5, "three looks in 1 s were not taken as idle")
    }

    func testItGoesAheadTheMomentTheTurnEnds() async {
        let w = idleWorld()
        w.busyLooks = 5
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .done)
    }

    func testAHolderThatWontEndIsNeverKilledAndNothingStarts() async {
        let w = idleWorld()
        w.diesOn = []
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .failed)
        XCTAssertEqual(w.signals.map(\.1), [SIGHUP, SIGTERM], "never SIGKILL")
        XCTAssertEqual(w.started, 0)
        XCTAssertTrue(m.outcome!.why!.contains("your conversation is intact (it still runs in ttys003)"), m.outcome!.why!)
    }

    func testAFailedStartSaysTheHandCommandAndNoValue() async {
        let w = idleWorld()
        w.startError = HostError(.failed, "@mac/gm exited at once (exit 1) — its last lines:\n  error: unknown option '--bad'")
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .failed)
        XCTAssertTrue(m.outcome!.why!.contains("unknown option"))
        XCTAssertTrue(m.outcome!.why!.contains("your conversation is intact"))
        XCTAssertEqual(m.outcome?.handCommand, "cd /tmp/town && claude --resume \(conv)   (with its variables FOO)")
    }

    func testAnotherConversationIsAFailureAndTheHeldCopyIsEnded() async {
        let w = idleWorld()
        w.held = ConversationHolder(pid: 9001, conversation: "99999999-0000-4000-8000-000000000001")
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .failed)
        XCTAssertTrue(m.outcome!.why!.contains("another conversation"))
        XCTAssertEqual(w.ended, ["gm"])
    }

    func testRemoteControlWords() {
        XCTAssertEqual(AgentMoveRunner.remote(before: "a", after: "a", seen: true), "same")
        XCTAssertEqual(AgentMoveRunner.remote(before: "a", after: "b", seen: true), "new")
        XCTAssertEqual(AgentMoveRunner.remote(before: "a", after: nil, seen: true), "unknown")
        XCTAssertEqual(AgentMoveRunner.remote(before: nil, after: nil, seen: true), "off")
    }

    func testANewLinkIsSaid() async {
        let w = idleWorld()
        w.held?.remote = "session_B"
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.outcome?.remoteControl, "new")
        XCTAssertTrue(m.steps.last!.words.contains("new link"))
    }

    func testASecondHolderWhileWaitingStopsIt() async {
        let w = idleWorld()
        w.holders.append(ConversationHolder(pid: 4388, conversation: conv))
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .failed)
        XCTAssertTrue(w.signals.isEmpty)
    }

    /// A daemon restart: each state continues from the record alone.
    func testItResumesFromEachState() async {
        // ending, the source already gone → starts.
        var w = idleWorld(); w.holders = []; w.alive = []
        var m = await AgentMoveRunner(system: system(w)).run(move(w, state: .ending))
        XCTAssertEqual(m.state, .done); XCTAssertTrue(w.signals.isEmpty); XCTAssertEqual(w.started, 1)
        // starting with the held session running already → verifies, no second start.
        w = idleWorld(); w.holders = []; w.heldRunning = 9001
        m = await AgentMoveRunner(system: system(w)).run(move(w, state: .starting))
        XCTAssertEqual(m.state, .done); XCTAssertEqual(w.started, 0)
        // verifying → checks again.
        w = idleWorld(); w.holders = []
        var v = move(w, state: .verifying); v.heldPid = 9001
        m = await AgentMoveRunner(system: system(w)).run(v)
        XCTAssertEqual(m.state, .done)
        // waiting, and the person ended the terminal copy meanwhile → starts.
        w = idleWorld(); w.holders = []
        m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .done); XCTAssertTrue(w.signals.isEmpty)
    }

    func testACancelWhileWaitingIsSeen() async {
        let w = idleWorld()
        w.busyLooks = 1000
        var c = move(w); c.state = .cancelled
        w.stored = c
        let m = await AgentMoveRunner(system: system(w)).run(move(w))
        XCTAssertEqual(m.state, .cancelled)
        XCTAssertTrue(w.signals.isEmpty)
    }
}

/// The plan and the refusals in an in-process daemon core, against the test's own fake "terminal Claude" (a `sh` script
/// under `DOZ_TEST_PROCESS_ROOT`) and a scratch Claude folder.
final class AgentFromPlanTests: XCTestCase {
    private var root: URL!
    private var procs: [Process] = []
    let conv = "0b7c1f2e-0000-4000-8000-00000000000a"
    let keychain = FakeKeychain()

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: WorkspaceStore.resolved("/tmp")).appendingPathComponent("doz-afp-\(UUID().uuidString.prefix(8))")
        for d in ["bin", "work/town", "claude/projects", "claude/sessions", "store"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        try ProcessLookTests.sleeper(at: root.appendingPathComponent("bin/claude").path)
        setenv("DOZ_TEST_CLAUDE_PROJECTS", root.appendingPathComponent("claude/projects").path, 1)
        setenv("DOZ_TEST_PROCESS_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        // Our own children only; never Process.waitUntilExit from an async test's tear-down (it can wait forever).
        for p in procs {
            let pid = p.processIdentifier
            kill(pid, SIGTERM)
            for _ in 0..<40 where kill(pid, 0) == 0 { usleep(50_000) }
        }
        unsetenv("DOZ_TEST_CLAUDE_PROJECTS"); unsetenv("DOZ_TEST_PROCESS_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    var store: DozableStore { DozableStore(root: root.appendingPathComponent("store")) }
    var folder: String { root.appendingPathComponent("work/town").path }

    /// Our own fake terminal Claude, recorded as holding `conv`.
    @discardableResult
    func terminalClaude(status: String = "idle", conversation: String? = nil, args: [String] = ["--remote-control", "gm"]) throws -> Int {
        let p = Process()
        p.executableURL = root.appendingPathComponent("bin/claude")
        p.arguments = args
        p.environment = ["PATH": "/usr/bin:/bin", "FOO": "bar", "CLAUDE_CODE_EFFORT": "high", "TERM_PROGRAM": "iTerm.app", "SHLVL": "2", "HOME": root.path]
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        try p.run()
        procs.append(p)
        usleep(150_000)
        let pid = Int(p.processIdentifier)
        let rec: [String: Any] = ["pid": pid, "sessionId": conversation ?? conv, "cwd": folder, "kind": "interactive", "name": "gm",
                                  "nameSource": "user", "status": status, "bridgeSessionId": "session_X"]
        try JSONSerialization.data(withJSONObject: rec).write(to: root.appendingPathComponent("claude/sessions/\(pid).json"))
        return pid
    }

    func core() async -> HostCore {
        let s = CredentialServices(keychain: keychain, verifier: FakeVerifier(answer: .verified), claudeBinary: { nil }, home: root,
                                   keepaliveRunner: FakeRunner(), isClaudeRunning: { false }, watchInterval: .seconds(3600))
        let c = HostCore(store: store, readOnly: false, version: "test", services: s)
        await c.load()
        return c
    }

    func ask(_ c: HostCore, _ op: HostOp, _ change: (inout AgentFromRequest) -> Void = { _ in }, actor: RequestActor? = nil) async -> HostMessage {
        var a = AgentFromRequest(name: "gm", from: "claude:" + conv)
        a.noFence = true
        change(&a)
        var r = HostRequest(op)
        r.agentFrom = a
        r.actor = actor
        return await c.handle(r)
    }

    func plan(_ m: HostMessage) throws -> AgentFromPlan {
        XCTAssertNil(m.error, m.error?.message ?? "")
        return try XCTUnwrap(m.result).decode(AgentFromPlan.self)
    }

    func testThePlanOfARunningTerminalClaude() async throws {
        let pid = try terminalClaude()
        let p = try plan(await ask(await core(), .agentFromPlan))
        XCTAssertTrue(p.running); XCTAssertFalse(p.binds)
        XCTAssertEqual(p.source?.pid, pid)
        XCTAssertEqual(p.folder, folder)
        XCTAssertTrue(p.command.first?.hasSuffix("/bin/claude") == true, "\(p.command)")
        XCTAssertEqual(Array(p.command.dropFirst()), ["--remote-control", "gm", "--resume", conv, "--name", "gm"])
        XCTAssertEqual(p.session, "gm")
        XCTAssertTrue(p.carried.contains("FOO")); XCTAssertTrue(p.carried.contains("CLAUDE_CODE_EFFORT"))
        XCTAssertTrue(p.dropped.contains("TERM_PROGRAM")); XCTAssertTrue(p.dropped.contains("SHLVL"))
        XCTAssertEqual(p.remoteSession, "session_X")
        XCTAssertTrue(p.idleNow)
        XCTAssertEqual(p.timeout, 60, "the setting's default")
        XCTAssertEqual(p.fence, "No fence · acts as you")
        XCTAssertFalse(String(decoding: try HostWire.encoder.encode(p), as: UTF8.self).contains("bar"), "no environment value in the plan")
        // The sha does not move with idle.
        try FileManager.default.removeItem(at: root.appendingPathComponent("claude/sessions/\(pid).json"))
        let rec: [String: Any] = ["sessionId": conv, "cwd": folder, "kind": "interactive", "name": "gm", "nameSource": "user", "status": "busy", "bridgeSessionId": "session_X"]
        try JSONSerialization.data(withJSONObject: rec).write(to: root.appendingPathComponent("claude/sessions/\(pid).json"))
        let busy = try plan(await ask(await core(), .agentFromPlan))
        XCTAssertFalse(busy.idleNow)
        XCTAssertEqual(busy.sha, p.sha)
    }

    /// 792 (AD-F1): a terminal Claude at its prompt with a LIVE background child (its run_in_background server): the plan
    /// says idle (from the record's turn state, never its children), and names the child and the background tasks as lost.
    func testAnIdleClaudeWithALiveBackgroundChildIsIdle() async throws {
        let bg = root.appendingPathComponent("bin/claude-bg").path
        let src = bg + ".c"
        try Data(("#include <unistd.h>\n#include <string.h>\nint main(int c, char **v){ if (c > 1 && strcmp(v[1], \"--child\") == 0) { sleep(60); return 0; }"
                  + " if (fork() == 0) { execl(v[0], v[0], \"--child\", (char *)0); _exit(1); } sleep(60); return 0; }\n").utf8).write(to: URL(fileURLWithPath: src))
        let cc = Process(); cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc"); cc.arguments = ["-o", bg, src]; cc.standardError = FileHandle.nullDevice
        try cc.run(); cc.waitUntilExit()
        guard cc.terminationStatus == 0 else { throw XCTSkip("cc failed") }
        try FileManager.default.removeItem(atPath: root.appendingPathComponent("bin/claude").path)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("bin/claude").path, withDestinationPath: bg)
        let pid = try terminalClaude(status: "shell")
        // Its fork and exec can take longer than a moment on a busy runner (a red CI run at 200 ms): up to 3 s.
        for _ in 0..<30 where ChildProgram.of(pid_t(pid)).isEmpty { usleep(100_000) }
        XCTAssertFalse(ChildProgram.of(pid_t(pid)).isEmpty, "the fake has a live background child")
        let p = try plan(await ask(await core(), .agentFromPlan))
        XCTAssertTrue(p.idleNow, "idle by its turn: \(p.idle)")
        XCTAssertTrue(p.lost.contains { $0.contains("background Bash and Monitor tasks") }, "\(p.lost)")
        // The tear-down ends the fake; its child is ended here.
        for k in ChildProgram.of(pid_t(pid)) { kill(k.pid, SIGTERM) }
    }

    func testTheRefusals() async throws {
        try terminalClaude()
        let c = await core()
        func code(_ m: HostMessage) -> HostError.Code? { m.error?.code }
        var m = await ask(c, .agentFromPlan) { $0.noFence = nil }
        XCTAssertEqual(code(m), .unavailable); XCTAssertTrue(m.error!.message.contains("No fence now"), m.error!.message)
        m = await ask(c, .agentFromPlan) { $0.place = "sandbox" }
        XCTAssertEqual(code(m), .unavailable)
        m = await ask(c, .agentFromPlan) { $0.from = "codex:" + self.conv }
        XCTAssertEqual(code(m), .unavailable)
        m = await ask(c, .agentFromPlan) { $0.from = "claude:" + "11111111-0000-4000-8000-00000000000a" }
        XCTAssertEqual(code(m), .notFound, "no such conversation")
        m = await ask(c, .agentFromPlan) { $0.command = ["claude"] }
        XCTAssertEqual(code(m), .usage)
        m = await ask(c, .agentFromPlan) { $0.version = nil }
        XCTAssertEqual(code(m), .version)
        // superadmin from a Claude Code tool shell (rule 5).
        m = await ask(c, .agentFrom, { $0.role = "superadmin" }, actor: RequestActor(claudeCode: true, claudeSession: conv))
        XCTAssertEqual(code(m), .notPermitted); XCTAssertTrue(m.error!.message.contains("a person's decision"), m.error!.message)
        // A plan that changed since.
        m = await ask(c, .agentFrom) { $0.ifPlan = "0000" }
        XCTAssertEqual(code(m), .planChanged)
        XCTAssertTrue(AgentMoveStore(store: store.root).all().isEmpty, "nothing was done")
    }

    func testNowIsRefusedWhenBusy() async throws {
        try terminalClaude(status: "busy")
        let m = await ask(await core(), .agentFrom) { $0.now = true }
        XCTAssertEqual(m.error?.code, .conflict)
        XCTAssertTrue(m.error!.message.contains("isn't idle now"), m.error!.message)
        XCTAssertTrue(AgentMoveStore(store: store.root).all().isEmpty)
    }

    func testTwoHoldersAreRefusedNamingBoth() async throws {
        let a = try terminalClaude(), b = try terminalClaude()
        let m = await ask(await core(), .agentFromPlan)
        XCTAssertEqual(m.error?.code, .conflict)
        XCTAssertTrue(m.error!.message.contains("pid \(a)") && m.error!.message.contains("pid \(b)"), m.error!.message)
    }

    func testAConversationNothingHoldsIsAPlainStartFromItsTranscript() async throws {
        let dir = root.appendingPathComponent("claude/projects/" + MacPlace.claudeProjectFolderName(folder))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let line = "{\"type\":\"user\",\"cwd\":\"\(folder)\",\"message\":{\"content\":\"hello\"}}\n{\"type\":\"custom-title\",\"customTitle\":\"gm\"}\n"
        try Data(line.utf8).write(to: dir.appendingPathComponent(conv + ".jsonl"))
        let p = try plan(await ask(await core(), .agentFromPlan))
        XCTAssertFalse(p.running)
        XCTAssertNil(p.source)
        XCTAssertEqual(p.folder, folder)
        XCTAssertEqual(p.command, ["claude", "--resume", conv, "--name", "gm"])
        XCTAssertTrue(p.carried.isEmpty)
    }

    /// 805 (D-F20): a move is kept by default — `--no-keep` opts out; the plan says so either way.
    func testTheMoveIsKeptByDefaultAndNoKeepOptsOut() async throws {
        try terminalClaude()
        let c = await core()
        let p = try plan(await ask(c, .agentFromPlan))
        XCTAssertTrue(p.keep, "kept by default")
        XCTAssertNil(p.keepRefused)
        let off = try plan(await ask(c, .agentFromPlan) { $0.keep = false })
        XCTAssertFalse(off.keep)
        XCTAssertNil(off.keepRefused)
        XCTAssertNotEqual(off.sha, p.sha, "the keep is part of what the move does")
        let asked = try plan(await ask(c, .agentFromPlan) { $0.keep = true })
        XCTAssertTrue(asked.keep)
        XCTAssertEqual(asked.sha, p.sha, "--keep and the default are the same move for you")
    }

    /// 805 (D-F20): who may keep it is rule 2's ceiling. Below it the default falls back to an unkept move, said with who
    /// may keep it; `--keep` itself is refused (nothing done); `--no-keep` is never refused.
    func testACallerBelowTheCeilingGetsAnUnkeptMoveWithTheRefusal() {
        let bypass = ["claude", "--dangerously-skip-permissions", "--resume", conv]
        let below: [Acting] = [.agent(workspace: "t", name: "mira", trusted: false), .claudeCode(conv)]
        for who in below {
            let d = AgentFromPlan.keepDecision(asked: nil, who: who, agent: "gm", bypass: MacPlace.bypassesPermissions(bypass), agentsActAsYou: false)
            XCTAssertFalse(d.keep, "\(who)")
            XCTAssertTrue(d.refusal?.contains("may not keep gm") == true, d.refusal ?? "")
            XCTAssertTrue(d.refusal?.contains("only you, an agent that runs as you, or a trusted agent (superadmin) may keep it") == true, d.refusal ?? "")
            XCTAssertEqual(AgentFromPlan.keepDecision(asked: false, who: who, agent: "gm", bypass: true, agentsActAsYou: false).keep, false)
            XCTAssertNil(AgentFromPlan.keepDecision(asked: false, who: who, agent: "gm", bypass: true, agentsActAsYou: false).refusal)
        }
        for who in [Acting.you, .agent(workspace: "t", name: "diag", trusted: true)] {
            let d = AgentFromPlan.keepDecision(asked: nil, who: who, agent: "gm", bypass: true, agentsActAsYou: false)
            XCTAssertTrue(d.keep, "\(who)"); XCTAssertNil(d.refusal)
        }
        // An agent that runs as you keeps it only while trust.agents_act_as_you is on.
        XCTAssertTrue(AgentFromPlan.keepDecision(asked: nil, who: .runsAsYou("gm"), agent: "gm", bypass: true, agentsActAsYou: true).keep)
        XCTAssertFalse(AgentFromPlan.keepDecision(asked: nil, who: .runsAsYou("gm"), agent: "gm", bypass: true, agentsActAsYou: false).keep)
        // The same ceiling as `--keep` on any session (`ActingFor.keepRefusal`).
        for who in below + [.you] {
            XCTAssertEqual(AgentFromPlan.keepDecision(asked: nil, who: who, agent: "gm", bypass: false, agentsActAsYou: false).refusal,
                           ActingFor.keepRefusal(who, agent: "gm", fenced: false, bypass: false, agentsActAsYou: false))
        }
    }

    /// 805 (D-F20): through the daemon — a request made as an untrusted agent below the ceiling plans an UNKEPT move that says
    /// so in its notes, and an explicit `--keep` from it is refused with the same words, nothing done.
    func testThePlanBelowTheCeilingIsUnkeptAndAskedKeepIsRefused() async throws {
        try terminalClaude()
        // trust.agents_act_as_you off, in a scratch config of this test's own (the store and projects folder scratch too).
        let config = root.appendingPathComponent("config")
        try FileManager.default.createDirectory(at: config.appendingPathComponent("doz"), withIntermediateDirectories: true)
        try Data("[store]\npath = \"\(store.root.path)\"\n\n[defaults]\nprojects_dir = \"\(root.appendingPathComponent("projects").path)\"\n\n[trust]\nagents_act_as_you = false\n".utf8)
            .write(to: config.appendingPathComponent("doz/doz.toml"))
        let was = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        setenv("XDG_CONFIG_HOME", config.path, 1)
        defer { if let was { setenv("XDG_CONFIG_HOME", was, 1) } else { unsetenv("XDG_CONFIG_HOME") } }
        let c = await core()
        XCTAssertFalse(c.agentsActAsYou, "the scratch config is read")
        let other = RequestActor(claudeCode: true, claudeSession: "11111111-0000-4000-8000-00000000000b")
        let p = try plan(await ask(c, .agentFromPlan, { _ in }, actor: other))
        XCTAssertFalse(p.keep)
        XCTAssertTrue(p.keepRefused?.contains("may not keep gm") == true, p.keepRefused ?? "")
        XCTAssertTrue(p.notes.contains { $0.hasPrefix("it is moved but not kept running: ") }, "\(p.notes)")
        let m = await ask(c, .agentFrom, { $0.keep = true }, actor: other)
        XCTAssertEqual(m.error?.code, .notPermitted, m.error?.message ?? "")
        XCTAssertTrue(AgentMoveStore(store: store.root).all().isEmpty, "nothing was done")
    }
}
