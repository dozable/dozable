import DozableChat
import Foundation
import XCTest
@testable import DozableHost
@testable import DozableCLI

/// 791d: space/3.2 (loop 717's SP32; model v3's persistence by owner) — `lives: workspace | run` with the per-version
/// default (space/3 and 3.1 with nothing: run; 3.2 with nothing: workspace), first-class `places:`, `where: PLACE`, the
/// dependency rule, `restart: always`, `keep:`, `schedules:`, an agent's `folders:` and `home:`,
/// `agent_defaults.instructions`, `brief.criteria`; the migration (`SpaceDozable.lift32`: what `doz workspace doc` writes)
/// and the way back for the picture (`lower32`). The exact words of each refusal are the vectors
/// (`SpaceValidationTableTests.testEveryRowOfTheSpace32Vectors`, `Fixtures/space32/validation-errors-3.2.json`).
final class Space32Tests: XCTestCase {
    let loc0 = SpaceLocator(sources: [], origins: [:])
    static let fixtures = Pins.packageRoot.appendingPathComponent("Tests/DozableCLITests/Fixtures/space32")

    func check(_ yaml: String) -> (problems: [SpaceProblem], model: SpaceModel, doc: JValue) {
        let (doc, lines, parse) = SpaceResolver.parse(yaml, name: "t.space.yaml")
        XCTAssertTrue(parse.isEmpty, parse.map(\.text).joined(separator: "\n"))
        let loc = SpaceLocator(sources: [SpaceSource(path: "/x/t.space.yaml", name: "t.space.yaml", kind: "space", sha256: "")], origins: lines)
        let (p, m) = SpaceValidator.checkMerged(doc ?? .object([]), loc)
        return (p, m, doc ?? .object([]))
    }

    func intent(_ yaml: String) -> SpaceIntent {
        let c = check(yaml)
        XCTAssertEqual(c.problems.filter(\.isError).map(\.text), [])
        return SpaceIntent.compile(c.model, c.doc, loc0)
    }

    static let head = "doz: space/3.2\nspace: app\nowner: ada\nbrief: B.md\n"

    func testTheTeamFixtureUsesEveryKeyAndPlans() throws {
        let r = SpaceResolver().resolve(Self.fixtures.appendingPathComponent("team.workspace.yaml").path)
        let (problems, model) = r.check()
        XCTAssertEqual(problems.filter(\.isError).map(\.text), [])
        let m = try XCTUnwrap(model)
        let i = SpaceIntent.compile(m, r.filled, loc0)
        XCTAssertEqual(i.format, "space/3.2")
        XCTAssertTrue(i.isStanding, "space/3.2 with nothing said lives with the workspace")
        XCTAssertEqual(Set(i.runLifetime ?? []), ["agent:reviewer", "room:team-review", "sandbox:team-scratch"])
        let keeper = try XCTUnwrap(i.agents.first { $0.name == "keeper" })
        XCTAssertEqual(keeper.restart, "always")
        XCTAssertEqual(keeper.keep, true, "restart: always keeps it")
        XCTAssertEqual(keeper.keepAtLogin, true, "keep: is first-class")
        XCTAssertTrue(i.risks.contains { $0.setting == "brief.criteria.ci-green.check (runs-commands)" }, "\(i.risks)")
        XCTAssertFalse(i.risks.contains { $0.setting.contains("criteria.notes") }, "a criterion with no check runs nothing")
        // 791f: schedules are added by up — their prompt_file read by the CLI (its text arrives as the prompt).
        let loop = try XCTUnwrap(i.ownedSchedules?.first { $0.name == "review-loop" })
        XCTAssertEqual(loop.to, "keeper")
        XCTAssertEqual(loop.at, ":04,:19,:34,:49")
        XCTAssertEqual(loop.quiet, "20:00-06:00")
        XCTAssertEqual(loop.zone, "Australia/Sydney")
        XCTAssertEqual(loop.prompt, "Review the loop: read the board, then post what moved.")
        XCTAssertNil(loop.promptFile)
        let morning = try XCTUnwrap(i.ownedSchedules?.first { $0.name == "morning" })
        XCTAssertEqual(morning.every, 86400)
        XCTAssertNil(morning.zone, "this Mac's zone")
        XCTAssertFalse(i.notes.contains { $0.hasPrefix("schedule ") }, "no longer a later version: \(i.notes)")
        XCTAssertTrue(i.refusals.isEmpty, "\(i.refusals)")
        let steps = SpaceUp.plan(i, facts: SpaceFacts(known: true, home: "/Users/ada", projectsDir: "/Users/ada/doz-workspaces", owner: "ada"),
                                 specSHA: "x", sources: []).steps.filter { $0.kind == "schedule" }
        XCTAssertEqual(steps.map(\.subject), ["schedule morning", "schedule review-loop"])
        XCTAssertEqual(steps.last?.text, "send the schedule review-loop to keeper at :04,:19,:34,:49, quiet 20:00–06:00 Australia/Sydney; typed only when it is idle")
        XCTAssertTrue(steps.first?.text.contains("\(TimeZone.current.identifier) (this Mac's)") == true, "the Mac's zone named")
        XCTAssertTrue(i.notes.contains { $0.hasPrefix("agent keeper: directs builder, reviewer — recorded") })
        XCTAssertFalse(i.notes.contains { $0.contains("comes in a later version") && $0.contains("at_login") }, "start at login is applied (790b)")
        for said in ["agent_defaults.instructions is recorded", "brief.criteria is recorded"] {
            XCTAssertTrue(i.notes.contains { $0.hasPrefix(said) }, "\(said) — \(i.notes)")
        }
        // 791e: home and folders are applied now — on the agent, never a "later" note.
        XCTAssertEqual(keeper.home, true)
        XCTAssertEqual(keeper.folders, ["app", "notes"])
        XCTAssertFalse(i.notes.contains { $0.contains("home: is recorded") || $0.contains("folders: is recorded") }, "\(i.notes)")
        XCTAssertEqual(i.places?.map(\.name).prefix(2), ["lab", "scratch"], "the first-class places: are the places")
        XCTAssertTrue(SpaceDozable.deprecatedUses(r.merged).isEmpty, "\(SpaceDozable.deprecatedUses(r.merged))")
    }

