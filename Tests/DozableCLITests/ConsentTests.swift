import XCTest
@testable import DozableHost

/// 790b: standing consent — needed only for No fence + a bypass; for a NORMALISED command (program, permission mode, model,
/// folder, fence; never the session id, a resume or a display name); voided by any change to those; kept in the store's
/// consents.json; never set by an environment value or a space file (only the daemon's consent-give writes it).
final class ConsentTests: XCTestCase {
    let claude = ["claude", "--session-id", "11111111-2222-3333-4444-555555555555", "--remote-control", "admin",
                  "--permission-mode", "bypassPermissions", "--model", "opus"]

    func testOnlyNoFenceWithABypassNeedsOne() {
        XCTAssertTrue(StartConsent.needed(argv: claude, fenced: false))
        XCTAssertFalse(StartConsent.needed(argv: claude, fenced: true), "a Fenced agent needs none")
        XCTAssertFalse(StartConsent.needed(argv: ["claude", "--model", "opus"], fenced: false), "no bypass: none")
        XCTAssertTrue(StartConsent.needed(argv: ["claude", "--dangerously-skip-permissions"], fenced: false))
    }

    func testTheCommandIsNormalised() {
        let a = StartConsent.normalise(argv: claude, workdir: "/tmp", fenced: false)
        XCTAssertEqual(a.program, "claude")
        XCTAssertEqual(a.permissionMode, "bypassPermissions")
        XCTAssertEqual(a.model, "opus")
        XCTAssertEqual(a.fence, "no-fence")
        XCTAssertEqual(a.folder, URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path)
        // What a resumed Claude's command looks like: --resume for --session-id, another display name — the same consent.
        let resumed = ["/Users/x/.local/bin/claude", "--resume", "11111111-2222-3333-4444-555555555555", "--name", "admin-2",
                       "--remote-control", "admin-2", "--permission-mode=bypassPermissions", "--model=opus"]
        XCTAssertEqual(StartConsent.normalise(argv: resumed, workdir: "/tmp", fenced: false).sha256, a.sha256,
                       "the session id, a resume and the display name are not consented parts")
        let env = ["env", "FOO=1", "claude", "--permission-mode", "bypassPermissions", "--model", "opus"]
        XCTAssertEqual(StartConsent.normalise(argv: env, workdir: "/tmp", fenced: false).sha256, a.sha256, "env NAME=VALUE in front is not the program")
    }

