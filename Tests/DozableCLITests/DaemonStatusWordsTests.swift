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

    /// 934: a part the daemon was still looking at when it answered is said, and shown as last seen; doctor never calls it
    /// fine.
    func testWhatIsStillBeingLookedAtIsSaid() {
        var st = HostStatus(version: "0.60.89", protocolVersion: HostProtocol.version, pid: 42, startedAt: Date(), store: "/s",
                            idleTimeoutMinutes: 0, liveSandboxes: [], connections: 0)
        st.alwaysOn = true
        st.login = "live"
        XCTAssertNil(lateLine(st))
        XCTAssertFalse(describe(st).contains("still looking at"))
        st.late = ["chat"]
        XCTAssertEqual(lateLine(st), "still looking at: chat — shown as last seen")
        XCTAssertTrue(describe(st).contains("still looking at: chat — shown as last seen"), describe(st))
        st.late = ["sessions", "login"]
        XCTAssertEqual(lateLine(st), "still looking at: the sessions on this Mac, its login — shown as last seen")
        let rows = Doctor.liveLoginChecks(daemon: st, mine: .live, stranded: nil)
        let row = rows.first { $0.check == "live login" }
        XCTAssertEqual(row?.status, .warn, "not known is never ok")
        XCTAssertTrue(row?.detail.hasPrefix("not known") == true, row?.detail ?? "")
        st.late = ["chat"]
        XCTAssertEqual(Doctor.liveLoginChecks(daemon: st, mine: .live, stranded: nil).first { $0.check == "live login" }?.status, .ok)
    }
}
