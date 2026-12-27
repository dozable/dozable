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

    func full(_ a: [String]) -> [String] { agy.launch(a, VendorLaunchOptions(fullScreen: true)).argv }

    func testAgyLaunchesFullScreenInTheOneSettingsJSON() throws {
        let full = full(base)
        XCTAssertEqual(full, ["agy", "--dangerously-skip-permissions", "--settings", #"{"altScreenMode":"always","enableTerminalSandbox":false}"#])
        XCTAssertEqual(full.filter { $0 == "--settings" }.count, 1, "never two --settings")
        XCTAssertEqual(self.full(full), full, "already there: unchanged")
        // With pre-trust on: both in the one JSON, in either order.
        guard case .argv(let t) = agy.preTrust(argv: base, folder: "/w/p", fenced: false) else { return XCTFail("trust") }
        let both = self.full(t)
        XCTAssertEqual(both, ["agy", "--dangerously-skip-permissions", "--settings",
                              #"{"altScreenMode":"always","enableTerminalSandbox":false,"trustedWorkspaces":["/w/p"]}"#])
        XCTAssertEqual(both.filter { $0 == "--settings" }.count, 1)
        // No --settings of its own: one is added; the = form is merged in place.
        XCTAssertEqual(self.full(["agy"]), ["agy", "--settings", #"{"altScreenMode":"always"}"#])
        XCTAssertEqual(self.full(["agy", #"--settings={"enableTerminalSandbox":false}"#]),
                       ["agy", #"--settings={"altScreenMode":"always","enableTerminalSandbox":false}"#])
        // A person's own value is kept.
        let own = ["agy", "--settings", #"{"altScreenMode":"never"}"#]
        XCTAssertEqual(self.full(own), own)
        // A file or two --settings: left as they are.
        XCTAssertEqual(self.full(["agy", "--settings", "/a/file.json"]), ["agy", "--settings", "/a/file.json"])
        XCTAssertEqual(self.full(["agy", "--settings", "{}", "--settings", "{}"]), ["agy", "--settings", "{}", "--settings", "{}"])
        // The setting: on by default.
        XCTAssertEqual(SettingKey.agentAgyFullScreen, "agent.agy_full_screen")
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.agentAgyFullScreen })
        XCTAssertEqual(d.defaultValue, .bool(true))
        XCTAssertTrue(d.editableInUI)
    }

    /// 928: the launch's options — full screen on and off, and what could not be applied said (a file, two).
    func testAgyLaunchOptions() {
        let off = agy.launch(base, VendorLaunchOptions(fullScreen: false))
        XCTAssertEqual(off.argv, base, "full screen off: the argv as it is")
        XCTAssertEqual(off.notes, [])
        XCTAssertEqual(agy.launch(base, VendorLaunchOptions(fullScreen: true)).notes, [])
        let file = agy.launch(["agy", "--settings", "/a/f.json"], VendorLaunchOptions(fullScreen: true))
        XCTAssertEqual(file.argv, ["agy", "--settings", "/a/f.json"])
        XCTAssertEqual(file.notes, [#"not full screen: its --settings is a file — put "altScreenMode":"always" in it"#])
        let two = agy.launch(["agy", "--settings", "{}", "--settings", "{}"], VendorLaunchOptions(fullScreen: true))
        XCTAssertEqual(two.notes.count, 1)
        XCTAssertTrue(two.notes[0].hasPrefix("not full screen: its command gives --settings more than once"), two.notes[0])
        XCTAssertEqual(agy.launch(["agy", "--settings", "/a/f.json"], VendorLaunchOptions(fullScreen: false)).notes, [], "off: nothing to say")
        // Claude Code and Codex: their launch is their argv.
        let all = VendorLaunchOptions(fullScreen: true, remoteControl: true, fenced: false)
        XCTAssertEqual(ClaudeCodeAgent().launch(["claude"], all).argv, ["claude"])
        XCTAssertEqual(CodexAgent().launch(["codex"], all).argv, ["codex"])
        XCTAssertEqual(ClaudeCodeAgent().launch(["claude"], all).notes, [])
    }

    /// 928: `agent.agy_remote_control` — added at launch after the program (No fence only), never twice, never fenced (said).
    func testAgyRemoteControlAtLaunch() throws {
        let on = agy.launch(base, VendorLaunchOptions(remoteControl: true))
        XCTAssertEqual(on.argv, ["agy", "--remote-control", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false}"#])
        XCTAssertEqual(on.notes, [])
        XCTAssertEqual(agy.launch(base, VendorLaunchOptions(remoteControl: false)).argv, base, "off: not added")
        let fenced = agy.launch(base, VendorLaunchOptions(remoteControl: true, fenced: true))
        XCTAssertEqual(fenced.argv, base, "fenced: never added")
        XCTAssertEqual(fenced.notes.count, 1)
        XCTAssertTrue(fenced.notes[0].contains("fenced"), fenced.notes[0])
        let mine = ["agy", "--remote-control", "-c"]
        XCTAssertEqual(agy.launch(mine, VendorLaunchOptions(remoteControl: true)).argv, mine, "already in its command: not twice")
        let key = ["agy", "--settings", #"{"remoteControlEnabled":false}"#]
        XCTAssertEqual(agy.launch(key, VendorLaunchOptions(remoteControl: true)).argv, key, "its own settings decide")
        XCTAssertEqual(agy.launch(["env", "A=1", "agy"], VendorLaunchOptions(remoteControl: true)).argv, ["env", "A=1", "agy", "--remote-control"])
        // Both: full screen in the one --settings and the flag after the program.
        XCTAssertEqual(agy.launch(base, VendorLaunchOptions(fullScreen: true, remoteControl: true)).argv,
                       ["agy", "--remote-control", "--dangerously-skip-permissions", "--settings", #"{"altScreenMode":"always","enableTerminalSandbox":false}"#])
        // The setting: off by default, a person's next session.
        XCTAssertEqual(SettingKey.agentAgyRemoteControl, "agent.agy_remote_control")
        let d = try XCTUnwrap(DozableSettings.schema.first { $0.key == SettingKey.agentAgyRemoteControl })
        XCTAssertEqual(d.defaultValue, .bool(false))
        XCTAssertEqual(d.environment, "DOZ_AGENT_AGY_REMOTE_CONTROL")
    }

    /// 928: `doz hold agy --restart-built-in`'s command — the built-in's flags a held agy lacks, its own kept.
    func testAgyBuiltInUpgrade() {
        func up(_ a: [String]) -> [String]? { if case .argv(let x, _) = agy.builtInUpgrade(a) { return x }; return nil }
        XCTAssertEqual(up(["agy"]), base, "plain agy becomes the built-in")
        guard case .argv(_, let added) = agy.builtInUpgrade(["agy"]) else { return XCTFail("plain") }
        XCTAssertEqual(added.map(\.now), ["permissions bypassed (marked)", "its own terminal sandbox off"])
        XCTAssertEqual(added.map(\.before), ["its permissions are asked", "its own terminal sandbox is on"])
        XCTAssertEqual(agy.builtInUpgrade(base), .same, "already the built-in")
        XCTAssertEqual(agy.builtInUpgrade(base + ["-c"]), .same)
        // Your own sandbox true is kept (only the bypass is added).
        let mine = ["agy", "--settings", #"{"enableTerminalSandbox":true}"#]
        XCTAssertEqual(up(mine), ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":true}"#])
        guard case .argv(_, let onlyBypass) = agy.builtInUpgrade(mine) else { return XCTFail("mine") }
        XCTAssertEqual(onlyBypass.map(\.now), ["permissions bypassed (marked)"])
        XCTAssertEqual(agy.builtInUpgrade(["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":true}"#]), .same)
        // Its other keys and words are kept: -c, --conversation, an env prefix, the = form.
        XCTAssertEqual(up(["agy", "-c"]), base + ["-c"])
        XCTAssertEqual(up(["agy", "--conversation", id, "--model", "m"]), base + ["--conversation", id, "--model", "m"])
        XCTAssertEqual(up(["env", "A=1", "agy", "-c"]), ["env", "A=1"] + base + ["-c"])
        XCTAssertEqual(up(["agy", #"--settings={"model":"m"}"#]),
                       ["agy", "--dangerously-skip-permissions", #"--settings={"enableTerminalSandbox":false,"model":"m"}"#])
        XCTAssertEqual(up(["agy", "--dangerously-skip-permissions"]), ["agy", "--settings", #"{"enableTerminalSandbox":false}"#, "--dangerously-skip-permissions"],
                       "only the key is added (its --settings after the program)")
        // A file, or two --settings: it can't take them.
        guard case .cannot(let why) = agy.builtInUpgrade(["agy", "--settings", "/a/f.json"]) else { return XCTFail("a file") }
        XCTAssertTrue(why.contains("file"), why)
        guard case .cannot = agy.builtInUpgrade(["agy", "--settings", "{}", "--settings", "{}"]) else { return XCTFail("two") }
        // Claude Code and Codex: their built-in adds nothing.
        XCTAssertEqual(ClaudeCodeAgent().builtInUpgrade(["claude"]), .same)
        XCTAssertEqual(CodexAgent().builtInUpgrade(["codex", "--x"]), .same)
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
        XCTAssertFalse(MacFence.capabilities(shape).contains { $0.id == "remote-control" })
        shape.vendor = "antigravity"
        XCTAssertEqual(MacFence.capabilities(shape).last?.id, "agent-sandbox")
        func planned(_ argv: [String], fenced: Bool = false, _ toml: String? = nil) -> [MacCapability] {
            MacFence.capabilities(MacCapabilityShape.planned(session: "s", workdir: "/w", argv: argv, fenced: fenced, request: nil,
                                                             settings: DozableSettings(text: toml), accounts: AccountsFile(), home: "/h"))
        }
        XCTAssertEqual(planned(base).last?.state, "off")
        // 928: Remote Control — off by default; on with the setting (No fence), or its own command; never fenced by the setting.
        XCTAssertEqual(planned(base).first { $0.id == "remote-control" }?.state, "off")
        let on = "[agent]\nagy_remote_control = true\n"
        XCTAssertEqual(planned(base, on).first { $0.id == "remote-control" }?.state, "on")
        XCTAssertEqual(planned(base, fenced: true, on).first { $0.id == "remote-control" }?.state, "off")
        XCTAssertEqual(planned(["agy", "--remote-control"]).first { $0.id == "remote-control" }?.state, "on")
        XCTAssertFalse(planned(["claude"], on).contains { $0.id == "remote-control" }, "agy's only")
        var rec = MacCapabilityShape(session: "s", workdir: "/w", fenced: false)
        rec.vendor = "antigravity"
        rec.withAgyRemoteControlSetting(DozableSettings(text: on))
        XCTAssertTrue(rec.agyRemoteControl)
    }
}
