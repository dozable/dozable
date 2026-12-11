import Foundation
import XCTest
import DozableKit
@testable import DozableHost
@testable import DozableWeb

/// 859: what the page gets of an agent's attention — the value, its reason and since; the program's message only while it
/// is blocked or failed (a second guard after the daemon's); the look's strict body.
final class WebAttentionTests: XCTestCase {
    func testTheProjectionCarriesTheAttentionAndDropsADoneOrWorkingMessage() throws {
        var s = SessionStatus(session: "main", state: .done, app: "pi", message: "SECRET-ANSWER", updatedAt: Date(timeIntervalSince1970: 5))
        s.attention = SessionAttention(state: .yourTurn, since: Date(timeIntervalSince1970: 5))
        let w = WebAgentStatus(s)
        XCTAssertNil(w.message, "a done message never reaches the page")
        XCTAssertEqual(w.attention, "your-turn")
        XCTAssertEqual(w.since, Date(timeIntervalSince1970: 5))
        let json = String(decoding: try WebJSON.encoder.encode(w), as: UTF8.self)
        XCTAssertFalse(json.contains("SECRET-ANSWER"))

        let working = WebAgentStatus(SessionStatus(session: "main", state: .working, app: "claude-code", message: "Writing x", updatedAt: Date()))
        XCTAssertNil(working.message)
        var q = SessionStatus(session: "main", state: .blocked, app: "claude-code", kind: .question, message: "red or blue?", updatedAt: Date())
        q.attention = SessionAttention(state: .waiting, reason: .question, since: Date())
        let blocked = WebAgentStatus(q)
        XCTAssertEqual(blocked.message, "red or blue?", "Claude's question shows where it showed")
        XCTAssertEqual(blocked.attention, "waiting")
        XCTAssertEqual(blocked.reason, "question")
        let agy = WebAgentStatus(SessionStatus(session: "s", state: .working, app: "antigravity", title: "made-up title", updatedAt: Date()))
        XCTAssertNil(agy.title)
    }

    func testTheOverviewForAnotherComputerLeavesThisMacOut() {
        let t = Date()
        let s = AttentionSummary(waiting: [.init(place: "@mac", session: "claude", reason: .permission, since: t)], yourTurn: 1,
                                 yourTurnSessions: ["@mac/x"])
        let remote = s.only { !MacPlace.isPlace($0) }
        XCTAssertTrue(remote.waiting.isEmpty)
        XCTAssertEqual(remote.yourTurn, 0)
    }

    func testTheLooksBodyIsStrict() throws {
        XCTAssertEqual(try WebSessionLooked.decode(Data(#"{"place":"@mac","session":"claude"}"#.utf8)),
                       WebSessionLooked(place: "@mac", session: "claude"))
        XCTAssertEqual(try WebSessionLooked.decode(Data(#"{"place":"box","session":"main"}"#.utf8)).place, "box")
        for bad in [#"{"place":"@mac"}"#, #"{"place":"@mac","session":"c","x":1}"#, #"{"place":"../x","session":"c"}"#,
                    #"{"place":"@mac","session":"a/b"}"#, "[]", "nope"] {
            XCTAssertThrowsError(try WebSessionLooked.decode(Data(bad.utf8)), bad)
        }
        XCTAssertEqual(WebRoute.parse(method: .post, target: "/api/v1/looked"), .sessionLooked)
        XCTAssertNil(WebRoute.parse(method: .get, target: "/api/v1/looked"), "a look is never a GET")
    }
}
