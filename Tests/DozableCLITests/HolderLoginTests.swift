import Foundation
import XCTest
@testable import DozableHost

/// 797 (D-F10): an upgrade's daemon in another login is not a lost login. A session's program is "left in the old login"
/// only when its login ENDED (it started before the running WindowServer); one in a live background login (ssh) under a
/// desktop daemon is brought into the desktop login; one the daemon itself left (the daemon in ssh) is adopted, nothing said.
final class HolderLoginTests: XCTestCase {
    let ws = Date(timeIntervalSince1970: 10_000)

    func testTheDecider() {
        func d(_ rec: Int32?, _ mine: Int32?, _ st: LoginGeneration.State, _ p: Date?, _ w: Date?) -> HolderLogin.Where {
            HolderLogin.decide(record: rec, daemon: mine, daemonState: st, programStart: p, windowServerStart: w)
        }
        let before = ws.addingTimeInterval(-3600), after = ws.addingTimeInterval(3600)
        // The same login (an upgrade within it): adopted, whatever else.
        for st in [LoginGeneration.State.live, .background, .dead] {
            XCTAssertEqual(d(100, 100, st, before, ws), .same)
            XCTAssertEqual(d(nil, 100, st, before, ws), .same, "an unknown asid claims nothing")
            XCTAssertEqual(d(100, nil, st, before, ws), .same)
        }
        // Started before the running WindowServer: its login ended — left behind, wherever this daemon is.
        for st in [LoginGeneration.State.live, .background, .dead] { XCTAssertEqual(d(100, 200, st, before, ws), .ended) }
        // Started after it, this daemon in the desktop login: a live background login (ssh).
        XCTAssertEqual(d(100, 200, .live, after, ws), .background)
        // Started after it, this daemon NOT in the desktop login (an upgrade's daemon that came up over ssh — D-F8): adopted.
        XCTAssertEqual(d(100, 200, .background, after, ws), .elsewhere)
        XCTAssertEqual(d(100, 200, .dead, after, ws), .elsewhere)
        // Not looked at: as before.
        XCTAssertEqual(d(100, 200, .live, nil, ws), .unknown)
        XCTAssertEqual(d(100, 200, .live, after, nil), .unknown)
        // Within a second of the WindowServer's start is not "before" (the login's own first programs).
        XCTAssertEqual(d(100, 200, .live, ws.addingTimeInterval(-0.5), ws), .background)
        XCTAssertEqual(Set(HolderLogin.Where.allCasesForTest.filter(\.leftBehind)), [.ended, .unknown])
    }

    func testTheSeamsLookAtNothingRealInAGuardedRun() {
        let g = ["DOZ_TEST_GUARD": "1"]
        XCTAssertNil(HolderLogin.programStart(Int(getpid()), environment: g))
        XCTAssertNil(HolderLogin.windowServerStart(environment: g))
        XCTAssertEqual(HolderLogin.programStart(1, environment: g.merging(["DOZ_TEST_PROGRAM_START": "5"]) { $1 }), Date(timeIntervalSince1970: 5))
        XCTAssertEqual(HolderLogin.windowServerStart(environment: g.merging(["DOZ_TEST_WINDOWSERVER_START": "7"]) { $1 }), Date(timeIntervalSince1970: 7))
    }

    /// The daemon's look at a record, through its seams: a fake launchctl in a scratch folder answers `managername`.
    func testTheDaemonsLookAtARecord() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("holder-login-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let aqua = dir.appendingPathComponent("launchctl").path
        try "#!/bin/sh\necho Aqua\n".write(toFile: aqua, atomically: true, encoding: .utf8)
        chmod(aqua, 0o755)
        let base = ProcessInfo.processInfo.environment.merging(["DOZ_TEST_GUARD": "1", "DOZ_TEST_LOGIN_SESSION": "200",
                                                                "DOZ_TEST_WINDOWSERVER_START": "10000"]) { $1 }
        func look(_ extra: [String: String], asid: Int32?) -> HolderLogin.Where {
            var rec = MacSessionRecord(argv: ["claude"], workdir: "/tmp", openedAt: Date(), pid: 4242)
            rec.loginSession = asid
            return HostCore.holderLogin(rec, environment: base.merging(extra) { $1 })
        }
        let live = ["DOZ_TEST_LAUNCHCTL": aqua]
        XCTAssertEqual(look(live.merging(["DOZ_TEST_PROGRAM_START": "20000"]) { $1 }, asid: 200), .same, "an upgrade in one login")
        XCTAssertEqual(look(live.merging(["DOZ_TEST_PROGRAM_START": "20000"]) { $1 }, asid: 100), .background)
        XCTAssertEqual(look(live.merging(["DOZ_TEST_PROGRAM_START": "5000"]) { $1 }, asid: 100), .ended)
        XCTAssertEqual(look(["DOZ_TEST_LAUNCHCTL": "/usr/bin/false", "DOZ_TEST_PROGRAM_START": "20000"], asid: 100), .elsewhere,
                       "this daemon over ssh: its agents in the desktop are adopted, never 'left in the old login'")
        XCTAssertEqual(look(live, asid: 100), .unknown, "not looked at: as before")
    }
}

extension HolderLogin.Where {
    static let allCasesForTest: [HolderLogin.Where] = [.same, .ended, .background, .elsewhere, .unknown]
}
