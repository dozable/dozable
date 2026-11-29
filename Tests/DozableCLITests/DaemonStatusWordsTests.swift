import XCTest
@testable import DozableCLI
@testable import DozableHost

/// 790c (A10): `daemon status` never says "exits after 5 min" while chat keeps the daemon running.
final class DaemonStatusWordsTests: XCTestCase {
    func testChatOnSaysItKeepsTheDaemonRunning() {
        let off = alwaysOnLine(alwaysOn: false, idleTimeoutMinutes: 5, keychainLocked: nil)
        XCTAssertEqual(off, "always on is off (daemon.always_on): it exits after 5 min with nothing running")
        let chat = alwaysOnLine(alwaysOn: false, idleTimeoutMinutes: 5, keychainLocked: nil, chatOn: true)
        XCTAssertTrue(chat.contains("the chat server keeps the daemon running"), chat)
        XCTAssertTrue(chat.contains("chat off"), chat)
        XCTAssertTrue(alwaysOnLine(alwaysOn: true, idleTimeoutMinutes: 0, keychainLocked: nil, chatOn: true).hasPrefix("always on:"))
    }
}
