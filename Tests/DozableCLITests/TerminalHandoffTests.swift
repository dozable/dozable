import Darwin
import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost
import DozableKit

/// 861 — the terminal handoff: what a terminal's app hands a held program, checked; the one prompt; the file; the runner.
final class TerminalHandoffTests: XCTestCase {
    private var root: URL!
    /// The handoff's PATH folder: one that is there, yours, writable by no one else.
    private var bin: String!

    override func setUpWithError() throws {
        let r = URL(fileURLWithPath: "/tmp/dzth-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: realpath(r.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? r.path)
        chmod(root.path, 0o755)
        bin = root.appendingPathComponent("bin").path
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        chmod(bin, 0o755)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func deck(_ env: [String: String] = ["DECKOSAURUS": "1", "DECKOSAURUS_SOCKET": "/s/agent.sock", "DECKOSAURUS_HOSTED": "1"],
                      prompt: String? = "You are in a deck.", argv: [String] = ["--model", "opus"]) -> TerminalHandoff {
        TerminalHandoff(label: "Some App · workspace \"w\"", env: env, path: [bin], prompt: prompt,
                        promptInjectedVariable: "DECKOSAURUS_CONTEXT_INJECTED", argv: argv, connected: false, session: "w-claude")
    }

    // MARK: checked

    func testAWellFormedHandoffIsTaken() throws {
        XCTAssertEqual(try deck().validated(), deck())
        let json = #"{"v":1,"label":"x","env":{"A_B":"1"},"path":["/usr/bin"],"prompt":"hi\nthere","argv":[],"connected":true}"#
        let h = try TerminalHandoff.parse(Data(json.utf8))
        XCTAssertEqual(h.env, ["A_B": "1"])
        XCTAssertEqual(h.prompt, "hi\nthere")
        XCTAssertEqual(h.names, ["A_B"])
    }

    func testEveryNameTheSessionIsBuiltFromIsRefused() {
        for n in ["PATH", "HOME", "SHELL", "USER", "TMPDIR", "SSH_AUTH_SOCK", "DOZ_STORE", "AGENT_HOST_HANDOFF", "AGENT_HOST_HANDOFF_FILE",
                  "XDG_CONFIG_HOME", "DYLD_INSERT_LIBRARIES", "LD_PRELOAD", "CLAUDECODE", "CLAUDE_CODE_X", "ANTHROPIC_API_KEY",
                  "NODE_OPTIONS", "BASH_ENV", "ZDOTDIR", "HTTPS_PROXY", "LC_ALL",
                  // 861 review: what runs code or chooses what runs
                  "GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_CONFIG_PARAMETERS", "GIT_ASKPASS", "SSH_ASKPASS",
                  "SUDO_ASKPASS", "PAGER", "GIT_PAGER", "MANPAGER", "LESSOPEN", "PYTHONHOME", "PYTHONPATH", "PYTHONSTARTUP", "NODE_PATH",
                  "PERL5LIB", "PERL5OPT", "RUBYLIB", "RUBYOPT", "GEM_HOME", "GEM_PATH", "JAVA_TOOL_OPTIONS", "_JAVA_OPTIONS", "SHELLOPTS",
                  "BASHOPTS", "CDPATH", "FPATH", "RUSTC_WRAPPER", "CC", "CXX", "EDITOR", "VISUAL",
                  "lower", "1X", "A-B", ""] {
            XCTAssertNotNil(TerminalHandoff.refusal(name: n), n)
            XCTAssertThrowsError(try deck([n: "x"]).validated(), n)
        }
        XCTAssertNil(TerminalHandoff.refusal(name: "DECKOSAURUS_SOCKET"))
        XCTAssertNil(TerminalHandoff.refusal(name: "GITHUB_TOKEN_HINT"), "a denylist, not an allowlist")
    }

    /// 861 review: a PATH entry is a folder that is there (no link), yours or root's, writable by no one else.
    func testPathEntriesAreRealFoldersNoOneElseWrites() throws {
        func refused(_ p: String) -> Bool { var h = deck(); h.path = [p]; return (try? h.validated()) == nil }
        XCTAssertFalse(refused(bin))
        XCTAssertFalse(refused("/usr/bin"), "root's")
        XCTAssertTrue(refused(root.appendingPathComponent("none").path), "not there")
        let file = root.appendingPathComponent("file").path
        FileManager.default.createFile(atPath: file, contents: Data())
        XCTAssertTrue(refused(file), "not a folder")
        let link = root.appendingPathComponent("binlink").path
        symlink(bin, link)
        XCTAssertTrue(refused(link), "a link")
        let open = root.appendingPathComponent("open").path
        try FileManager.default.createDirectory(atPath: open, withIntermediateDirectories: true)
        for mode: mode_t in [0o775, 0o757, 0o1777] {
            chmod(open, mode)
            XCTAssertTrue(refused(open), String(mode, radix: 8))
        }
        XCTAssertTrue(refused("/private/tmp"), "writable by everyone")
        // The file read back is checked again: a folder that became writable by others is refused then too.
        let folder = root.appendingPathComponent("mac-sessions")
        try TerminalHandoffFile.write(deck(), sessionsFolder: folder, session: "w-claude")
        chmod(bin, 0o777)
        XCTAssertNil(TerminalHandoffFile.read(sessionsFolder: folder, session: "w-claude"))
        chmod(bin, 0o755)
    }

    func testValuesSizesPathsAndArgvAreChecked() {
        XCTAssertThrowsError(try deck(["A": "x\u{1B}[2J"]).validated(), "an escape in a value")
        XCTAssertThrowsError(try deck(["A": String(repeating: "x", count: 5000)]).validated())
        var many: [String: String] = [:]
        for i in 0...TerminalHandoff.maximumVariables { many["V\(i)"] = "1" }
        XCTAssertThrowsError(try deck(many).validated())
        var h = deck(); h.path = ["relative"]; XCTAssertThrowsError(try h.validated())
        h = deck(); h.path = ["/a:/b"]; XCTAssertThrowsError(try h.validated())
        h = deck(); h.path = ["/a/../b"]; XCTAssertThrowsError(try h.validated())
        XCTAssertThrowsError(try deck(argv: ["--dangerously-skip-permissions"]).validated(), "only --model")
        XCTAssertThrowsError(try deck(argv: ["--settings", "/x"]).validated())
        XCTAssertThrowsError(try deck(argv: ["--model", "--x"]).validated())
        XCTAssertThrowsError(try deck(prompt: String(repeating: "x", count: TerminalHandoff.maximumPrompt + 1)).validated())
        h = deck(); h.v = 2; XCTAssertThrowsError(try h.validated())
        h = deck(); h.label = "a\nb"; XCTAssertThrowsError(try h.validated())
        h = deck(); h.promptInjectedVariable = "PATH"; XCTAssertThrowsError(try h.validated())
        XCTAssertThrowsError(try TerminalHandoff.parse(Data("not json".utf8)))
        XCTAssertThrowsError(try TerminalHandoff.parse(Data(repeating: 32, count: TerminalHandoff.maximumOutput + 1)))
    }

    // MARK: applied

    func testTheEnvironmentLayer_afterTheAllowlist_beforeThePersons() throws {
        let h = deck()
        let host = ["HOME": "/Users/x", "USER": "x", "PATH": "/evil"]
        let env = try MacSessionsEnvironment.build(host: host, path: "/usr/bin:/bin", extra: ["DECKOSAURUS": "mine"],
                                                   handoff: h.environment(file: "/store/h.json", injected: true))
        XCTAssertEqual(env["DECKOSAURUS_SOCKET"], "/s/agent.sock")
        XCTAssertEqual(env["DECKOSAURUS"], "mine", "a person's -e wins")
        XCTAssertEqual(env["AGENT_HOST_HANDOFF_FILE"], "/store/h.json")
        XCTAssertEqual(env["DECKOSAURUS_CONTEXT_INJECTED"], "1")
        XCTAssertEqual(env["PATH"], "/usr/bin:/bin")
        XCTAssertNil(h.environment(file: nil, injected: false)["DECKOSAURUS_CONTEXT_INJECTED"], "set only when the prompt went in")
        XCTAssertThrowsError(try MacSessionsEnvironment.build(host: host, path: "/p", handoff: ["PATH": "/x"]))
        XCTAssertEqual(h.prependPath("/usr/bin:\(bin!):/bin"), "\(bin!):/usr/bin:/bin")
    }

    func testTheModel_onlyForClaude_onlyWithoutItsOwn() {
        let h = deck()
        XCTAssertEqual(h.addModel(["claude"]), ["claude", "--model", "opus"])
        XCTAssertEqual(h.addModel(["claude", "--model", "haiku"]), ["claude", "--model", "haiku"])
        XCTAssertEqual(h.addModel(["claude", "--model=haiku"]), ["claude", "--model=haiku"])
        XCTAssertEqual(h.addModel(["claude", "mcp", "list"]), ["claude", "mcp", "list"])
        XCTAssertEqual(h.addModel(["agy"]), ["agy"])
        XCTAssertEqual(h.addModel(["env", "A=1", "claude", "-c"]), ["env", "A=1", "claude", "--model", "opus", "-c"])
    }

    func testTheOnePrompt() {
        let facts = MacAgentPrompt.firstLine + "\n- x"
        var o = MacAgentPrompt.argv(["claude", "--name", "s"], facts: nil, hostPrompt: "DECK")
        XCTAssertEqual(o.argv, ["claude", "--append-system-prompt", "DECK", "--name", "s"])
        XCTAssertTrue(o.injected)
        o = MacAgentPrompt.argv(["claude", "--append-system-prompt", "mine"], facts: facts, hostPrompt: "DECK")
        XCTAssertEqual(o.argv, ["claude", "--append-system-prompt", facts + "\n\nDECK\n\nmine"], "facts, the handoff's, the person's — ONE")
        XCTAssertEqual(o.argv.filter { $0 == "--append-system-prompt" }.count, 1)
        for refused in [["claude", "--system-prompt", "x"], ["claude", "--append-system-prompt-file", "/f"], ["claude", "mcp", "list"], ["agy"]] {
            o = MacAgentPrompt.argv(refused, facts: facts, hostPrompt: "DECK")
            XCTAssertEqual(o.argv, refused)
            XCTAssertFalse(o.injected, "\(refused)")
        }
        o = MacAgentPrompt.argv(["claude", "--append-system-prompt", "DECK"], facts: nil, hostPrompt: "DECK")
        XCTAssertEqual(o.argv, ["claude", "--append-system-prompt", "DECK"], "a restart's own copy is not doubled")
    }

    func testMacHandoffArgv_noHandoffIsUnchanged() {
        XCTAssertEqual(HostCore.macHandoffArgv(["agy"], workdir: "/w", handoff: deck()).argv, ["agy"])
        XCTAssertFalse(HostCore.macHandoffArgv(["agy"], workdir: "/w", handoff: deck()).injected)
        let o = HostCore.macHandoffArgv(["claude"], workdir: "/w", handoff: deck())
        XCTAssertEqual(o.argv?.first, "claude")
        XCTAssertEqual(o.argv?.filter { $0 == "--append-system-prompt" }.count, 1)
        XCTAssertTrue(o.argv?.contains { $0.contains("You are in a deck.") } == true)
        XCTAssertTrue(o.injected)
        XCTAssertTrue(o.argv?.contains("--model") == true)
    }

    // MARK: the file and the record

    func testTheFile_0600InA0700Folder_readBackChecked() throws {
        let folder = root.appendingPathComponent("mac-sessions")
        try TerminalHandoffFile.write(deck(), sessionsFolder: folder, session: "w-claude")
        let p = TerminalHandoffFile.path(folder, session: "w-claude")
        let a = try FileManager.default.attributesOfItem(atPath: p)
        XCTAssertEqual((a[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let d = try FileManager.default.attributesOfItem(atPath: TerminalHandoffFile.folder(folder))
        XCTAssertEqual((d[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(TerminalHandoffFile.read(sessionsFolder: folder, session: "w-claude"), deck())
        XCTAssertThrowsError(try TerminalHandoffFile.write(deck(), sessionsFolder: folder, session: "../x"))
        // A file changed into something the daemon would refuse is not read back.
        try #"{"v":1,"label":"x","env":{"PATH":"/evil"}}"#.write(toFile: p, atomically: true, encoding: .utf8)
        XCTAssertNil(TerminalHandoffFile.read(sessionsFolder: folder, session: "w-claude"))
        TerminalHandoffFile.remove(sessionsFolder: folder, session: "w-claude")
        XCTAssertFalse(FileManager.default.fileExists(atPath: p))
    }

    func testTheRecordKeepsNamesNeverValues() throws {
        let ref = MacHandoffRef(deck(["DECKOSAURUS_SOCKET": "/very/secret/value"]))
        let json = String(decoding: try JSONEncoder().encode(ref), as: UTF8.self)
        XCTAssertTrue(json.contains("DECKOSAURUS_SOCKET"))
        XCTAssertFalse(json.contains("/very/secret/value"))
        XCTAssertFalse(json.contains("You are in a deck"))
        // An older record decodes with no handoff.
        let old = #"{"argv":["claude"],"workdir":"/w","openedAt":0}"#
        XCTAssertNil(try JSONDecoder().decode(MacSessionRecord.self, from: Data(old.utf8)).handoff)
    }

    func testTheProtocolStep() {
        XCTAssertEqual(HostProtocol.handoffVersion, 6)
        XCTAssertGreaterThanOrEqual(HostProtocol.accepted, HostProtocol.handoffVersion)
        var r = HostRequest(.openSession, name: MacPlace.name)
        r.v = HostProtocol.handoffVersion
        XCTAssertNil(HostProtocol.refusal(r))
    }

    // MARK: the runner

    private func script(_ name: String, _ body: String, mode: Int = 0o755) throws -> String {
        let p = root.appendingPathComponent(name).path
        try ("#!/bin/sh\n" + body + "\n").write(toFile: p, atomically: true, encoding: .utf8)
        chmod(p, mode_t(mode))
        return p
    }

    func testTheExecutableIsChecked() throws {
        XCTAssertNil(TerminalHandoffRunner.executable([:]).path)
        XCTAssertNil(TerminalHandoffRunner.executable([:]).why, "no variable: nothing said")
        XCTAssertNotNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": "relative"]).why)
        XCTAssertNotNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": root.path + "/none"]).why)
        let ok = try script("ok", "exit 0")
        XCTAssertEqual(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": ok]).path, ok)
        let ww = try script("ww", "exit 0", mode: 0o777)
        chmod(ww, 0o777)
        XCTAssertNotNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": ww]).why, "writable by others")
        let noexec = try script("nx", "exit 0", mode: 0o644)
        XCTAssertNotNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": noexec]).why)
        let link = root.appendingPathComponent("link").path
        symlink(ok, link)
        XCTAssertNotNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": link]).why, "a link is not run")
        // 861 review: its folder — writable by others and not sticky, the program could be swapped.
        let shared = root.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let inShared = shared.appendingPathComponent("h").path
        try "#!/bin/sh\nexit 0\n".write(toFile: inShared, atomically: true, encoding: .utf8)
        chmod(inShared, 0o755)
        for mode: mode_t in [0o777, 0o775] {
            chmod(shared.path, mode)
            XCTAssertNotNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": inShared]).why, String(mode, radix: 8))
        }
        chmod(shared.path, 0o1777)
        XCTAssertNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": inShared]).why, "sticky: only its owner replaces it")
        chmod(shared.path, 0o755)
        XCTAssertNil(TerminalHandoffRunner.executable(["AGENT_HOST_HANDOFF": inShared]).why)
    }

    func testTheRunnerPassesArgvAndParses() throws {
        let log = root.appendingPathComponent("args").path
        let exe = try script("h", """
            printf '%s\\n' "$@" > '\(log)'
            read x && exit 9
            printf '{"v":1,"label":"L","env":{"DECKOSAURUS":"1"},"argv":["--model","opus"]}'
            """)
        guard case .handoff(let h) = TerminalHandoffRunner.prepare(exe, session: "s", program: "claude", folder: "/w", args: ["--x", "a b"]) else {
            return XCTFail("a handoff")
        }
        XCTAssertEqual(h.label, "L")
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8),
                       "prepare\n--session\ns\n--program\nclaude\n--folder\n/w\n--\n--x\na b\n", "argv only, never a shell; stdin /dev/null")
        guard case .handoff = TerminalHandoffRunner.connect(exe, session: "s", pid: 42) else { return XCTFail() }
        XCTAssertTrue(try String(contentsOfFile: log, encoding: .utf8).hasPrefix("connect\n--session\ns\n--pid\n42\n"))
    }

    func testTheRunnersFailures() throws {
        let fails = try script("f", "echo 'not in one of its terminals' >&2; exit 1")
        XCTAssertEqual(TerminalHandoffRunner.run(fails, []), .failed("not in one of its terminals"))
        let bad = try script("b", #"printf '{"v":1,"label":"x","env":{"PATH":"/evil"}}'"#)
        guard case .failed(let why) = TerminalHandoffRunner.run(bad, []) else { return XCTFail() }
        XCTAssertTrue(why.contains("PATH"), why)
        let big = try script("g", "head -c 70000 /dev/zero | tr '\\\\0' x")
        guard case .failed(let w2) = TerminalHandoffRunner.run(big, []) else { return XCTFail() }
        XCTAssertTrue(w2.contains("KiB"), w2)
        let slow = try script("s", "sleep 30")
        let t0 = Date()
        guard case .failed(let w3) = TerminalHandoffRunner.run(slow, []) else { return XCTFail() }
        XCTAssertTrue(w3.contains("longer"), w3)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 8)
    }

    /// 861 review: what it leaves running holding its output open is killed with it, and an answer not read to its end
    /// is a failure — never a handoff.
    func testTheRunnerKillsItsWholeGroup() throws {
        let pgFile = root.appendingPathComponent("pg").path
        let lingers = try script("l", """
            echo $$ > '\(pgFile)'
            (sleep 30; echo late) &
            printf '{"v":1,"label":"L","env":{}}'
            exit 0
            """)
        let t0 = Date()
        guard case .failed(let why) = TerminalHandoffRunner.run(lingers, []) else { return XCTFail("output not read to its end") }
        XCTAssertTrue(why.contains("longer"), why)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 8)
        let pg = pid_t((try String(contentsOfFile: pgFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(pg, 1)
        // The group is gone (launchd reaps what was reparented to it).
        var gone = false
        for _ in 0..<100 { if kill(-pg, 0) != 0, errno == ESRCH { gone = true; break }; usleep(20_000) }
        XCTAssertTrue(gone, "its process group was killed")
        // A program that answers and exits is still a handoff, its group cleaned up.
        let ok = try script("o", #"printf '{"v":1,"label":"L","env":{}}'"#)
        guard case .handoff = TerminalHandoffRunner.run(ok, []) else { return XCTFail() }
    }

    // MARK: never a failed start (861 review)

    func testABadHandoffOrFileNeverFailsTheStart() {
        var wrote = 0
        var t = HostCore.takeHandoff(deck()) { _ in wrote += 1 }
        XCTAssertEqual(t.handoff, deck())
        XCTAssertNil(t.note)
        XCTAssertEqual(wrote, 1)
        t = HostCore.takeHandoff(deck(["PATH": "/evil"])) { _ in wrote += 1 }
        XCTAssertNil(t.handoff)
        XCTAssertTrue(t.note?.contains("runs without it") == true, t.note ?? "")
        XCTAssertEqual(wrote, 1, "a refused handoff writes no file")
        t = HostCore.takeHandoff(deck()) { _ in throw HostError(.failed, "disk full") }
        XCTAssertNil(t.handoff, "a file not written: without it (no AGENT_HOST_HANDOFF_FILE, no record)")
        XCTAssertTrue(t.note?.contains("could not be written") == true && t.note?.contains("disk full") == true, t.note ?? "")
    }

    /// 861 review: an open records exactly its own handoff (none when it brought none); a restart keeps the session's.
    func testAnOpenRecordsItsOwnHandoffARestartKeeps() {
        let old = MacHandoffRef(deck())
        var mine = MacHandoffRef(deck(["OTHER_APP": "1"]))
        mine.label = "Other"
        XCTAssertNil(MacSessions.handoffRecord(.set(nil), fenced: false, previous: old), "a plain re-open drops the old one")
        XCTAssertEqual(MacSessions.handoffRecord(.set(mine), fenced: false, previous: old), mine)
        XCTAssertEqual(MacSessions.handoffRecord(.preserve, fenced: false, previous: old), old)
        XCTAssertNil(MacSessions.handoffRecord(.preserve, fenced: true, previous: old), "never fenced")
    }

    /// 915: what the RUNNING program started with — an open with a handoff, one without, a restart that could not read
    /// its file back (the record keeps the handoff, the program has none), and a record from before 915.
    func testStartedWithHandoffIsTheRunningProgramsFact() throws {
        let ref = MacHandoffRef(deck())
        var rec = MacSessionRecord(argv: ["claude"], workdir: "/w", openedAt: Date())
        XCTAssertFalse(rec.startedWithHandoff, "opened without")
        rec.handoff = ref; rec.handoffApplied = true
        XCTAssertTrue(rec.startedWithHandoff, "opened (or Ctrl-] r) with")
        rec.handoffApplied = false
        XCTAssertFalse(rec.startedWithHandoff, "restarted without its file: the record keeps the name, the program has none")
        rec.handoffApplied = nil
        XCTAssertTrue(rec.startedWithHandoff, "a record from before reads its handoff")
        let old = #"{"argv":["claude"],"workdir":"/w","openedAt":0}"#
        XCTAssertFalse(try JSONDecoder().decode(MacSessionRecord.self, from: Data(old.utf8)).startedWithHandoff)
        // The rows: `sessions ls --json` and `sessions watch` carry it.
        var row = try JSONDecoder().decode(SessionRow.self, from: Data(#"{"name":"s","clients":0,"command":"claude","ended":false,"pid":42}"#.utf8))
        rec.handoffApplied = false
        MacSessions.fill(&row, rec)
        XCTAssertEqual(row.startedWithHandoff, false)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains(#""startedWithHandoff":false"#))
        XCTAssertEqual(SessionWatchRow(row).startedWithHandoff, false)
        rec.handoffApplied = true
        MacSessions.fill(&row, rec)
        let w = SessionWatchRow(row)
        XCTAssertEqual(w.startedWithHandoff, true)
        XCTAssertFalse(w.same(as: SessionWatchRow(name: "s", pid: 42, ended: false, startedWithHandoff: false)), "a change a watcher is sent")
    }

    /// 915: an attach from a terminal that hands off connects a session that started without one too — but carries no
    /// answer, so the daemon never makes it look handed off and the next attach says "started without" again.
    func testAnAttachConnectsASessionThatStartedWithoutButCarriesNothing() throws {
        var row = try JSONDecoder().decode(SessionRow.self, from: Data(#"{"name":"s","clients":0,"command":"claude","ended":false,"pid":42}"#.utf8))
        XCTAssertEqual(HoldHandoff.attachPlan(row), .connectOnly, "no handoff at all")
        row.handoff = MacHandoffRef(deck())
        row.startedWithHandoff = false
        XCTAssertEqual(HoldHandoff.attachPlan(row), .connectOnly, "the record names one the program never got")
        row.startedWithHandoff = true
        XCTAssertEqual(HoldHandoff.attachPlan(row), .connectAndCarry)
        row.startedWithHandoff = nil
        XCTAssertEqual(HoldHandoff.attachPlan(row), .connectAndCarry, "an older daemon: its handoff decides, as before")
    }

    /// 916: `doz hold --restart-connected` restarts only an agent's unfenced session whose running program started without
    /// a handoff (or one not running), and only from a terminal that hands off; otherwise it attaches and says why.
    func testRestartConnectedRestartsOnlyASessionThatStartedWithout() throws {
        var row = try JSONDecoder().decode(SessionRow.self, from: Data(#"{"name":"s","clients":0,"command":"claude","argv":["claude","--name","s"],"ended":false,"pid":42}"#.utf8))
        row.startedWithHandoff = false
        XCTAssertEqual(HoldHandoff.restartConnectedPlan(row: row, handsOff: true), .restart)
        guard case .attachOnly = HoldHandoff.restartConnectedPlan(row: row, handsOff: false) else { return XCTFail("no handoff here: attach only") }
        guard case .attachOnly = HoldHandoff.restartConnectedPlan(row: nil, handsOff: true) else { return XCTFail("not listed") }
        row.startedWithHandoff = true
        XCTAssertEqual(HoldHandoff.restartConnectedPlan(row: row, handsOff: true), .attachOnly("it already started with a terminal's handoff"))
        row.ended = true
        XCTAssertEqual(HoldHandoff.restartConnectedPlan(row: row, handsOff: true), .restart, "not running: restarted connected")
        row.ended = false
        row.startedWithHandoff = false
        row.fenced = true
        XCTAssertEqual(HoldHandoff.restartConnectedPlan(row: row, handsOff: true), .attachOnly("a fenced session never takes a terminal's handoff"))
        row.fenced = nil
        row.argv = ["/bin/zsh", "-l"]
        XCTAssertEqual(HoldHandoff.restartConnectedPlan(row: row, handsOff: true), .attachOnly("its program takes no terminal's handoff"))
    }

    /// 916: `doz hold --list --json` rows carry `startedWithHandoff`, from the daemon's row.
    func testHoldListRowsCarryStartedWithHandoff() throws {
        var row = try JSONDecoder().decode(SessionRow.self, from: Data(#"{"name":"s","clients":0,"command":"claude","ended":false}"#.utf8))
        row.startedWithHandoff = false
        XCTAssertEqual(HoldSessionFact(row).startedWithHandoff, false)
        let json = String(decoding: try JSONEncoder().encode(HoldListRow(session: "s", state: "running", owner: "hold", command: ["claude"],
                                                                         source: nil, startedWithHandoff: false)), as: UTF8.self)
        XCTAssertTrue(json.contains(#""startedWithHandoff":false"#), json)
    }

    func testWhichProgramsAskForAHandoff() {
        XCTAssertEqual(TerminalHandoffRunner.handoffProgram(["claude", "--name", "s"]), "claude")
        XCTAssertEqual(TerminalHandoffRunner.handoffProgram(["/opt/bin/agy"]), "agy")
        XCTAssertEqual(TerminalHandoffRunner.handoffProgram(["env", "A=1", "codex"]), "codex")
        XCTAssertNil(TerminalHandoffRunner.handoffProgram(["/bin/zsh", "-l"]))
        XCTAssertEqual(TerminalHandoffRunner.programArgs(["env", "A=1", "claude", "--model", "x"]), ["--model", "x"])
    }

    func testARestartCarriesTheHandoffAndFallsBackForAnOlderDaemon() throws {
        defer { AttachHandoff.restart = nil; AttachHandoff.afterRestart = nil }
        var connected = 0
        AttachHandoff.restart = { self.deck() }
        AttachHandoff.afterRestart = { connected += 1 }
        var r = HostRequest(.sessionRestart, name: MacPlace.name)
        r.session = "w-claude"
        var sent: [HostRequest] = []
        _ = try AttachHandoff.sendRestart(r) { sent.append($0); return HostMessage.failure(HostError(.version, "old")) }
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[0].v, HostProtocol.handoffVersion)
        XCTAssertNotNil(sent[0].terminalHandoff)
        XCTAssertNil(sent[1].terminalHandoff, "retried without")
        XCTAssertEqual(connected, 0)
        sent = []
        _ = try AttachHandoff.sendRestart(r) { sent.append($0); return HostMessage.success(.null) }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(connected, 1, "the new program is connected")
        var end = HostRequest(.sessionEnd, name: MacPlace.name); end.session = "w-claude"
        sent = []
        _ = try AttachHandoff.sendRestart(end) { sent.append($0); return HostMessage.success(.null) }
        XCTAssertNil(sent[0].terminalHandoff, "only a restart")
    }

    // MARK: the re-attach hint

    func testConnectCarriesTheReattachHintInItsEnvironment() throws {
        let env = TerminalHandoffRunner.reattachEnvironment(
            ["PATH": "/usr/bin", "DOZ_STORE": "/s/store", "XDG_CONFIG_HOME": "/s/config", "SECRET": "x",
             "AGENT_HOST_REATTACH": "/evil"],
            executable: "/opt/homebrew/opt/doz/libexec/doz/doz")
        XCTAssertEqual(env["AGENT_HOST_REATTACH"], "/opt/homebrew/opt/doz/libexec/doz/doz")
        XCTAssertEqual(env["AGENT_HOST_REATTACH_ENV"], "DOZ_STORE=/s/store\nXDG_CONFIG_HOME=/s/config")
        XCTAssertEqual(env["SECRET"], "x", "the program's environment is otherwise the terminal's, as before")
        // Only absolute values; nothing when neither is set.
        let bare = TerminalHandoffRunner.reattachEnvironment(["DOZ_STORE": "relative", "XDG_CONFIG_HOME": "/a\nB=c"], executable: "/d/doz")
        XCTAssertEqual(bare["AGENT_HOST_REATTACH"], "/d/doz")
        XCTAssertNil(bare["AGENT_HOST_REATTACH_ENV"])
        // No absolute program: no hint at all (and never one passed through from the terminal).
        let none = TerminalHandoffRunner.reattachEnvironment(["AGENT_HOST_REATTACH": "/evil", "AGENT_HOST_REATTACH_ENV": "X=/y"], executable: "doz")
        XCTAssertNil(none["AGENT_HOST_REATTACH"])
        XCTAssertNil(none["AGENT_HOST_REATTACH_ENV"])
        // The real connect: the handoff program sees it; prepare does not.
        let log = root.appendingPathComponent("env").path
        let exe = try script("e", """
            printf '%s|%s\\n' "$AGENT_HOST_REATTACH" "${AGENT_HOST_REATTACH_ENV:-}" >> '\(log)'
            printf '{"v":1,"label":"L","env":{}}'
            """)
        _ = TerminalHandoffRunner.connect(exe, session: "s", pid: 42, environment: ["DOZ_STORE": "/st"], executable: "/d/doz")
        _ = TerminalHandoffRunner.prepare(exe, session: "s", program: "claude", folder: "/w", args: [], environment: ["DOZ_STORE": "/st"])
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "/d/doz|DOZ_STORE=/st\n|\n")
    }
}
