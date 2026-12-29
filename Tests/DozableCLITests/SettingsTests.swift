import Darwin
import Foundation
import DozableKit
import XCTest
@testable import DozableHost
@testable import DozableCLI

/// 591 settings: the strict TOML subset, the closed schema, the generated file, precedence
/// (flag > env > file > default, each with its source), validation, the atomic 0600 write, and the
/// places that read a setting. Every file lives under a scratch XDG_CONFIG_HOME — never ~/.config.
final class SettingsTests: XCTestCase {
    private var xdg: URL!
    private var env: [String: String] { ["XDG_CONFIG_HOME": xdg.path] }
    private var file: URL { xdg.appendingPathComponent("doz/doz.toml") }

    override func setUpWithError() throws {
        xdg = FileManager.default.temporaryDirectory.appendingPathComponent("doz-settings-\(UUID().uuidString.prefix(8))")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: xdg)
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    // MARK: TOML

    func testParsesTheSubset() throws {
        let e = try TOML.parse("""
        # a comment
        top = 1
          [ui]   # trailing comment
        a = true
        b = false
        n = -1_000
        z = 0
        s = "tab\\there \\"q\\" \\u00e9 \\U0001F600 \\\\"
        l = 'C:\\raw'   # literal
        [images.claude-code]
        memory_mib = +4096\r
        """)
        XCTAssertEqual(e.map(\.path), ["top", "ui.a", "ui.b", "ui.n", "ui.z", "ui.s", "ui.l", "images.claude-code.memory_mib"])
        XCTAssertEqual(e[1].value, .bool(true))
        XCTAssertEqual(e[3].value, .int(-1000))
        XCTAssertEqual(e[4].value, .int(0))
        XCTAssertEqual(e[5].value, .string("tab\there \"q\" é 😀 \\"))
        XCTAssertEqual(e[6].value, .string("C:\\raw"))
        XCTAssertEqual(e[7].value, .int(4096))
        XCTAssertEqual(e[7].line, 11)
    }

    func testRefusesWhatItDoesNotSupportWithTheLine() {
        let bad: [(String, String)] = [
            ("a = 1.5", "whole numbers"), ("a = 1e3", "whole numbers"), ("a = [1, 2]", "arrays"), ("a = { b = 1 }", "inline tables"),
            ("a = 1979-05-27", "unsupported"), ("a = \"\"\"x\"\"\"", "multi-line"), ("a.b = 1", "dotted keys"), ("\"a\" = 1", "quoted keys"),
            ("[[t]]", "arrays of tables"), ("a = \"open", "not closed"), ("a = 1 2", "after the value"), ("a = 01", "unsupported"),
            ("a = 1__0", "unsupported"), ("a = \"\\x\"", "unknown escape"), ("a =", "missing"), ("= 1", "expected a key"),
            ("a = 1\na = 2", "set twice"), ("[s]\n[s]", "appears twice"), ("[s", "section header"), ("a = TRUE", "unsupported"),
            ("a = 99999999999999999999", "unsupported"),
        ]
        for (text, words) in bad {
            XCTAssertThrowsError(try TOML.parse(text), text) { e in
                let t = (e as? TOMLError)?.description ?? ""
                XCTAssertTrue(t.contains(words), "\(text) → \(t)")
                XCTAssertTrue(t.hasPrefix("line "), t)
            }
        }
        XCTAssertThrowsError(try TOML.parse(String(repeating: "#", count: TOML.maximumBytes + 1)))
    }

    /// 617 (owner: the generated file grew ~1.5 KiB per recipe and crossed the reader's limit at 44): with nothing set,
    /// doz.toml lists Dozable's own settings and no recipe agent's — it does not grow with the recipes.
    func testTheGeneratedFileDoesNotGrowWithTheRecipes() throws {
        let before = DozableSettings.render(values: [:])
        let data = try Data(contentsOf: Pins.packageRoot.appendingPathComponent("Tests/Fixtures/agents/echo-agent.json"))
        try AgentRecipes.registerForTests(try AgentRecipes.decode(data))
        defer { AgentRecipes.unregisterForTests("echo-agent") }
        XCTAssertNotNil(DozableSettings.definition("echo-agent.permissions"), "the recipe's settings exist")
        XCTAssertEqual(DozableSettings.render(values: [:]), before, "one more recipe adds nothing to the file")
        // 683: 36 KiB (the six mac.* settings of fenced sessions put it just over 32); 38 KiB with the chat server's three;
        // 39 KiB with chat.refusal_reasons; 40 KiB with the four of asks; 46 KiB with the timeline's fourteen (747: this Mac's
        // name, the samples, a retention per kept source); 47 KiB with ui.motion and ui.wordmark_animation (819, 820);
        // 49 KiB with ui.terminal_frame_theme and ui.terminal_frame_mouse (825); 50 KiB with agent.agy_full_screen (857); 51 KiB with the four attention settings (859); 52 KiB with ui.attention_others (872); 894's ui.picker_default fitted by
        // saying ui.grid_live_tiles (no longer used) in fewer words; 902's ui.sessions_view by saying ui.grid_refresh_ms in fewer, and its ui.decks_width and ui.decks_strip by saying ui.notifications in fewer. The reader's own limit is
        // the line below.
        // 928 (the owner's ruling, 2026-12-29: "raise it"): the file's budget is 57 KiB. Until then the tighter of these two
        // lines was the second, 20 × the file under the reader's 1 MiB — 52,428 bytes, of which 928's agy and Claude Code
        // Remote Control settings left 2. 57 KiB is that plus agent.workspace_remote_control and about 10% more; the file
        // stays more than 17 × under the reader's own limit, which is unchanged.
        XCTAssertLessThan(before.utf8.count, 57 * 1024)
        XCTAssertLessThan(before.utf8.count * 17, TOML.maximumBytes)
        for d in DozableSettings.schema where d.agent != nil {
            XCTAssertFalse(before.contains("[\(d.section)]"), "no section of \(d.agent!)'s: \(d.section)")
        }
        XCTAssertTrue(before.contains("doz config show --agent ID"), "one line says where they are listed")
    }

