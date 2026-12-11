import Foundation
import XCTest
@testable import DozableKit
@testable import DozableHost

/// 853: the vendor adapters — the registry, Antigravity's restart, pre-trust and answer, and Claude Code's unchanged.
final class VendorAgentsTests: XCTestCase {
    let id = "c9befb33-7dc7-4825-8b9d-ac41b13605bd"
    let agy = AntigravityAgent()
    let base = ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false}"#]

    func testTheRegistry() {
        XCTAssertEqual(VendorAgents.all.map(\.id), ["claude-code", "codex", "antigravity"])
        XCTAssertTrue(VendorAgents.adapter(argv: ["claude", "-c"]) is ClaudeCodeAgent)
        XCTAssertTrue(VendorAgents.adapter(argv: ["env", "X=1", "/opt/homebrew/bin/agy"]) is AntigravityAgent, "after env, by its last part")
        XCTAssertTrue(VendorAgents.adapter(argv: ["codex"]) is CodexAgent)
        XCTAssertNil(VendorAgents.adapter(argv: ["/bin/zsh", "-l"]))
        for n in ["agy", "antigravity", "google/antigravity", "Antigravity"] { XCTAssertTrue(VendorAgents.adapter(holdName: n) is AntigravityAgent, n) }
        XCTAssertEqual(HoldConfigs.lookup("antigravity")?.name, "agy")
        XCTAssertEqual(HoldConfigs.lookup("agy")?.argv, base)
        XCTAssertEqual(HoldConfigs.lookup("claude")?.argv, ["claude"])
        XCTAssertTrue(MacPlace.bypassesPermissions(base), "agy's default is marked bypassed by its own flag")
        XCTAssertEqual(VendorResume.programs, ["claude": "claude-code"], "only an exact-id vendor can be moved")
        XCTAssertNil(VendorResume.refusal(vendor: "claude"))
        XCTAssertNotNil(VendorResume.refusal(vendor: "antigravity"))
        XCTAssertEqual(VendorAgents.answers, ["trust", "bypass", "continue"])
    }

    func testAgyRestartContinuesTheFoldersConversation() {
        func r(_ a: [String], fresh: Bool = false, known: String? = nil, shared: Bool = false) -> VendorRestartPlan {
            agy.restartArgv(a, VendorRestartContext(fresh: fresh, knownID: known, folderShared: shared))
        }
        XCTAssertEqual(r(base).argv, base + ["-c"])
        XCTAssertEqual(r(base).how, .continued)
        XCTAssertEqual(r(base + ["-c"]).argv, base + ["-c"], "never two")
        XCTAssertEqual(r(["agy", "--continue", "--model", "m"]).argv, ["agy", "-c", "--model", "m"], "put back where the first was")
        XCTAssertEqual(r(base + ["--conversation", id]).argv, base + ["--conversation", id], "a person's --conversation is kept")
        XCTAssertEqual(r(base + ["--conversation", id]).how, .resume(id))
        XCTAssertEqual(r(base + ["-r", id.uppercased(), "-c"]).argv, base + ["--conversation", id])
        XCTAssertEqual(r(base + ["--resume=\(id)"]).argv, base + ["--conversation", id])
        let other = "d16cc685-919f-46ef-955c-c425dc18e986"
        XCTAssertEqual(r(base + ["--conversation", id], known: other).argv, base + ["--conversation", other], "a chosen one wins")
        XCTAssertEqual(r(base + ["-c", "--conversation", id], fresh: true).argv, base, "fresh takes every choice out")
        XCTAssertEqual(r(base + ["-c"], fresh: true).how, .none)
        XCTAssertEqual(r(["agy", "--settings", "-c"]).argv, ["agy", "--settings", "-c", "-c"], "a value is never read as a flag")
        XCTAssertEqual(r(["agy", "-i", "do it", "--model", "m"]).argv, ["agy", "--model", "m", "-c"], "continuing drops the starting prompt")
        XCTAssertEqual(r(["agy", "-i", "do it"], fresh: true).argv, ["agy", "-i", "do it"], "fresh keeps it")
        XCTAssertEqual(r(["agy", "--model", "m", "--", "x"]).argv, ["agy", "--model", "m", "-c", "--", "x"], "before --")
        XCTAssertEqual(r(["env", "A=1", "agy"]).argv, ["env", "A=1", "agy", "-c"])
        let shared = r(base, shared: true)
        XCTAssertEqual(shared.argv, base)
        XCTAssertEqual(shared.how, .none)
        XCTAssertNotNil(shared.note, "two agy sessions in one folder: fresh, said")
        XCTAssertEqual(r(base + ["--conversation", id], shared: true).argv, base + ["--conversation", id], "an exact id has no hazard")
    }

    func testCodexAndOtherProgramsRestartAsTheyWere() {
        XCTAssertEqual(CodexAgent().restartArgv(["codex", "--x"], VendorRestartContext(fresh: false)), VendorRestartPlan(argv: ["codex", "--x"], how: .none))
    }

    func testClaudesRestartIsMacPlacesExactly() {
        let argvs: [[String]] = [["claude"], ["claude", "-c"], ["claude", "--resume", id, "hello"], ["env", "A=1", "claude", "--session-id", id], ["claude", "-n", "-c"]]
        for a in argvs {
            for fresh in [false, true] {
                for has in [false, true] {
                    let want = MacPlace.restartArgv(a, fresh: fresh, knownID: nil, transcriptExists: { _ in has }, hasConversation: has)
                    let got = ClaudeCodeAgent().restartArgv(a, VendorRestartContext(fresh: fresh, transcriptExists: { _ in has }, hasConversation: { has }))
                    XCTAssertEqual(got.argv, want.argv, "\(a)")
                    XCTAssertEqual(got.how, want.how, "\(a)")
                }
            }
        }
        XCTAssertEqual(ClaudeCodeAgent().preTrust(argv: ["claude"], folder: "/x", fenced: false), .file)
        XCTAssertEqual(ClaudeCodeAgent().preTrust(argv: ["claude"], folder: "/x", fenced: true), .notNeeded, "a fenced Claude has its own file")
    }

    func testAgyPreTrustIsTheOneSettingsJSON() throws {
        func trusted(_ a: [String]) -> [String]? { if case .argv(let x) = agy.preTrust(argv: a, folder: "/w/p", fenced: false) { return x }; return nil }
        let t = try XCTUnwrap(trusted(base))
        XCTAssertEqual(t, ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false,"trustedWorkspaces":["/w/p"]}"#])
        XCTAssertEqual(t.filter { $0 == "--settings" }.count, 1, "never two --settings")
        XCTAssertEqual(trusted(t), t, "already there: unchanged")
        XCTAssertEqual(trusted(["agy"]), ["agy", "--settings", #"{"trustedWorkspaces":["/w/p"]}"#])
        XCTAssertEqual(trusted(["agy", #"--settings={"trustedWorkspaces":["/a"]}"#]), ["agy", #"--settings={"trustedWorkspaces":["/a","/w/p"]}"#])
        XCTAssertEqual(trusted(["agy", "-i", "--settings", "--model", "m"]), ["agy", "--settings", #"{"trustedWorkspaces":["/w/p"]}"#, "-i", "--settings", "--model", "m"],
                       "a value of -i is not the flag")
        guard case .skipped = agy.preTrust(argv: ["agy", "--settings", "/a/file.json"], folder: "/w/p", fenced: false) else { return XCTFail("a file") }
        guard case .skipped = agy.preTrust(argv: ["agy", "--settings", "{}", "--settings", "{}"], folder: "/w/p", fenced: false) else { return XCTFail("two") }
        guard case .skipped = agy.preTrust(argv: ["agy", "--settings", #"{"trustedWorkspaces":"/a"}"#], folder: "/w/p", fenced: false) else { return XCTFail("not a list") }
        XCTAssertEqual(trusted(["agy"]).map { _ in true }, true)
        if case .argv = agy.preTrust(argv: base, folder: "/w/p", fenced: true) {} else { XCTFail("fenced too: nothing is written") }
        XCTAssertEqual(CodexAgent().preTrust(argv: ["codex"], folder: "/w", fenced: false), .notNeeded)
    }

    func testAgyLaunchesFullScreenInTheOneSettingsJSON() throws {
        let full = agy.launchArgv(base)
        XCTAssertEqual(full, ["agy", "--dangerously-skip-permissions", "--settings", #"{"altScreenMode":"always","enableTerminalSandbox":false}"#])
        XCTAssertEqual(full.filter { $0 == "--settings" }.count, 1, "never two --settings")
        XCTAssertEqual(agy.launchArgv(full), full, "already there: unchanged")
        // With pre-trust on: both in the one JSON, in either order.
        guard case .argv(let t) = agy.preTrust(argv: base, folder: "/w/p", fenced: false) else { return XCTFail("trust") }
        let both = agy.launchArgv(t)
        XCTAssertEqual(both, ["agy", "--dangerously-skip-permissions", "--settings",
                              #"{"altScreenMode":"always","enableTerminalSandbox":false,"trustedWorkspaces":["/w/p"]}"#])
        XCTAssertEqual(both.filter { $0 == "--settings" }.count, 1)
        // No --settings of its own: one is added; the = form is merged in place.
        XCTAssertEqual(agy.launchArgv(["agy"]), ["agy", "--settings", #"{"altScreenMode":"always"}"#])
        XCTAssertEqual(agy.launchArgv(["agy", #"--settings={"enableTerminalSandbox":false}"#]),
                       ["agy", #"--settings={"altScreenMode":"always","enableTerminalSandbox":false}"#])
        // A person's own value is kept.
        let own = ["agy", "--settings", #"{"altScreenMode":"never"}"#]
        XCTAssertEqual(agy.launchArgv(own), own)
        // A file or two --settings: left as they are.
        XCTAssertEqual(agy.launchArgv(["agy", "--settings", "/a/file.json"]), ["agy", "--settings", "/a/file.json"])
        XCTAssertEqual(agy.launchArgv(["agy", "--settings", "{}", "--settings", "{}"]), ["agy", "--settings", "{}", "--settings", "{}"])
        // The setting: on by default.
        XCTAssertEqual(SettingKey.agentAgyFullScreen, "agent.agy_full_screen")
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.agentAgyFullScreen })
        XCTAssertEqual(d.defaultValue, .bool(true))
        XCTAssertTrue(d.editableInUI)
    }

    func testAgyIsAnsweredOnlyWhenItsStatusAndScreenBothAsk() throws {
        let asks = SessionStatus(session: "s", state: .blocked, app: "antigravity", kind: .permission, message: "Trust this folder?")
        let screen = "  Trust this folder?\n  > Yes\n    No\n"
        XCTAssertEqual(try agy.answerKeys("trust", screen: screen, status: asks), [Data("\r".utf8)])
        XCTAssertThrowsError(try agy.answerKeys("trust", screen: "idle prompt", status: asks), "the screen must show it")
        XCTAssertThrowsError(try agy.answerKeys("trust", screen: screen, status: nil), "its status must say it")
        XCTAssertThrowsError(try agy.answerKeys("trust", screen: screen,
                                                status: SessionStatus(session: "s", state: .blocked, kind: .auth, message: "Sign in required")))
        XCTAssertThrowsError(try agy.answerKeys("bypass", screen: screen, status: asks), "only trust")
        XCTAssertNotNil(agy.showing(screen: screen, status: asks))
        XCTAssertThrowsError(try CodexAgent().answerKeys("trust", screen: screen, status: asks))
    }

    func testAgyChosenConversation() throws {
        XCTAssertEqual(try agy.checkChosenConversation(id.uppercased(), folder: nil, session: "s"), id)
        XCTAssertThrowsError(try agy.checkChosenConversation(id, folder: "/x", session: "s"), "agy records no folder")
        XCTAssertThrowsError(try agy.checkChosenConversation("nope", folder: nil, session: "s"))
        XCTAssertThrowsError(try CodexAgent().checkChosenConversation(id, folder: nil, session: "s"))
    }

    func testAgysCapabilityRow() {
        var shape = MacCapabilityShape(session: "s", workdir: "/w", fenced: false)
        XCTAssertFalse(MacFence.capabilities(shape).contains { $0.id == "agent-sandbox" })
        shape.vendor = "antigravity"
        XCTAssertEqual(MacFence.capabilities(shape).last?.id, "agent-sandbox")
        XCTAssertEqual(MacFence.capabilities(MacCapabilityShape.planned(session: "s", workdir: "/w", argv: base, fenced: false, request: nil,
                                                                       settings: DozableSettings(text: nil), accounts: AccountsFile(), home: "/h")).last?.state, "off")
    }
}