    func testAChangeToAnyPartVoidsIt() throws {
        let store = try scratch()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let cmd = StartConsent.normalise(argv: claude, workdir: "/tmp", fenced: false)
        try StartConsent.give(store, subject: "@mac/admin", command: cmd, by: "terminal")
        let file = StartConsent.read(store)
        XCTAssertEqual(file.version, 1)
        guard case .valid(let r) = StartConsent.check(file, subject: "@mac/admin", command: cmd, needed: true) else { return XCTFail("valid") }
        XCTAssertEqual(r.by, "terminal")
        XCTAssertTrue(r.bypass)
        XCTAssertEqual(r.fence, "no-fence")
        let changes: [(String, StartConsent.Command)] = [
            ("its permission mode", StartConsent.normalise(argv: ["claude", "--permission-mode", "acceptEdits", "--model", "opus"], workdir: "/tmp", fenced: false)),
            ("its model", StartConsent.normalise(argv: ["claude", "--permission-mode", "bypassPermissions", "--model", "sonnet"], workdir: "/tmp", fenced: false)),
            ("its folder", StartConsent.normalise(argv: claude, workdir: "/usr", fenced: false)),
            ("its fence", StartConsent.normalise(argv: claude, workdir: "/tmp", fenced: true)),
            ("its program", StartConsent.normalise(argv: ["codex", "--permission-mode", "bypassPermissions", "--model", "opus"], workdir: "/tmp", fenced: false)),
        ]
        for (what, c) in changes {
            guard case .voided(let why) = StartConsent.check(file, subject: "@mac/admin", command: c, needed: true) else { XCTFail("voided by \(what)"); continue }
            XCTAssertTrue(why.contains(what), "\(why) names \(what)")
        }
        XCTAssertEqual(StartConsent.check(file, subject: "@mac/other", command: cmd, needed: true), .missing, "another agent's is not this one's")
        XCTAssertEqual(StartConsent.check(file, subject: "@mac/admin", command: cmd, needed: false), .notNeeded)
        // The file: 0600.
        let mode = (try FileManager.default.attributesOfItem(atPath: StartConsent.url(store).path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600)
        XCTAssertTrue(try StartConsent.revoke(store, subject: "@mac/admin"))
        XCTAssertEqual(StartConsent.check(StartConsent.read(store), subject: "@mac/admin", command: cmd, needed: true), .missing)
        XCTAssertFalse(try StartConsent.revoke(store, subject: "@mac/admin"))
    }

    func testNeverFromTheEnvironmentOrASpaceFile() throws {
        let store = try scratch()
        defer { try? FileManager.default.removeItem(at: store.root) }
        setenv("DOZ_CONSENT", "@mac/admin", 1)
        setenv("DOZ_START_AT_LOGIN_CONSENT", "1", 1)
        defer { unsetenv("DOZ_CONSENT"); unsetenv("DOZ_START_AT_LOGIN_CONSENT") }
        let cmd = StartConsent.normalise(argv: claude, workdir: "/tmp", fenced: false)
        XCTAssertEqual(StartConsent.check(StartConsent.read(store), subject: "@mac/admin", command: cmd, needed: true), .missing,
                       "no environment value gives a consent")
        // Structurally: the ONE writer is the daemon's consent-give (a terminal's or this Mac's browser's request); no
        // setting, space file, up, keeper or login start calls it.
        let host = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        var writers: [String] = []
        for dir in ["DozableHost", "DozableCLI", "DozableWeb"] {
            let d = host.appendingPathComponent(dir)
            for f in (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [] where f.hasSuffix(".swift") {
                let t = (try? String(contentsOf: d.appendingPathComponent(f), encoding: .utf8)) ?? ""
                if t.contains("StartConsent.give(") { writers.append(f) }
            }
        }
        // 791m: keeping is consenting — nothing writes a 790b consent any more (consents.json is only read, once, and
        // folded into "kept, by you"); `consent-give` is an alias that keeps the agent.
        XCTAssertEqual(writers, [], "nothing writes a consent now")
        let login = try String(contentsOf: host.appendingPathComponent("DozableHost/HostCore+Login.swift"), encoding: .utf8)
        XCTAssertTrue(login.contains("keeping is consenting"), "consent-give is the keep's alias")
        for f in ["SpaceUp.swift", "SpaceIntent.swift", "SpaceDozable.swift", "HostCore+Keep.swift"] {
            let t = (try? String(contentsOf: host.appendingPathComponent("DozableHost/" + f), encoding: .utf8)) ?? ""
            XCTAssertFalse(t.contains("consentGive") || t.contains("StartConsent.give"), "\(f) never gives a consent")
        }
    }

    func testTheQuestionIsOnePlainLine() {
        let q = StartConsent.question("admin", StartConsent.normalise(argv: claude, workdir: "/tmp", fenced: false))
        XCTAssertFalse(q.contains("\n"))
        XCTAssertTrue(q.contains("No fence") && q.contains("as you") && q.contains("bypassPermissions"))
        for word in ["session", "bot", "worker", "daemon", "unfenced"] { XCTAssertFalse(q.lowercased().contains(word), "never '\(word)' on screen") }
    }

    private func scratch() throws -> DozableStore {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("doz-consent-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return DozableStore(root: root)
    }

    /// 790a-fix: the keeper restarts a No-fence bypass agent only with a valid consent; a Fenced or non-bypass one as before.
    func testTheKeepersRestartNeedsAConsentToo() throws {
        let store = try scratch()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let none = StartConsent.read(store)
        let why = StartConsent.keeperRefusal(none, subject: "@mac/admin", argv: claude, workdir: "/tmp", fenced: false, command: "doz-dev")
        XCTAssertEqual(why, "stopped: restarting it needs your consent (doz-dev sessions consent @mac admin --start-at-login)")
        XCTAssertNil(StartConsent.keeperRefusal(none, subject: "@mac/admin", argv: claude, workdir: "/tmp", fenced: true, command: "doz"), "Fenced: restarts")
        XCTAssertNil(StartConsent.keeperRefusal(none, subject: "@mac/admin", argv: ["claude", "--model", "opus"], workdir: "/tmp", fenced: false, command: "doz"),
                     "no bypass: restarts")
        XCTAssertTrue(StartConsent.keeperRefusal(none, subject: "team/ana", argv: claude, workdir: "/tmp", fenced: false, command: "doz")?
            .contains("doz agent consent team/ana --start-at-login") == true)
        try StartConsent.give(store, subject: "@mac/admin", command: StartConsent.normalise(argv: claude, workdir: "/tmp", fenced: false), by: "terminal")
        XCTAssertNil(StartConsent.keeperRefusal(StartConsent.read(store), subject: "@mac/admin", argv: claude, workdir: "/tmp", fenced: false, command: "doz"))
        let changed = ["claude", "--permission-mode", "bypassPermissions", "--model", "sonnet"]
        XCTAssertTrue(StartConsent.keeperRefusal(StartConsent.read(store), subject: "@mac/admin", argv: changed, workdir: "/tmp", fenced: false, command: "doz")?
            .contains("needs your consent again") == true, "a changed command needs it again")
    }

    func testTheCommandNameIsTheInvokedOne() {
        XCTAssertEqual(CommandName.of([:]), "doz")
        XCTAssertEqual(CommandName.of(["DOZ_COMMAND_NAME": "doz-dev"]), "doz-dev")
        for bad in ["", "rm -rf /", "a;b", "-x", String(repeating: "a", count: 40)] { XCTAssertEqual(CommandName.of(["DOZ_COMMAND_NAME": bad]), "doz", bad) }
    }

    /// 928: restarting a held session with the built-in's own flags (its permissions bypassed) — rule 2's ceiling, by who
    /// and fence; a kept one stays kept only when you did it (an agent's upgrade raises it past what it was kept for).
    func testTheBuiltInsFlagsByWhoAndFence() {
        let helper = Acting.agent(workspace: "t", name: "helper", trusted: false)
        for fenced in [false, true] {
            XCTAssertNil(ActingFor.builtInRefusal(.you, agent: "x", fenced: fenced, agentsActAsYou: false))
            XCTAssertNil(ActingFor.builtInRefusal(.agent(workspace: "t", name: "gm", trusted: true), agent: "x", fenced: fenced, agentsActAsYou: false))
            XCTAssertNil(ActingFor.builtInRefusal(.claudeCode(nil), agent: "x", fenced: fenced, agentsActAsYou: true))
            XCTAssertNil(ActingFor.builtInRefusal(.runsAsYou("gm"), agent: "x", fenced: fenced, agentsActAsYou: true))
            XCTAssertNotNil(ActingFor.builtInRefusal(.claudeCode(nil), agent: "x", fenced: fenced, agentsActAsYou: false), "the switch off")
            let r = ActingFor.builtInRefusal(helper, agent: "x", fenced: fenced, agentsActAsYou: true)
            XCTAssertTrue(r?.contains("helper may not restart x") == true && r?.contains("bypass") == true, r ?? "")
            // The same ceiling as keeping a bypassed agent.
            for who in [Acting.you, .claudeCode(nil), helper, .agent(workspace: "t", name: "gm", trusted: true)] {
                for on in [false, true] {
                    XCTAssertEqual(ActingFor.builtInRefusal(who, agent: "x", fenced: fenced, agentsActAsYou: on) == nil,
                                   ActingFor.keepRefusal(who, agent: "x", fenced: fenced, bypass: true, agentsActAsYou: on) == nil, "\(who) \(fenced) \(on)")
                }
            }
        }
        XCTAssertTrue(ActingFor.builtInKeepsKeep(.you))
        XCTAssertFalse(ActingFor.builtInKeepsKeep(.claudeCode("x")), "an agent's upgrade voids kept")
        XCTAssertFalse(ActingFor.builtInKeepsKeep(.agent(workspace: "t", name: "gm", trusted: true)))
        // What it was kept for (plain agy) → the built-in: more powerful (it now bypasses its permissions).
        let kept = StartConsent.normalise(argv: ["agy", "-c"], workdir: "/w", fenced: false)
        let now = StartConsent.normalise(argv: ["agy", "--dangerously-skip-permissions", "--settings", #"{"enableTerminalSandbox":false}"#, "-c"], workdir: "/w", fenced: false)
        XCTAssertEqual(ActingFor.raised(from: kept, to: now), "it now bypasses its permissions")
        XCTAssertNil(ActingFor.raised(from: now, to: now), "saved again for you: not raised")
    }
}
