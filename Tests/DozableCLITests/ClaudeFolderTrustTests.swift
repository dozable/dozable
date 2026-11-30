import Darwin
import XCTest
@testable import DozableHost

/// 792: pre-trust — the ONE key `projects[<folder>].hasTrustDialogAccepted` written into a scratch `.claude.json` (never the
/// real one: a guarded run reaches only `DOZ_TEST_CLAUDE_JSON`), everything else kept, atomically; and the answer verb's
/// rule: only the answer to the question the screen shows.
final class ClaudeFolderTrustTests: XCTestCase {
    var dir: URL!
    var file: String { dir.appendingPathComponent(".claude.json").path }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("claudetrust-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    let original = """
    {
      "numStartups": 412,
      "theme": "dark",
      "oauthAccount": {"emailAddress": "someone@example.com", "organizationUuid": "0000"},
      "tipsHistory": {"new-user-warmup": 7, "memory-command": 0},
      "ratio": 0.125,
      "big": 9007199254740993,
      "nothing": null,
      "flags": [true, false, "x", 1.5, {"deep": ["é", "😀", "a/b"]}],
      "projects": {
        "/Users/someone/work/old": {"allowedTools": ["Bash"], "hasTrustDialogAccepted": true, "lastCost": 1.75},
        "/Users/someone/work/x": {"allowedTools": [], "history": [{"display": "hi"}], "hasTrustDialogAccepted": false}
      }
    }
    """

    func object(_ path: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? NSDictionary)
    }

    func testOnlyTheOneKeyIsWrittenAndEverythingElseIsKept() throws {
        try original.write(toFile: file, atomically: true, encoding: .utf8)
        chmod(file, 0o600)
        var before = stat()
        lstat(file, &before)
        let was = try object(file)
        XCTAssertEqual(ClaudeFolderTrust.preTrust(folder: "/Users/someone/work/x", file: file), .written)
        let now = try object(file)
        // Every key but the one: equal as JSON (values and types).
        let wasM = was.mutableCopy() as! NSMutableDictionary, nowM = now.mutableCopy() as! NSMutableDictionary
        let wasP = (wasM["projects"] as! NSDictionary).mutableCopy() as! NSMutableDictionary
        let nowP = (nowM["projects"] as! NSDictionary).mutableCopy() as! NSMutableDictionary
        let wasX = (wasP["/Users/someone/work/x"] as! NSDictionary).mutableCopy() as! NSMutableDictionary
        let nowX = (nowP["/Users/someone/work/x"] as! NSDictionary).mutableCopy() as! NSMutableDictionary
        XCTAssertEqual(nowX["hasTrustDialogAccepted"] as? Bool, true)
        wasX.removeObject(forKey: "hasTrustDialogAccepted"); nowX.removeObject(forKey: "hasTrustDialogAccepted")
        XCTAssertEqual(wasX, nowX, "the folder's other keys kept")
        wasP.removeObject(forKey: "/Users/someone/work/x"); nowP.removeObject(forKey: "/Users/someone/work/x")
        XCTAssertEqual(wasP, nowP, "every other project kept")
        wasM.removeObject(forKey: "projects"); nowM.removeObject(forKey: "projects")
        XCTAssertEqual(wasM, nowM, "every other key kept, as JSON")
        XCTAssertEqual((now["big"] as? NSNumber)?.int64Value, 9007199254740993, "a large integer kept exactly")
        // Atomic: a new file renamed in (a new inode), the same mode, nothing left beside it.
        var after = stat()
        lstat(file, &after)
        XCTAssertNotEqual(before.st_ino, after.st_ino, "replaced by rename, never written in place")
        XCTAssertEqual(after.st_mode & 0o777, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [".claude.json"], "no temporary file left")
        // A second time: trusted already, nothing written.
        XCTAssertEqual(ClaudeFolderTrust.preTrust(folder: "/Users/someone/work/x", file: file), .alreadyTrusted)
        var third = stat()
        lstat(file, &third)
        XCTAssertEqual(third.st_ino, after.st_ino)
        // A new folder gets its own entry.
        XCTAssertEqual(ClaudeFolderTrust.preTrust(folder: "/Users/someone/work/new", file: file), .written)
        XCTAssertEqual(ClaudeFolderTrust.isTrusted(folder: "/Users/someone/work/new", file: file), true)
        XCTAssertEqual(((try object(file)["projects"] as? NSDictionary)?["/Users/someone/work/new"] as? NSDictionary)?.count, 1)
    }

    func testWhatIsNeverWritten() throws {
        // No file: Claude has not run here — never created.
        guard case .skipped(let none) = ClaudeFolderTrust.preTrust(folder: "/w", file: file) else { return XCTFail("no file") }
        XCTAssertTrue(none.contains("has not run"), none)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        // Not JSON: untouched, byte for byte.
        try "{not json".write(toFile: file, atomically: true, encoding: .utf8)
        guard case .skipped = ClaudeFolderTrust.preTrust(folder: "/w", file: file) else { return XCTFail("not JSON") }
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "{not json")
        // projects not an object: untouched.
        try #"{"projects": []}"#.write(toFile: file, atomically: true, encoding: .utf8)
        guard case .skipped = ClaudeFolderTrust.preTrust(folder: "/w", file: file) else { return XCTFail("projects") }
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), #"{"projects": []}"#)
        // A link: refused, the target untouched.
        let target = dir.appendingPathComponent("real.json").path
        try #"{"a": 1}"#.write(toFile: target, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(atPath: file)
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: target)
        guard case .skipped(let link) = ClaudeFolderTrust.preTrust(folder: "/w", file: file) else { return XCTFail("link") }
        XCTAssertTrue(link.contains("is a link"), link)
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), #"{"a": 1}"#)
        XCTAssertEqual(ClaudeFolderTrust.preTrust(folder: "relative", file: target), .skipped("not an absolute folder"))
    }

    /// A test run never reaches the person's ~/.claude.json: only the seam.
    func testATestRunReachesOnlyTheSeam() {
        XCTAssertNil(ClaudeFolderTrust.configFile(["DOZ_TEST_GUARD": "1"]))
        XCTAssertNil(ClaudeFolderTrust.configFile(["DOZ_TEST_GUARD": "1", "DOZ_TEST_CLAUDE_JSON": "relative"]))
        XCTAssertEqual(ClaudeFolderTrust.configFile(["DOZ_TEST_GUARD": "1", "DOZ_TEST_CLAUDE_JSON": "/tmp/x.json"]), "/tmp/x.json")
        XCTAssertNil(ClaudeFolderTrust.configFile([:]), "XCTest is guarded whatever the environment")
    }

    /// The setting: agent.pre_trust, on by default, DOZ_AGENT_PRE_TRUST.
    func testTheSetting() throws {
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.agentPreTrust })
        XCTAssertEqual(d.defaultValue, .bool(true))
        XCTAssertEqual(d.environment, "DOZ_AGENT_PRE_TRUST")
        XCTAssertTrue(d.editableInUI, "shown on the Settings page")
        XCTAssertFalse(DozableSettings.load(environment: ["DOZ_AGENT_PRE_TRUST": "false", "XDG_CONFIG_HOME": dir.path]).bool(SettingKey.agentPreTrust))
        XCTAssertTrue(DozableSettings.load(environment: ["XDG_CONFIG_HOME": dir.path]).bool(SettingKey.agentPreTrust))
    }

    /// The answer verb: only the answer to the question the screen SHOWS; anything else types nothing.
    func testOnlyTheShowingQuestionIsAnswered() throws {
        var trust = ClaudeScreenSignals.Read(); trust.trustPrompt = true
        var bypass = ClaudeScreenSignals.Read(); bypass.bypassQuestion = true
        var notes = ClaudeScreenSignals.Read(); notes.securityNotes = true
        let none = ClaudeScreenSignals.Read()
        XCTAssertEqual(try ClaudeAnswer.keys("trust", trust), [Data("\r".utf8)])
        XCTAssertEqual(try ClaudeAnswer.keys("bypass", bypass), [Data("\u{1B}[B".utf8), Data("\r".utf8)])
        XCTAssertEqual(try ClaudeAnswer.keys("continue", notes), [Data("\r".utf8)])
        XCTAssertThrowsError(try ClaudeAnswer.keys("bypass", trust), "the screen asks about trust, not bypass") { e in
            XCTAssertTrue((e as? HostError)?.message.contains("it shows: Claude asks whether to trust the folder") == true)
        }
        XCTAssertThrowsError(try ClaudeAnswer.keys("trust", none), "no question: nothing typed")
        XCTAssertThrowsError(try ClaudeAnswer.keys("yes", trust), "only the three")
        // The real screens' words (ClaudeScreenSignals reads them).
        let t = ClaudeScreenSignals.read("Do you trust the files in this folder?\n\n❯ 1. Yes, proceed\n  2. No, exit\n")
        XCTAssertNoThrow(try ClaudeAnswer.keys("trust", t))
    }

    /// 792: with pre-trust off a question waits — its mark names both answers: in the agent, or the answer verb.
    func testTheMarkNamesTheAnswerVerb() {
        var r = ClaudeScreenSignals.Read(); r.trustPrompt = true
        let marks = HostCore.claudeMarks(r, ClaudeWatchState(openedAt: Date()), now: Date(), session: "cwg")
        XCTAssertTrue(marks.contains("asks whether to trust its folder — answer it in the agent, or doz sessions answer @mac cwg trust"), "\(marks)")
        var b = ClaudeScreenSignals.Read(); b.bypassQuestion = true; b.securityNotes = true
        let more = HostCore.claudeMarks(b, ClaudeWatchState(openedAt: Date()), now: Date(), session: "gm")
        XCTAssertTrue(more.contains { $0.hasSuffix("or doz sessions answer @mac gm bypass") })
        XCTAssertTrue(more.contains { $0.hasSuffix("or doz sessions answer @mac gm continue") })
        XCTAssertFalse((marks + more).contains { $0.contains("Dozable never does") })
    }
}