    /// Setting an agent's value brings its whole block into the file; unsetting its last one takes the block out again.
    /// A value set by hand for any agent is read as before.
    /// 669: a recipe's block is `[recipes.VENDOR.PRODUCT]` — exactly that recipe's, its other keys commented.
    func testAnAgentsBlockAppearsWhenOneOfItsSettingsIsSetAndGoesWithTheLast() throws {
        let grok = DozableSettings.schema.filter { $0.agent == "grok" }.map(\.key)
        XCTAssertEqual(Set(grok), ["recipes.xai.grok.version", "recipes.xai.grok.approvals", "recipes.xai.grok.memory_mib", "recipes.xai.grok.network"])
        var s = DozableSettings.load(environment: env)
        s = try s.writing("recipes.xai.grok.approvals", .string("ask"))
        var text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("\n[recipes.xai.grok]\n"))
        XCTAssertTrue(text.contains("\napprovals = \"ask\"\n"))
        XCTAssertTrue(text.contains("\n# memory_mib = 2048\n"), "its whole block: memory and network too, commented")
        XCTAssertTrue(text.contains("\n# version = \"latest\"\n"))
        XCTAssertEqual(text.components(separatedBy: "\n[recipes.").count, 2, "exactly one recipe's block")
        XCTAssertEqual(DozableSettings.load(environment: env).fileValues["recipes.xai.grok.approvals"], .string("ask"))
        s = try s.writing("recipes.xai.grok.memory_mib", .int(4096))
        s = try s.writing("recipes.xai.grok.approvals", nil)
        text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("[recipes.xai.grok]\n"), "still one value set")
        XCTAssertTrue(text.contains("# approvals = \"skip\""))
        _ = try s.writing("recipes.xai.grok.memory_mib", nil)
        text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("[recipes.xai.grok]"), "the last one unset: the block is gone")
        // By hand: a value for a recipe not in the file is read and applies — under its new name or its 0.37 one.
        try write("[recipes.google.gemini]\napprovals = \"ask\"\n")
        let hand = DozableSettings.load(environment: env)
        XCTAssertEqual(hand.fileValues["recipes.google.gemini.approvals"], .string("ask"))
        XCTAssertTrue(hand.warnings.isEmpty)
        try write("[gemini]\npermissions = \"ask\"\n")
        let old = DozableSettings.load(environment: env)
        XCTAssertEqual(old.fileValues["recipes.google.gemini.approvals"], .string("ask"))
        XCTAssertEqual(old.resolve("gemini.permissions").source, .mac)
        XCTAssertTrue(old.warnings.isEmpty, old.warnings.joined(separator: "\n"))
    }

    // MARK: 674 — conversation history

    /// `recipes.V.P.history` exists only for a recipe whose `launch@1 history` maps it; `agent.history` is Dozable's.
    func testHistoryGeneratedOnlyForMappedRecipes() throws {
        let a = try XCTUnwrap(DozableSettings.definition(SettingKey.agentHistory))
        XCTAssertEqual(a.type, .choice(["keep", "agent-default"]))
        XCTAssertEqual(a.defaultValue, .string("keep"))
        XCTAssertEqual(a.applies, .nextStartOrWake, "set in the guest set-up: a start or a wake, never a session open")
        XCTAssertEqual(a.settingClass, .perSandbox, "it cascades to a project and a sandbox")
        for r in AgentRecipes.all {
            let d = DozableSettings.definition("\(r.settingsSection).history")
            if r.launch.history != nil {
                XCTAssertEqual(d?.type, .choice(["follow", "keep", "agent-default"]), r.id)
                XCTAssertEqual(d?.defaultValue, .string("follow"), r.id)
                XCTAssertEqual(d?.applies, .nextStartOrWake, r.id)
                XCTAssertEqual(SettingKey.history(r.id), d?.key)
            } else {
                XCTAssertNil(d, "\(r.id) maps no history: no setting")
                XCTAssertNil(SettingKey.history(r.id))
            }
        }
        for id in ["claude-code", "codex", "pi", "opencode", "opencode2"] { XCTAssertNotNil(SettingKey.history(id), id) }
        XCTAssertTrue(try XCTUnwrap(DozableSettings.definition("recipes.anthropic.claude-code.history")).summary.contains("cleanupPeriodDays = 36500 in ~/.claude/settings.json"))
        XCTAssertTrue(try XCTUnwrap(DozableSettings.definition("recipes.earendil-works.pi.history")).summary.contains("writes nothing"))
    }

    func testRecipeHistoryFollowsAgentHistory() throws {
        let none = DozableSettings(text: "")
        XCTAssertEqual(none.history(agent: "claude-code").value, "keep")
        XCTAssertEqual(none.history(agent: "claude-code").source, .default)
        XCTAssertEqual(none.history(agent: "claude-code").key, SettingKey.agentHistory)
        let off = DozableSettings(text: "[agent]\nhistory = \"agent-default\"\n")
        XCTAssertEqual(off.history(agent: "claude-code").value, "agent-default", "follow → agent.history")
        XCTAssertEqual(off.history(agent: "claude-code").source, .mac)
        XCTAssertEqual(off.history(agent: "codex").value, "agent-default")
        let follow = DozableSettings(text: "[agent]\nhistory = \"agent-default\"\n[recipes.anthropic.claude-code]\nhistory = \"follow\"\n")
        XCTAssertEqual(follow.history(agent: "claude-code").value, "agent-default", "an explicit follow follows too")
    }

    func testRecipeHistoryOverridesAgentHistory() throws {
        let s = DozableSettings(text: "[agent]\nhistory = \"agent-default\"\n[recipes.anthropic.claude-code]\nhistory = \"keep\"\n")
        let c = s.history(agent: "claude-code")
        XCTAssertEqual(c.value, "keep")
        XCTAssertEqual(c.source, .mac)
        XCTAssertEqual(c.key, "recipes.anthropic.claude-code.history")
        XCTAssertEqual(s.history(agent: "codex").value, "agent-default", "another agent still follows Dozable's")
        // A project's and a sandbox's own win over both; their follow passes down.
        XCTAssertEqual(s.history(agent: "claude-code", own: .string("agent-default"), from: "project").value, "agent-default")
        XCTAssertEqual(s.history(agent: "claude-code", own: .string("agent-default"), from: "project").source, .project)
        XCTAssertEqual(s.history(agent: "codex", own: .string("keep")).source, .sandbox)
        XCTAssertEqual(s.history(agent: "codex", own: .string("keep")).value, "keep")
        XCTAssertEqual(s.history(agent: "claude-code", own: .string("follow")).value, "keep", "a sandbox's follow: the recipe's")
        XCTAssertEqual(s.history(agent: "claude-code", own: .string("follow")).source, .mac)
        // A bad value in the file is a warning; the default applies.
        let bad = DozableSettings(text: "[agent]\nhistory = \"forever\"\n")
        XCTAssertFalse(bad.warnings.isEmpty)
        XCTAssertEqual(bad.history(agent: "claude-code").value, "keep")
    }

    /// The report (doz config show --json, the Settings page, a recipe's page) carries what each value does in each agent.
    func testTheReportListsTheHistorySettingsWithTheirMapping() throws {
        let s = DozableSettings(text: "[recipes.anthropic.claude-code]\nhistory = \"agent-default\"\n")
        for offered in [false, true] {
            let rep = s.report(offered: offered)
            let a = try XCTUnwrap(rep.settings.first { $0.key == SettingKey.agentHistory })
            XCTAssertEqual(a.section, "agent")
            XCTAssertEqual(a.choices, ["keep", "agent-default"])
            XCTAssertEqual(a.kind, .perSandbox)
            let maps = try XCTUnwrap(a.history)
            let claude = try XCTUnwrap(maps.first { $0.agent == "claude-code" })
            XCTAssertEqual(claude.effective, "agent-default")
            XCTAssertEqual(claude.effectiveSource, .mac)
            XCTAssertEqual(maps.first { $0.agent == "codex" }?.effective, "keep")
            XCTAssertEqual(maps.first { $0.agent == "pi" }?.kind, "keeps")
            let r = try XCTUnwrap(rep.settings.first { $0.key == "recipes.anthropic.claude-code.history" })
            XCTAssertEqual(r.value, .string("agent-default"))
            XCTAssertEqual(r.source, .mac)
            XCTAssertEqual(r.agent, "claude-code")
            XCTAssertEqual(r.history?.count, 1)
            XCTAssertEqual(r.history?.first?.writes?.first?.key, "cleanupPeriodDays")
            XCTAssertEqual(rep.settings.first { $0.key == "recipes.openai.codex.history" }?.source, .recipe, "its own default: follow")
            XCTAssertNil(rep.settings.first { $0.key == SettingKey.cpus }?.history, "no other row has one")
        }
        // It round-trips through JSON (the dashboard reads it so).
        let data = try JSONEncoder().encode(s.report())
        let back = try JSONDecoder().decode(SettingsReport.self, from: data)
        XCTAssertEqual(back.settings.first { $0.key == SettingKey.agentHistory }?.history, s.report().settings.first { $0.key == SettingKey.agentHistory }?.history)
    }

    func testRenderRoundTrips() throws {
        let values: [TOMLValue] = [.bool(true), .bool(false), .int(0), .int(-42), .int(Int.max), .string(""), .string("plain"),
                                   .string("quote \" back \\ nl \n tab \t cr \r bell \u{07} del \u{7F} é 😀")]
        for v in values {
            let e = try TOML.parse("k = \(TOML.render(v))")
            XCTAssertEqual(e.first?.value, v, TOML.render(v))
        }
    }

    // MARK: the schema and the file

    func testSchemaIsClosedAndCoversWhatTheOwnerAskedFor() {
        let keys = DozableSettings.schema.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count, "no duplicate key")
        for k in ["ui.boot_view_on_start", "ui.confirm_shutdown", "ui.split_default", "ui.terminals", "ui.terminal_font_size", "ui.theme",
                  "daemon.always_on", "daemon.idle_timeout_minutes", "daemon.keepalive", "store.path", "claude.permissions", "defaults.cpus", "defaults.nat_subnet",
                  "images.lab.memory_mib", "images.lab.network", "images.claude-code.memory_mib", "images.claude-code.network",
                  "images.pi.memory_mib", "images.pi.network", "kernel.path", "kernel.cache"] {
            XCTAssertNotNil(DozableSettings.definition(k), k)
        }
        XCTAssertEqual(DozableSettings.definition("ui.boot_view_on_start")?.defaultValue, .bool(false), "617, the owner's default: off (switch to the agent's tab)")
        // 635: the note on Home after the agent's tab is closed — every time, until "Don't say this again".
        let note = DozableSettings.definition("ui.explain_tab_close")
        XCTAssertEqual(note?.type, .bool)
        XCTAssertEqual(note?.defaultValue, .bool(true))
        XCTAssertEqual(note?.applies, .now)
        XCTAssertEqual(note?.editableInUI, true, "its own \"Don't say this again\" writes it")
        // 647 (owner, the review's decision 1): the dashboard's density — comfortable by default, compact, set from the page.
        let density = DozableSettings.definition(SettingKey.density)
        XCTAssertEqual(density?.key, "ui.density")
        XCTAssertEqual(density?.type, .choice(["comfortable", "compact"]))
        XCTAssertEqual(density?.defaultValue, .string("comfortable"))
        XCTAssertEqual(density?.applies, .now)
        XCTAssertEqual(density?.editableInUI, true, "Settings › This UI switches it")
        XCTAssertNil(density?.environment, "a look of the page, never the environment's")
        XCTAssertNoThrow(try density!.validate(.string("compact")))
        XCTAssertThrowsError(try density!.validate(.string("dense")))
        XCTAssertThrowsError(try density!.validate(.bool(true)))
        for d in DozableSettings.schema {
            XCTAssertNoThrow(try d.validate(d.defaultValue), "\(d.key)'s default is valid")
            XCTAssertTrue(TOML.isBareKey(d.name), d.key)
            if case .path = d.type { XCTAssertFalse(d.editableInUI, "\(d.key): the UI never names a host path") }
        }
    }

    func testTheTemplateListsEverySettingCommentedOutAndParses() throws {
        let text = DozableSettings.render(values: [:])
        for d in DozableSettings.schema where d.agent == nil {
            XCTAssertTrue(text.contains("\n# \(d.name) = \(TOML.render(d.defaultValue))\n"), "\(d.key) is listed at its default")
        }
        XCTAssertTrue(text.contains("[images.lab]"))
        XCTAssertFalse(text.contains("[images.claude-code]") || text.contains("\n[recipes."), "669: no recipe's block while none of its values is set")
        XCTAssertTrue(text.contains("Not settable"))
        let s = DozableSettings(text: text)
        XCTAssertNil(s.fileError)
        XCTAssertTrue(s.fileValues.isEmpty, "every line is commented: nothing is set")
        XCTAssertTrue(s.warnings.isEmpty, s.warnings.joined(separator: "\n"))
    }

    func testOnlySetValuesAreUncommentedAndTheyRoundTrip() throws {
        let values: [String: TOMLValue] = ["ui.boot_view_on_start": .bool(false), "defaults.cpus": .int(4),
                                           "recipes.earendil-works.pi.network": .string("locked"), "store.path": .string("~/stores/a \"b\"")]
        let text = DozableSettings.render(values: values)
        XCTAssertTrue(text.contains("\nboot_view_on_start = false\n"))
        XCTAssertFalse(text.contains("# boot_view_on_start ="))
        XCTAssertTrue(text.contains("\n# confirm_shutdown = true\n"))
        XCTAssertEqual(DozableSettings(text: text).fileValues.all, values)
    }

    func testUnknownKeysAndBadValuesAreWarningsNeverACrash() throws {
        let s = DozableSettings(text: """
        [ui]
        boot_view_on_start = "yes"
        terminal_font_size = 200
        theme = "dark"
        colour = "blue"
        [future]
        thing = 1
        """)
        XCTAssertNil(s.fileError)
        XCTAssertEqual(s.fileValues, ["ui.theme": .string("dark")])
        XCTAssertEqual(s.unknown.map(\.path), ["ui.colour", "future.thing"])
        XCTAssertEqual(s.warnings.count, 4, s.warnings.joined(separator: "\n"))
        XCTAssertTrue(s.warnings.contains { $0.hasPrefix("line 2:") && $0.contains("boolean") })
        XCTAssertTrue(s.warnings.contains { $0.hasPrefix("line 3:") && $0.contains("9–32") })
        XCTAssertTrue(s.warnings.contains { $0.contains("unknown setting ui.colour") })
        XCTAssertEqual(s.resolve("ui.boot_view_on_start").source, .default)
        XCTAssertEqual(s.resolve("ui.boot_view_on_start").value, .bool(false))
        // A rewrite keeps the unknown keys, as they were.
        let again = DozableSettings(text: DozableSettings.render(values: s.fileValues.all, unknown: s.unknown))
        XCTAssertEqual(again.unknown.map(\.path), ["ui.colour", "future.thing"])
        XCTAssertEqual(again.fileValues, s.fileValues)
    }

    func testAFileThatDoesNotParseIsIgnoredWholeAndNeverOverwritten() throws {
        try write("[ui]\nboot_view_on_start = false\ntheme = [\"x\"]\n")
        let s = DozableSettings.load(environment: env)
        XCTAssertNotNil(s.fileError)
        XCTAssertTrue(s.fileValues.isEmpty, "none of it applies")
        XCTAssertEqual(s.resolve("ui.boot_view_on_start").source, .default)
        XCTAssertTrue(s.warnings.first?.contains("line 3") == true, s.warnings.first ?? "")
        XCTAssertThrowsError(try s.writing("ui.theme", .string("dark")))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "[ui]\nboot_view_on_start = false\ntheme = [\"x\"]\n")
    }

    // MARK: 693 — the always-on daemon

    func testAlwaysOnIsOnByDefaultAndTheIdleTimeoutDefaultIsNever() throws {
        let on = try XCTUnwrap(DozableSettings.definition(SettingKey.alwaysOn))
        XCTAssertEqual(on.type, .bool)
        XCTAssertEqual(on.defaultValue, .bool(true), "the owner's decision: always on")
        XCTAssertEqual(on.environment, "DOZ_DAEMON_ALWAYS_ON")
        XCTAssertNil(on.flag)
        XCTAssertEqual(on.applies, .now, "the running daemon re-reads it at each look")
        XCTAssertTrue(on.editableInUI)
        let idle = try XCTUnwrap(DozableSettings.definition(SettingKey.idleTimeout))
        XCTAssertEqual(idle.defaultValue, .int(5), "700: 5 again — it applies only with always_on off; 0 disables it")
        XCTAssertTrue(idle.summary.contains("read only when daemon.always_on (the previous setting) is off"), idle.summary)
        XCTAssertTrue(on.summary.contains("daemon.idle_timeout_minutes (the next setting) has no effect"), on.summary)
        XCTAssertTrue(idle.summary.contains("0 disables the timeout"), idle.summary)
        // 700: the two are neighbours — the file, doz config show and the Settings page all follow the schema's order.
        let keys = DozableSettings.schema.map(\.key)
        let at = try XCTUnwrap(keys.firstIndex(of: SettingKey.alwaysOn))
        XCTAssertEqual(keys[at + 1], SettingKey.idleTimeout, "idle_timeout_minutes follows always_on")
        XCTAssertEqual(keys[at + 2], SettingKey.loginItem, "login_item after them")
        XCTAssertNil(DozableSettings.definition("daemon.idle_exit"), "no second idle knob")
        // 694: the login item — ask by default, no environment variable (consent is never an environment value).
        let li = try XCTUnwrap(DozableSettings.definition(SettingKey.loginItem))
        XCTAssertEqual(li.defaultValue, .string("ask"))
        XCTAssertNil(li.environment)
        XCTAssertEqual(li.applies, .now)
        XCTAssertFalse(li.editableInUI, "set on the Mac only — never from the dashboard (a LAN device must not add a LaunchAgent)")
        let s = DozableSettings.load(environment: env)
        XCTAssertTrue(s.bool(SettingKey.alwaysOn))
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 5)
        XCTAssertNil(s.daemonIdleWarning, "the defaults need no warning")
        var e = env
        e["DOZ_DAEMON_ALWAYS_ON"] = "off"
        XCTAssertFalse(DozableSettings.load(environment: e).bool(SettingKey.alwaysOn))
        XCTAssertEqual(DozableSettings.load(environment: e).resolve(SettingKey.alwaysOn).source, .env)
    }

    /// 700: always-on off AND the timeout 0 is the one combination warned — in the same words everywhere; the defaults,
    /// off with a timeout and on with any timeout are not. An explicit 0 stays 0.
    func testTheDaemonIdleWarning() throws {
        try write("[daemon]\nidle_timeout_minutes = 5\n")
        var s = DozableSettings.load(environment: env)
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 5)
        XCTAssertTrue(s.bool(SettingKey.alwaysOn))
        XCTAssertNil(s.daemonIdleWarning, "always on, 5 minutes: nothing to warn (the timeout simply has no effect)")
        s = try s.writing(SettingKey.alwaysOn, .bool(false))
        XCTAssertNil(s.daemonIdleWarning, "off with 5 minutes: it exits after 5")
        s = try s.writing(SettingKey.idleTimeout, nil)
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 5, "unset: the default, 5")
        XCTAssertNil(s.daemonIdleWarning)
        s = try s.writing(SettingKey.idleTimeout, .int(0))
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 0, "an explicit 0 stays 0")
        XCTAssertEqual(s.daemonIdleWarning, "Warning: daemon.always_on is off and daemon.idle_timeout_minutes is 0, so the daemon will not switch off by idling. "
                       + "Once it is stopped it does not come back until the next doz command runs.")
        // The Settings page: the same sentence under BOTH rows, and on no other.
        let rows = s.report().settings
        XCTAssertEqual(rows.first { $0.key == SettingKey.alwaysOn }?.warning, s.daemonIdleWarning)
        XCTAssertEqual(rows.first { $0.key == SettingKey.idleTimeout }?.warning, s.daemonIdleWarning)
        XCTAssertTrue(rows.filter { $0.key != SettingKey.alwaysOn && $0.key != SettingKey.idleTimeout }.allSatisfy { $0.warning == nil })
        s = try s.writing(SettingKey.alwaysOn, .bool(true))
        XCTAssertNil(s.daemonIdleWarning, "always on: the 0 has no effect")
        XCTAssertTrue(s.report().settings.allSatisfy { $0.warning == nil })
        let text = try String(contentsOf: xdg.appendingPathComponent("doz/doz.toml"), encoding: .utf8)
        XCTAssertTrue(text.contains("\nidle_timeout_minutes = 0\n"), text)
        // The environment does the same.
        var e = env
        e["DOZ_DAEMON_ALWAYS_ON"] = "off"
        e["DOZ_DAEMON_IDLE"] = "0"
        try write("")
        XCTAssertNotNil(DozableSettings.load(environment: e).daemonIdleWarning)
        XCTAssertNil(DozableSettings.daemonIdleWarning(alwaysOn: false, idleTimeoutMinutes: 5))
        XCTAssertNil(DozableSettings.daemonIdleWarning(alwaysOn: true, idleTimeoutMinutes: 0))
    }

    // MARK: precedence

    func testPrecedenceFlagEnvFileDefaultEachWithItsSource() throws {
        try write("[daemon]\nidle_timeout_minutes = 30\n[store]\npath = \"/from/file\"\n")
        var e = env
        var s = DozableSettings.load(environment: e)
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").value, .int(30))
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").source, .mac)
        XCTAssertEqual(s.resolve("ui.theme").source, .default)
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 30)
        e["DOZ_DAEMON_IDLE"] = "7"
        s = DozableSettings.load(environment: e)
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").value, .int(7))
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").source, .env)
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").fileValue, .int(30), "the file's value is still known")
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 7)
        XCTAssertEqual(s.idleTimeoutMinutes(flag: 0.05), 0.05, "the flag wins")
        e["DOZ_DAEMON_IDLE"] = "0.5"
        s = DozableSettings.load(environment: e)
        XCTAssertEqual(s.idleTimeoutMinutes(flag: nil), 0.5, "a fractional environment value works as it always did")
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").source, .env)
        e["DOZ_DAEMON_IDLE"] = "soon"
        s = DozableSettings.load(environment: e)
        XCTAssertEqual(s.resolve("daemon.idle_timeout_minutes").source, .mac, "an environment value that does not parse is skipped")
        let flagged = s.resolve("store.path", flag: .string("/from/flag"))
        XCTAssertEqual(flagged.source, .flag)
        XCTAssertEqual(flagged.value, .string("/from/flag"))
        let row = s.report(flags: ["store.path": .string("/from/flag")]).settings.first { $0.key == "store.path" }!
        XCTAssertEqual(row.source, .flag)
        XCTAssertFalse(row.editable)
    }

    func testTheStoreFollowsFlagEnvFileDefault() throws {
        try write("[store]\npath = \"~/from-file\"\n")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(DozableStore.resolve("/flag", environment: env.merging(["DOZ_STORE": "/env"]) { a, _ in a }).root.path, "/flag")
        XCTAssertEqual(DozableStore.resolve(nil, environment: env.merging(["DOZ_STORE": "/env"]) { a, _ in a }).root.path, "/env")
        XCTAssertEqual(DozableStore.resolve(nil, environment: env).root.path, home + "/from-file")
        XCTAssertEqual(DozableStore.resolve(nil, environment: [:]).root.path, home + "/Library/Application Support/doz")
    }

    func testNewSandboxDefaultsComeFromTheSettings() throws {
        try write("""
        [defaults]
        cpus = 6
        nat_subnet = "192.168.77.0/24"
        [images.lab]
        memory_mib = 3072
        network = "nat"
        [images.pi]
        network = "locked"
        [kernel]
        cache = "/kernels"
        """)
        let store = DozableStore(root: xdg.appendingPathComponent("store"))
        let (lab, _) = try DozableImages.spec(name: "a", options: CreateOptions(image: "lab"), store: store, environment: env)
        XCTAssertEqual(lab.cpus, 6)
        XCTAssertEqual(lab.memoryMiB, 3072)
        XCTAssertEqual(lab.network, .nat)
        XCTAssertEqual(lab.subnet, "192.168.77.0/24")
        XCTAssertEqual(lab.kernelCacheDirectory?.path, "/kernels")
        let (pi, _) = try DozableImages.spec(name: "b", options: CreateOptions(image: "pi"), store: store, environment: env)
        XCTAssertEqual(pi.network, .proxied(.permissions(["model", "vendor:pi", "sources:pi"], preset: "locked")), "597: Locked = the model only, by name (617: + its own site; 618: + its other model sources)")
        XCTAssertEqual(pi.memoryMiB, 2048, "unset: the default")
        let (flags, _) = try DozableImages.spec(name: "c", options: CreateOptions(image: "lab", cpus: 1, memoryMiB: 512, network: "bake"),
                                               store: store, environment: env.merging(["DOZ_SUBNET": "10.9.0.0/24", "DOZ_KERNEL_CACHE": "/env-k"]) { a, _ in a })
        XCTAssertEqual(flags.cpus, 1, "the flag wins")
        XCTAssertEqual(flags.memoryMiB, 512)
        XCTAssertEqual(flags.network, .proxied(.bake))
        XCTAssertEqual(flags.kernelCacheDirectory?.path, "/env-k", "the environment wins over the file")
        XCTAssertEqual(DozableSettings.imageKeys(imageSpecName: nil).memory, "images.lab.memory_mib")
        XCTAssertEqual(DozableSettings.imageKeys(imageSpecName: "pi").network, "recipes.earendil-works.pi.network")
    }

    func testClaudePermissionsReachOnlyAClaudeCodeSessionAndNeverOverTheCallers() throws {
        let ask = DozableSettings(text: "[claude]\npermissions = \"ask\"\n")
        let skip = DozableSettings(text: nil)
        XCTAssertEqual(HostCore.withClaudePermissions(["A": "1"], imageSpec: "claude-code", settings: ask), ["A": "1", "DOZ_CLAUDE_PERMISSIONS": "ask"])
        XCTAssertEqual(HostCore.withClaudePermissions([:], imageSpec: "pi", settings: ask), [:])
        XCTAssertEqual(HostCore.withClaudePermissions([:], imageSpec: nil, settings: ask), [:])
        XCTAssertEqual(HostCore.withClaudePermissions([:], imageSpec: "claude-code", settings: skip), [:], "the default adds nothing")
        XCTAssertEqual(HostCore.withClaudePermissions(["DOZ_CLAUDE_PERMISSIONS": "skip"], imageSpec: "claude-code", settings: ask),
                       ["DOZ_CLAUDE_PERMISSIONS": "skip"], "the caller's -e wins")
    }

    func testKeepaliveIsTheChoiceOfAStoreThatHasNotMadeOne() throws {
        let store = DozableStore(root: xdg.appendingPathComponent("store"))
        let on = AccountStore(store: store, settings: DozableSettings(text: "[daemon]\nkeepalive = true\n"))
        XCTAssertTrue(on.load().keepalive, "a new store: the setting")
        var f = on.load()
        f.keepalive = false
        try on.save(f)
        XCTAssertFalse(on.load().keepalive, "the store's own choice wins")
        XCTAssertFalse(AccountStore(store: DozableStore(root: xdg.appendingPathComponent("other"))).load().keepalive)
    }

    // MARK: validation

    func testValuesAreCheckedAgainstTheirTypeAndRange() throws {
        func parse(_ k: String, _ t: String) throws -> TOMLValue { try XCTUnwrap(DozableSettings.definition(k)).parse(t) }
        XCTAssertEqual(try parse("ui.boot_view_on_start", "off"), .bool(false))
        XCTAssertEqual(try parse("ui.terminal_font_size", "16"), .int(16))
        XCTAssertEqual(try parse("ui.split_default", "watch"), .string("watch"))
        XCTAssertEqual(try parse("defaults.nat_subnet", ""), .string(""))
        XCTAssertEqual(try parse("kernel.path", "~/k/vmlinux"), .string("~/k/vmlinux"))
        for (k, t) in [("ui.boot_view_on_start", "maybe"), ("ui.terminal_font_size", "8"), ("ui.terminal_font_size", "33"),
                       ("ui.terminal_font_size", "1.5"), ("ui.split_default", "tab"), ("ui.theme", "Dark"), ("daemon.idle_timeout_minutes", "-1"),
                       ("defaults.cpus", "0"), ("defaults.cpus", "65"), ("images.lab.memory_mib", "100"), ("images.pi.network", "wide-open"),
                       ("defaults.nat_subnet", "10.0.0.0"), ("defaults.nat_subnet", "300.0.0.0/24"), ("defaults.nat_subnet", "10.0.0.0/4"),
                       ("kernel.path", "relative/k"), ("store.path", "/a\nb"), ("claude.permissions", "yolo")] {
            XCTAssertThrowsError(try parse(k, t), "\(k) = \(t)")
        }
        XCTAssertThrowsError(try DozableSettings.definition("ui.theme")!.validate(.int(1)))
        XCTAssertThrowsError(try DozableSettings(text: nil, url: file).writing("ui.nope", .bool(true)))
    }

    // MARK: writing

    func testWritingIsAtomicPrivateAndRegeneratesTheWholeFile() throws {
        var s = DozableSettings.load(environment: env)
        XCTAssertEqual(s.url, file)
        XCTAssertFalse(s.fileExists)
        s = try s.writing("ui.boot_view_on_start", .bool(true))
        XCTAssertTrue(s.fileExists)
        XCTAssertEqual(s.resolve("ui.boot_view_on_start").source, .mac)
        XCTAssertTrue(s.bool(SettingKey.bootViewOnStart))
        var st = stat()
        XCTAssertEqual(stat(file.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
        XCTAssertEqual(stat(file.deletingLastPathComponent().path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o700)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("\nboot_view_on_start = true\n"))
        for d in DozableSettings.schema where d.key != "ui.boot_view_on_start" && d.agent == nil {
            XCTAssertTrue(text.contains("\n# \(d.name) = "), "\(d.key) still listed")
        }
        s = try s.writing("defaults.cpus", .int(8))
        s = try s.writing("ui.boot_view_on_start", nil)
        XCTAssertEqual(s.fileValues, ["defaults.cpus": .int(8)])
        XCTAssertEqual(s.resolve("ui.boot_view_on_start").source, .default)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["doz.toml"], "no temp file left behind")
    }

    func testTheFileIsFoundTheXDGWay() {
        XCTAssertEqual(DozableSettings.fileURL(environment: ["XDG_CONFIG_HOME": "/x", "HOME": "/h"])?.path, "/x/doz/doz.toml")
        XCTAssertEqual(DozableSettings.fileURL(environment: ["XDG_CONFIG_HOME": "relative", "HOME": "/h"])?.path, "/h/.config/doz/doz.toml",
                       "a relative XDG_CONFIG_HOME is ignored (the XDG rule)")
        XCTAssertEqual(DozableSettings.fileURL(environment: ["HOME": "/h"])?.path, "/h/.config/doz/doz.toml")
        XCTAssertNil(DozableSettings.fileURL(environment: [:]))
        XCTAssertEqual(DozableSettings.load(environment: [:]).resolve("ui.theme").source, .default)
    }

    /// 840 (owner): neutral is the frame theme's default instead of plain — and a theme someone set keeps it: the file
    /// holds only set values, so an explicit plain (or any other) stays, and the file's written form keeps it uncommented.
    func testTheFrameThemeDefaultsToNeutralAndAnExplicitThemeStays() throws {
        let d = try XCTUnwrap(DozableSettings.definition(SettingKey.terminalFrameTheme))
        XCTAssertEqual(d.defaultValue, .string("neutral"))
        guard case .choice(let c) = d.type else { return XCTFail("a choice") }
        XCTAssertEqual(c, ["neutral", "plain", "inverse", "gradient", "segments", "badges", "rule"])
        let unset = DozableSettings(text: "[ui]\nterminal_frame = \"on\"\n")
        XCTAssertEqual(unset.string(SettingKey.terminalFrameTheme), "neutral")
        XCTAssertEqual(unset.resolve(SettingKey.terminalFrameTheme).source, .default)
        for t in ["plain", "inverse", "rule"] {
            let set = DozableSettings(text: "[ui]\nterminal_frame_theme = \"\(t)\"\n")
            XCTAssertEqual(set.string(SettingKey.terminalFrameTheme), t, "an explicit \(t) stays \(t)")
            XCTAssertEqual(TerminalFrame.theme(setting: set.string(SettingKey.terminalFrameTheme)).rawValue, t)
            XCTAssertTrue(DozableSettings.render(values: [SettingKey.terminalFrameTheme: .string(t)]).contains("\nterminal_frame_theme = \"\(t)\""),
                          "written back as set, uncommented")
        }
        XCTAssertTrue(DozableSettings.render(values: [:]).contains("# terminal_frame_theme = \"neutral\""), "the default, commented")
        XCTAssertEqual(TerminalFrame.theme(setting: unset.string(SettingKey.terminalFrameTheme)), .neutral)
        XCTAssertEqual(DozableSettings(text: nil, environment: ["DOZ_TERMINAL_FRAME_THEME": "plain"]).string(SettingKey.terminalFrameTheme), "plain")
    }

    /// 843: the border row's setting — on by default (neutral as shipped), off writable and kept, the env over the file.
    func testTheFrameBorderSetting() throws {
        let d = try XCTUnwrap(DozableSettings.definition(SettingKey.terminalFrameBorder))
        XCTAssertEqual(d.defaultValue, .string("on"))
        XCTAssertEqual(DozableSettings(text: nil).string(SettingKey.terminalFrameBorder), "on")
        let off = DozableSettings(text: "[ui]\nterminal_frame_border = \"off\"\n")
        XCTAssertEqual(off.string(SettingKey.terminalFrameBorder), "off")
        XCTAssertEqual(DozableSettings(text: "[ui]\nterminal_frame_border = \"off\"\n", environment: ["DOZ_TERMINAL_FRAME_BORDER": "on"])
            .string(SettingKey.terminalFrameBorder), "on", "the environment over the file")
        XCTAssertTrue(DozableSettings.render(values: [SettingKey.terminalFrameBorder: .string("off")]).contains("\nterminal_frame_border = \"off\""))
        XCTAssertTrue(DozableSettings.render(values: [:]).contains("# terminal_frame_border = \"on\""))
    }
}
