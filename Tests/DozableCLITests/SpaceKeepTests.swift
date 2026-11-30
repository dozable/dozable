import DozableChat
import Foundation
import XCTest
@testable import DozableHost
@testable import DozableCLI

/// 790a: a space file keeps an agent running — `restart: on-failure` is applied (no longer "not applied"), the held
/// `x-dozable.keep: {at_login?}` says the same, `restart: no` beside `keep` is refused, a Sandbox agent's is noted only.
final class SpaceKeepTests: XCTestCase {
    let loc0 = SpaceLocator(sources: [], origins: [:])

    func check(_ yaml: String) -> (problems: [SpaceProblem], model: SpaceModel, doc: JValue) {
        let (doc, lines, parse) = SpaceResolver.parse(yaml, name: "t.space.yaml")
        XCTAssertTrue(parse.isEmpty, parse.map(\.text).joined(separator: "\n"))
        let loc = SpaceLocator(sources: [SpaceSource(path: "/x/t.space.yaml", name: "t.space.yaml", kind: "space", sha256: "")], origins: lines)
        let (p, m) = SpaceValidator.checkMerged(doc ?? .object([]), loc)
        return (p, m, doc ?? .object([]))
    }
    func errors(_ yaml: String) -> [String] { check(yaml).problems.filter(\.isError).map(\.message) }
    func intent(_ yaml: String) -> SpaceIntent {
        let c = check(yaml)
        XCTAssertEqual(c.problems.filter(\.isError).map(\.text), [])
        return SpaceIntent.compile(c.model, c.doc, loc0)
    }

    static let v31 = "doz: space/3.1\nspace: app\nowner: ada\nbrief: B.md\n"

    func testRestartOnFailureKeepsAnAgentOnThisMac() {
        let i = intent(Self.v31 + "agents:\n  w: { prompt: x, restart: on-failure }\n")
        XCTAssertEqual(i.agents.first { $0.name == "w" }?.keep, true)
        XCTAssertFalse(i.notes.contains { $0.contains("restart") && $0.contains("not applied") }, "\(i.notes)")
        let no = intent(Self.v31 + "agents:\n  w: { prompt: x, restart: \"no\" }\n")
        XCTAssertNil(no.agents.first { $0.name == "w" }?.keep)
        XCTAssertFalse(no.notes.contains { $0.contains("not applied") && $0.contains("restart") }, "\(no.notes)")
    }

    func testTheHeldKeepKey() {
        let i = intent(Self.v31 + "agents:\n  w: { prompt: x, x-dozable: { keep: {} } }\n")
        XCTAssertEqual(i.agents.first { $0.name == "w" }?.keep, true)
        let l = intent(Self.v31 + "agents:\n  w: { prompt: x, x-dozable: { keep: { at_login: true } } }\n")
        XCTAssertEqual(l.agents.first { $0.name == "w" }?.keepAtLogin, true)
        XCTAssertTrue(l.notes.contains { $0.contains("at_login — it starts again at login when the daemon does") }, "\(l.notes)")
        XCTAssertFalse(errors(Self.v31 + "agents:\n  w: { prompt: x, x-dozable: { keep: { at_login: yes } } }\n").isEmpty, "at_login is a boolean")
        XCTAssertFalse(errors(Self.v31 + "agents:\n  w: { prompt: x, x-dozable: { keep: { other: true } } }\n").isEmpty, "keep's keys are strict")
        XCTAssertFalse(errors(Self.v31 + "agents:\n  w: { prompt: x, keep: {} }\n").isEmpty, "keep is held: x-dozable only in 3.1")
    }

    func testRestartNoBesideKeepIsRefused() {
        let e = errors(Self.v31 + "agents:\n  w: { prompt: x, restart: \"no\", x-dozable: { keep: {} } }\n")
        XCTAssertTrue(e.contains { $0.contains("restart: no says never to") }, "\(e)")
    }

    func testASandboxAgentsRestartIsNotedNotApplied() {
        let i = intent(Self.v31 + "sandboxes:\n  build: { image: claude-code }\nagents:\n  b: { kind: claude-code, where: \"sandbox:build\", restart: on-failure }\n")
        XCTAssertNil(i.agents.first { $0.name == "b" }?.keep)
        XCTAssertTrue(i.notes.contains { $0.contains("not applied to an agent in a Sandbox") }, "\(i.notes)")
    }
}