    /// 791f: a prompt_file the CLI could not read stays a path — the plan refuses it (the daemon opens no file a space names).
    func testAScheduleWhosePromptFileCannotBeReadIsRefused() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("doz-s32-\(getpid())-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "brief\n".write(to: dir.appendingPathComponent("B.md"), atomically: true, encoding: .utf8)
        let yaml = Self.head + """
        agents:
          lead: { kind: claude-code, prompt: x }
        schedules:
          loop: { to: lead, every: 15m, prompt_file: nowhere.md }
        """
        try yaml.write(to: dir.appendingPathComponent("app.workspace.yaml"), atomically: true, encoding: .utf8)
        let r = SpaceResolver().resolve(dir.appendingPathComponent("app.workspace.yaml").path)
        let (problems, model) = r.check()
        XCTAssertEqual(problems.filter(\.isError).map(\.text), [])
        let i = SpaceIntent.compile(try XCTUnwrap(model), r.filled, loc0)
        XCTAssertTrue(i.refusals.contains { $0.message.hasPrefix("schedule loop: its prompt_file ") && $0.message.contains("nowhere.md could not be read") }, "\(i.refusals)")
        XCTAssertNil(i.ownedSchedules)
    }

    func plan(_ yaml: String, owner: String = "ada") -> SpacePlan {
        let i = intent(yaml)
        let f = SpaceFacts(known: true, home: "/Users/ada", projectsDir: "/Users/ada/doz-workspaces", owner: owner, chatOn: true)
        return SpaceUp.plan(i, facts: f, specSHA: "x", sources: [])
    }

    /// 791d-fix (G1, G4): the plan says how each kept agent restarts, and that a No-fence one may need your consent.
    func testThePlanSaysHowAKeptAgentRestarts() {
        let p = plan(Self.head + """
        agents:
          f: { kind: claude-code, prompt: x, restart: on-failure }
          a: { kind: claude-code, prompt: y, restart: always }
          u: { kind: claude-code, prompt: z, restart: always, isolation: unfenced }
          b: { kind: claude-code, prompt: z, restart: always, isolation: unfenced, permissions: bypass }
        """)
        func text(_ n: String) -> String { p.steps.first { $0.subject == "agent \(n)" }?.text ?? "" }
        XCTAssertTrue(text("f").contains("kept running (restarted when it fails, not after it exits by itself)"), text("f"))
        XCTAssertTrue(text("a").contains("kept running (restarted whenever it exits)"), text("a"))
        XCTAssertFalse(text("a").contains("consent"), "a fenced agent needs no consent")
        XCTAssertTrue(text("u").contains("if it runs with bypass permissions, it needs your consent (\(CommandName.current) sessions consent @mac app-u --start-at-login)"), text("u"))
        XCTAssertTrue(text("b").contains("kept running (restarted whenever it exits) once you give consent (\(CommandName.current) sessions consent @mac app-b --start-at-login)"), text("b"))
    }

