import XCTest
@testable import DozableHost

/// 887: when a stub agent stops waiting for its chat server (`StubAgent.shouldGiveUp`, `anchorsGone`).
final class StubAgentGiveUpTests: XCTestCase {
    func testItKeepsTryingWhileTheServerIsOnlyRecentlyGone() {
        XCTAssertFalse(StubAgent.shouldGiveUp(failingFor: nil, anchorsGone: false), "listening works: never")
        XCTAssertFalse(StubAgent.shouldGiveUp(failingFor: 8, anchorsGone: false))
        XCTAssertFalse(StubAgent.shouldGiveUp(failingFor: StubAgent.giveUpAfter - 1, anchorsGone: false), "a daemon restart is seconds, not minutes")
    }

    func testItGivesUpAfterMinutesOfFailure() {
        XCTAssertTrue(StubAgent.shouldGiveUp(failingFor: StubAgent.giveUpAfter, anchorsGone: false))
        XCTAssertTrue(StubAgent.shouldGiveUp(failingFor: 86_400, anchorsGone: false))
    }

    func testItGivesUpAtOnceWhenItsFoldersAreGone() {
        XCTAssertTrue(StubAgent.shouldGiveUp(failingFor: nil, anchorsGone: true))
        XCTAssertTrue(StubAgent.shouldGiveUp(failingFor: 1, anchorsGone: true))
    }

    func testAnchorsAreTheWorkingFolderAndTheSocketFolder() {
        let here: Set<String> = ["/work", "/tmp/dh-1234abcd"]
        let env = ["DECKHOLD_DIR": "/tmp/dh-1234abcd"]
        XCTAssertFalse(StubAgent.anchorsGone(environment: env, workdir: "/work") { here.contains($0) })
        XCTAssertTrue(StubAgent.anchorsGone(environment: env, workdir: "/gone") { here.contains($0) }, "its working folder removed")
        XCTAssertTrue(StubAgent.anchorsGone(environment: env, workdir: "/work") { $0 == "/work" }, "the store's socket folder removed")
        XCTAssertFalse(StubAgent.anchorsGone(environment: [:], workdir: "/work") { $0 == "/work" }, "no socket folder named: only the working folder counts")
        XCTAssertFalse(StubAgent.anchorsGone(environment: ["DECKHOLD_DIR": "relative"], workdir: "/work") { $0 == "/work" }, "a relative path is not an anchor")
    }
}
