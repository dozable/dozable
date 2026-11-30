import XCTest
@testable import DozableWeb

/// 791 (W-F2): the dashboard started for an app (`doz ui --for-app PID`) — the decision at each look, the adoption by a
/// relaunched app, and the identity of a real process (a pid alone is never enough: the path must match too).
final class WebAppOwnerTests: XCTestCase {
    let app = WebStartedFor(app: "Dozable Dev", pid: 4242, path: "/Users/x/.local/doz-dev/Dozable Dev.app/Contents/MacOS/Dozable")

    func testTheAppGoneMeansStopWhenUnusedAndOneStartedByHandIsNever() {
        XCTAssertEqual(WebAppOwner.decide(nil, isRunning: { _ in false }), .startedByHand, "no app: never stopped this way")
        XCTAssertEqual(WebAppOwner.decide(app, isRunning: { _ in true }), .appRunning)
        XCTAssertEqual(WebAppOwner.decide(app, isRunning: { _ in false }), .stopWhenUnused)
    }

    func testARelaunchedAppAdoptsOnlyADashboardStartedForAnApp() {
        let new = WebStartedFor(app: "Dozable Dev", pid: 5151, path: app.path)
        XCTAssertEqual(WebAppOwner.adopt(current: app, new: new), .adopted(new))
        guard case .refused(let why) = WebAppOwner.adopt(current: nil, new: new) else { return XCTFail("started by hand: never adopted") }
        XCTAssertTrue(why.contains("by hand"))
        XCTAssertEqual(WebAppOwner.adopt(current: app, new: nil), .refused("no such process"))
        XCTAssertEqual(WebAppOwner.adoptLine("adopt-app 5151"), 5151)
        XCTAssertNil(WebAppOwner.adoptLine("adopt-app 1"))
        XCTAssertNil(WebAppOwner.adoptLine("adopt-app x"))
        XCTAssertNil(WebAppOwner.adoptLine("adopt-app"))
    }

    func testTheAppsName() {
        XCTAssertEqual(WebAppOwner.appName(path: app.path), "Dozable Dev")
        XCTAssertEqual(WebAppOwner.appName(path: "/Applications/Dozable.app/Contents/MacOS/Dozable"), "Dozable")
        XCTAssertEqual(WebAppOwner.appName(path: "/bin/sleep"), "sleep")
    }

    /// A real process: identified while it runs; once it is killed (and reaped) it is gone; a pid now someone else's
    /// (another path) is not the app.
    func testARealProcessIsWatchedByPidAndPath() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        let s = try XCTUnwrap(WebAppOwner.identify(p.processIdentifier))
        XCTAssertEqual(s.path, "/bin/sleep")
        XCTAssertEqual(s.app, "sleep")
        XCTAssertTrue(WebAppOwner.isRunning(s))
        var other = s
        other.path = "/Applications/Dozable.app/Contents/MacOS/Dozable"
        XCTAssertFalse(WebAppOwner.isRunning(other), "the same pid, another program: not the app")
        p.terminate()
        p.waitUntilExit()
        XCTAssertFalse(WebAppOwner.isRunning(s))
        XCTAssertEqual(WebAppOwner.decide(s), .stopWhenUnused)
        XCTAssertNil(WebAppOwner.identify(p.processIdentifier))
        XCTAssertNil(WebAppOwner.identify(1), "never launchd")
    }
}