    /// 791d-fix (G5): the owner refusal says what to write and where the name comes from.
    func testTheOwnerRefusalSaysWhatToWrite() {
        let p = plan(Self.head, owner: "jscott")
        XCTAssertTrue(p.refusals.contains { $0.contains("write owner: jscott — your name in chat on this Mac") }, "\(p.refusals)")
    }

    func testThePerVersionDefault() {
        for v in ["space/3", "space/3.1"] {
            let i = intent("doz: \(v)\nspace: app\nowner: ada\nbrief: B.md\n")
            XCTAssertEqual(i.effectiveLifetime, "runs", "\(v) with nothing: as it always was")
        }
        XCTAssertEqual(intent(Self.head).effectiveLifetime, "standing", "space/3.2 with nothing: the workspace's")
        XCTAssertEqual(intent(Self.head + "lives: run\n").effectiveLifetime, "runs")
        XCTAssertEqual(SpaceDozable.effectiveLifetime(SpaceResolver.parse(Self.head, name: "t").0), "standing")
    }

    func testLivesWorkspaceInARunOwnedFileKeepsIt() throws {
        let i = intent(Self.head + """
        lives: run
        agents:
          w: { kind: claude-code, prompt: x, lives: workspace }
          h: { kind: claude-code, prompt: y }
        chat:
          rooms:
            app: { main: true, members: [owner, w], lives: workspace }
        """)
        XCTAssertFalse(i.isStanding)
        XCTAssertNotNil(i.agents.first { $0.name == "w" }?.memory, "kept, as persist: did")
        XCTAssertNil(i.agents.first { $0.name == "h" }?.memory)
        XCTAssertNotNil(i.rooms.first { $0.name == "app" }?.persisted)
        XCTAssertTrue(i.risks.contains { $0.setting == "agents.w.lives" }, "\(i.risks)")
    }

    func testTheDependencyRuleAllowsTheReverse() {
        // A run reviewer in a workspace place, a run room with a workspace member: what lives longer is not needed by it.
        let c = check(Self.head + """
        places:
          lab: { isolation: vm }
        agents:
          w: { kind: claude-code, prompt: x, where: lab }
          r: { kind: claude-code, prompt: y, where: lab, lives: run }
        chat:
          rooms:
            app: { main: true, members: [owner, w] }
            review: { lives: run, members: [owner, w, r] }
        """)
        XCTAssertEqual(c.problems.filter(\.isError).map(\.text), [])
    }

    func testTheHeldFormsAreReadWithANote() {
        let c = check(Self.head + "x-dozable: { places: { lab: { isolation: vm } } }\nagents:\n  w: { kind: claude-code, prompt: x, where: lab, x-dozable: { keep: {} } }\n")
        XCTAssertEqual(c.problems.filter(\.isError).map(\.text), [])
        let notes = SpaceDozable.deprecatedUses(c.doc)
        XCTAssertTrue(notes.contains { $0.contains("places") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.contains("keep") }, "\(notes)")
        XCTAssertTrue(check(Self.head + "persist: { w-memory: { agent: w } }\nagents:\n  w: { kind: claude-code, prompt: x }\n").problems.filter(\.isError).isEmpty)
        XCTAssertTrue(SpaceDozable.deprecatedUses(check(Self.head + "persist: { w-memory: { agent: w } }\nagents:\n  w: { kind: claude-code, prompt: x }\n").doc)
            .contains { $0.hasPrefix("persist: is read for this release only") })
    }

