import Foundation
import XCTest
@testable import DozableHost

/// 934: a ping answers from the daemon's last look at its login — never a `launchctl` run of its own (each ping once made
/// one, and one more per session record from an older login: 4 s, queued behind each other on the daemon's actor).
final class LoginLookCacheTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("login-look-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func core() -> HostCore { HostCore(store: DozableStore(root: dir.appendingPathComponent("store")), readOnly: true, version: "test") }

    let facts = LoginGeneration.Facts(asid: 100, managername: "Aqua", managernameExit: 0, userResolves: true)
    var base: HostStatus {
        HostStatus(version: "test", protocolVersion: HostProtocol.version, pid: 1, startedAt: Date(), store: "/s", idleTimeoutMinutes: 0,
                   liveSandboxes: [], connections: 0)
    }

    func testAPingsLookComesFromTheLastOne() async {
        let c = core()
        let t = Date()
        await c.applyLogin(.live, facts, now: t)
        let a = await c.cachedLogin(now: t.addingTimeInterval(5))
        XCTAssertEqual(a.state, .live)
        XCTAssertEqual(a.facts, facts)
        XCTAssertFalse(a.looked, "answered from the last look")
        let (st, looked) = await c.withLogin(base)
        XCTAssertFalse(looked)
        XCTAssertEqual(st.login, "live")
        XCTAssertEqual(st.loginSession, 100)
    }

    func testTheLookIsMadeAgainOnceItIsTooOld() async {
        let c = core()
        let t = Date().addingTimeInterval(-60)
        await c.applyLogin(.live, facts, now: t)
        let a = await c.cachedLogin(now: t.addingTimeInterval(LoginGeneration.cacheSeconds - 1))
        XCTAssertFalse(a.looked)
        let b = await c.cachedLogin(now: t.addingTimeInterval(LoginGeneration.cacheSeconds + 1))
        XCTAssertTrue(b.looked, "older than its limit: looked at again")
        let at = await c.loginLookedAt
        XCTAssertEqual(at, t.addingTimeInterval(LoginGeneration.cacheSeconds + 1))
    }

    func testNoLookYetMeansOneLook() async {
        let c = core()
        let a = await c.cachedLogin()
        XCTAssertTrue(a.looked)
        let b = await c.cachedLogin()
        XCTAssertFalse(b.looked, "then from it")
    }

    func testFreshLoginForcesOneLook() async {
        let c = core()
        await c.applyLogin(.live, facts)
        let (_, looked) = await c.withLogin(base, fresh: true)
        XCTAssertTrue(looked)
    }

    func testADeadLoginShowsInTheStatus() async {
        let c = core()
        await c.applyLogin(.live, facts)
        let dead = LoginGeneration.Facts(asid: 100, managername: nil, managernameExit: 6, userResolves: false)
        await c.applyLogin(.dead, dead)
        let (st, _) = await c.withLogin(base)
        XCTAssertEqual(st.login, "dead")
        XCTAssertEqual(st.loginDead, true)
        XCTAssertNotNil(st.loginSince)
    }

    func testTheChangeIsSaidOnce() async throws {
        let c = core()
        let events = c.subscribe()
        let said = Task { () -> [String] in
            var out: [String] = []
            for await e in events where e.text?.contains("this daemon's login is now") == true {
                out.append(e.text ?? "")
                if out.count >= 2 { break }
            }
            return out
        }
        let dead = LoginGeneration.Facts(asid: 100, managername: nil, managernameExit: 6, userResolves: false)
        await c.applyLogin(.live, facts)              // the first look: nothing to say
        await c.applyLogin(.dead, dead)               // a change: said
        await c.applyLogin(.dead, dead)               // the same again: nothing
        await c.applyLogin(.dead, dead)
        try await Task.sleep(for: .milliseconds(300))
        said.cancel()
        let lines = await said.value
        XCTAssertEqual(lines.count, 1, "\(lines)")
        XCTAssertTrue(lines.first?.contains("is now dead") == true)
    }
}