    /// The migration: every space/3 and 3.1 file of the corpus (the canonical workspaces, the 3.1 reference's spaces,
    /// this fixture folder's own `from-3.1`) lifted to 3.2 validates and plans the same: the same lifetime, the same
    /// things kept and removed, the same kept agents.
    func testEveryOlderFileLiftsTo32AndPlansTheSame() throws {
        let root = Pins.packageRoot
        var files: [String] = []
        for dir in ["canonical/workspace", "Tests/DozableCLITests/Fixtures/space31-reference/spaces", "Tests/DozableCLITests/Fixtures/space32"] {
            let e = FileManager.default.enumerator(atPath: root.appendingPathComponent(dir).path)
            while let f = e?.nextObject() as? String {
                if (f.hasSuffix(".workspace.yaml") || f.hasSuffix(".space.yaml")) && !f.contains("expected/") {
                    files.append(root.appendingPathComponent(dir).appendingPathComponent(f).path)
                }
            }
        }
        var compared = 0
        for f in files.sorted() {
            let r = SpaceResolver().resolve(f)
            guard !SpaceDozable.isV32(r.merged) else { continue }
            let (problems, model) = r.check()
            guard problems.filter(\.isError).isEmpty, let m = model else { continue }
            let before = SpaceIntent.compile(m, r.merged, loc0)
            let lifted = SpaceDozable.lift32(r.merged)
            XCTAssertEqual(SpaceDoc.string(SpaceDoc.member(lifted, "doz"))?.hasSuffix("/3.2"), true, f)
            let (p2, m2) = SpaceValidator.checkMerged(lifted, loc0)
            XCTAssertEqual(p2.filter(\.isError).map(\.text), [], f)
            let after = SpaceIntent.compile(m2, lifted, loc0)
            // What down keeps: persisted by name, or kept because the workspace owns it (a standing file's persist: entry
            // for something it keeps anyway is not written again in 3.2 — the same thing kept).
            func facts(_ i: SpaceIntent) -> [String] {
                func kept(_ kind: String, _ name: String, _ p: Bool) -> Bool { p || i.downLifetime(kind, name, declared: "run") == "persisted" }
                var out = ["lifetime \(i.effectiveLifetime)", "run \((i.runLifetime ?? []).sorted())"]
                for a in i.agents { out.append("agent \(a.name) external=\(a.external) kept=\(kept("agent", a.name, a.memory != nil)) keep=\(a.keep ?? false) where=\(a.sandbox ?? "-")") }
                for r in i.rooms { out.append("room \(r.chatRoom) kept=\(kept("room", r.chatRoom, r.persisted != nil))") }
                for x in i.folders { out.append("folder \(x.name) kept=\(kept("folder", x.name, x.persisted != nil))") }
                for x in i.sandboxes { out.append("sandbox \(x.name) kept=\(kept("sandbox", x.placeName, x.persisted != nil))") }
                out.append("paths \(i.persistedPaths.map(\.value))")
                return out
            }
            XCTAssertEqual(facts(after), facts(before), f)
            compared += 1
        }
        XCTAssertGreaterThanOrEqual(compared, 8, "the corpus was read")
    }

    func testTheFromFixtureLiftsToItsExpectedForm() throws {
        let from = try String(contentsOf: Self.fixtures.appendingPathComponent("from-3.1.workspace.yaml"), encoding: .utf8)
        let want = try String(contentsOf: Self.fixtures.appendingPathComponent("from-3.1.expected-3.2.yaml"), encoding: .utf8)
        let a = try XCTUnwrap(SpaceResolver.parse(from, name: "from").0)
        let b = try XCTUnwrap(SpaceResolver.parse(want, name: "want").0)
        XCTAssertEqual(SpaceDoc.text(SpaceDozable.lift32(a)), SpaceDoc.text(b))
        XCTAssertEqual(check(want).problems.filter(\.isError).map(\.text), [])
        XCTAssertEqual(SpaceDoc.text(SpaceDozable.lift32(b)), SpaceDoc.text(b), "lifting a 3.2 document changes nothing")
    }

    func testThePictureReadsA32DocumentInThe31Form() throws {
        let doc = try XCTUnwrap(SpaceResolver.parse(try String(contentsOf: Self.fixtures.appendingPathComponent("team.workspace.yaml"), encoding: .utf8), name: "t").0)
        let low = SpaceDozable.lower32(doc)
        XCTAssertEqual(SpaceDoc.string(SpaceDoc.member(low, "doz")), "space/3.1")
        XCTAssertNil(SpaceDoc.member(low, "lives"))
        XCTAssertEqual(SpaceDoc.string(SpaceDoc.at(low, "/x-dozable/lifetime")), "standing")
        XCTAssertEqual(SpaceDoc.string(SpaceDoc.at(low, "/agents/reviewer/x-dozable/lifetime")), "run")
        XCTAssertEqual(SpaceDoc.string(SpaceDoc.at(low, "/agents/keeper/restart")), "on-failure")
        XCTAssertNil(SpaceDoc.at(low, "/brief/criteria"))
        XCTAssertNotNil(SpaceDoc.at(low, "/x-dozable/places/lab"))
        XCTAssertNotNil(SpaceDoc.at(low, "/x-dozable/schedules/morning"))
        XCTAssertNotNil(SpacePicture.document(doc), "a 3.2 document is drawn from its lowered form")
    }
}
