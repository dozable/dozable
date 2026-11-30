import XCTest
@testable import DozableMenuBarCore

/// 791 (DASH-WINDOW) and 791.B3: the dashboard's own window — which page an item opens, what stays in the window, the
/// sign-in link and the decision after a look, the doz calls behind them (a FAKE runner) — and the menu's job gate,
/// which can never stick.
final class DashboardWindowTests: XCTestCase {
    let origin = "http://127.0.0.1:7681"
    let key = "AbCdEfGhIjKlMnOpQrStUv_-0123456789"

    // MARK: pages

    func testEachItemOpensItsPage() {
        XCTAssertEqual(DashboardPage.of(.dashboard, workspace: nil), .home)
        XCTAssertEqual(DashboardPage.of(.allWorkspaces, workspace: nil), .workspaces)
        XCTAssertEqual(DashboardPage.of(.openWorkspace, workspace: "team-a"), .workspace("team-a"))
        XCTAssertNil(DashboardPage.of(.openWorkspace, workspace: "--evil"), "never a name that is not a workspace's")
        XCTAssertNil(DashboardPage.of(.openWorkspace, workspace: nil))
        for a: MenuAction in [.start, .stop, .restart, .openInBrowser, .sleepWorkspace, .wakeWorkspace, .quit] {
            XCTAssertNil(DashboardPage.of(a, workspace: "team-a"), a.rawValue)
        }
        XCTAssertEqual(DashboardPage.home.hash, "#/home")
        XCTAssertEqual(DashboardPage.workspaces.hash, "#/workspaces")
        XCTAssertEqual(DashboardPage.workspace("team-a").hash, "#/w/team-a")
        XCTAssertNil(DashboardPage.home.linkTo)
        XCTAssertEqual(DashboardPage.workspaces.linkTo, "workspaces")
        XCTAssertEqual(DashboardPage.workspace("team-a").linkTo, "w/team-a")
    }

    func testOnlyTheDashboardsItemsOpenTheWindowAndOpenInBrowserKeepsTheBrowser() {
        XCTAssertTrue(MenuAction.dashboard.opensWindow)
        XCTAssertTrue(MenuAction.openWorkspace.opensWindow)
        XCTAssertTrue(MenuAction.allWorkspaces.opensWindow)
        XCTAssertFalse(MenuAction.openInBrowser.opensWindow)
        XCTAssertEqual(MenuAction.openInBrowser.command, .dashboard, "the browser's way, as Open Dashboard went before")
        XCTAssertEqual(MenuAction.openInBrowser.busy, .openingDashboard)
    }

    func testOpenInBrowserIsListedOnlyWithADozThatCanSignTheWindowIn() {
        func titles(_ v: String) -> [String] {
            MenuModel.items(for: Snapshot(doz: .found(path: "/x/doz", version: v), status: Fixture.status(Fixture.running), appVersion: v)).map(\.title)
        }
        XCTAssertTrue(titles("0.60.10").contains("Open in Browser"))
        let older = titles("0.60.9")
        XCTAssertFalse(older.contains("Open in Browser"))
        XCTAssertTrue(older.contains("Open Dashboard"))
        XCTAssertFalse(MenuBarApp.supportsWindow(nil))
        XCTAssertFalse(MenuBarApp.supportsWindow("not a version"))
    }

    // MARK: routing

    func testOnlyTheDashboardsOriginStaysInTheWindow() {
        XCTAssertTrue(DashboardRouting.staysInWindow(URL(string: origin + "/#/w/a")!, origin: origin))
        XCTAssertTrue(DashboardRouting.staysInWindow(URL(string: origin + "/chat#/room")!, origin: origin))
        XCTAssertTrue(DashboardRouting.staysInWindow(URL(string: "about:blank")!, origin: origin))
        XCTAssertFalse(DashboardRouting.staysInWindow(URL(string: "http://127.0.0.1:7682/")!, origin: origin), "another port")
        XCTAssertFalse(DashboardRouting.staysInWindow(URL(string: "https://127.0.0.1:7681/")!, origin: origin), "another scheme")
        XCTAssertFalse(DashboardRouting.staysInWindow(URL(string: "https://dozable.com/docs")!, origin: origin))
        XCTAssertFalse(DashboardRouting.staysInWindow(URL(string: "http://mac-two.local:7681/")!, origin: origin), "another Mac's dashboard")
        XCTAssertFalse(DashboardRouting.staysInWindow(URL(string: "mailto:a@b.c")!, origin: origin))
    }

    func testTheDashboardsOriginIsLoopbackHttpWithAPort() {
        XCTAssertEqual(DashboardRouting.dashboardOrigin("http://127.0.0.1:7681"), origin)
        XCTAssertEqual(DashboardRouting.dashboardOrigin("http://localhost:9000"), "http://localhost:9000")
        XCTAssertNil(DashboardRouting.dashboardOrigin("http://127.0.0.1"), "no port")
        XCTAssertNil(DashboardRouting.dashboardOrigin("http://192.168.1.4:7681"), "not this Mac's loopback")
        XCTAssertNil(DashboardRouting.dashboardOrigin("https://example.com:7681"))
        XCTAssertNil(DashboardRouting.dashboardOrigin("http://127.0.0.1:7681/#/home"), "an origin, nothing after it")
    }

    func testThePageAddressCarriesNoKey() {
        XCTAssertEqual(DashboardRouting.pageURL(origin: origin, page: .workspace("a"))?.absoluteString, origin + "/#/w/a")
    }

    func testTheLinkIsTakenOnlyWhenItIsThisDashboardsOneUseLink() {
        let line = origin + "/#cap=" + key
        XCTAssertEqual(DashboardRouting.link(fromOutput: Data((line + "\n").utf8), origin: origin)?.absoluteString, line)
        XCTAssertNil(DashboardRouting.link(fromOutput: Data(("http://127.0.0.1:9999/#cap=" + key).utf8), origin: origin), "another dashboard")
        XCTAssertNil(DashboardRouting.link(fromOutput: Data((line + "\nmore").utf8), origin: origin), "one line only")
        XCTAssertNil(DashboardRouting.link(fromOutput: Data((origin + "/#cap=short").utf8), origin: origin))
        XCTAssertNil(DashboardRouting.link(fromOutput: Data((origin + "/#cap=" + key + "&to=w/x").utf8), origin: origin), "the app adds the page")
        XCTAssertNil(DashboardRouting.link(fromOutput: Data("https://evil.example/#cap=\(key)".utf8), origin: origin))
        XCTAssertNil(DashboardRouting.link(fromOutput: Data(), origin: origin))
    }

    func testTheSignInLinkLandsOnThePageTheBootstrapTakes() {
        let link = URL(string: origin + "/#cap=" + key)!
        XCTAssertEqual(DashboardRouting.signInURL(link: link, page: .home), link)
        XCTAssertEqual(DashboardRouting.signInURL(link: link, page: .workspaces)?.absoluteString, link.absoluteString + "&to=workspaces")
        XCTAssertEqual(DashboardRouting.signInURL(link: link, page: .workspace("a"))?.absoluteString, link.absoluteString + "&to=w/a")
    }

    // MARK: the sign-in decision

    func testSignedInShowsSignedOutGetsOneLinkOnceAndAProblemSaysWhy() {
        XCTAssertEqual(DashboardSignIn.look(status: 200), .signedIn)
        XCTAssertEqual(DashboardSignIn.look(status: 401), .signedOut)
        XCTAssertEqual(DashboardSignIn.look(status: 500), .problem("the dashboard answered 500"))
        XCTAssertEqual(DashboardSignIn.look(status: nil, error: "refused"), .problem("refused"))
        XCTAssertEqual(DashboardSignIn.next(after: .signedIn, linkUsed: false), .show)
        XCTAssertEqual(DashboardSignIn.next(after: .signedIn, linkUsed: true), .show)
        XCTAssertEqual(DashboardSignIn.next(after: .signedOut, linkUsed: false), .getLink)
        guard case .fail(let w) = DashboardSignIn.next(after: .signedOut, linkUsed: true) else { return XCTFail("never a second link") }
        XCTAssertTrue(w.contains("Open in Browser"))
        guard case .fail(let p) = DashboardSignIn.next(after: .problem("refused"), linkUsed: false) else { return XCTFail() }
        XCTAssertTrue(p.contains("refused"))
    }

    // MARK: the doz calls (a FAKE runner)

    func testARunningDashboardIsReusedNeverStartedAgain() throws {
        let (src, r, cleanup) = try source()
        defer { cleanup() }
        r.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":2}"#)
        let got = src.dashboardForWindow(wait: 1, poll: 0.01)
        XCTAssertEqual(got.origin, origin)
        XCTAssertFalse(got.started, "one someone started is never the app's to stop")
        XCTAssertEqual(r.labels, ["ui status"])
    }

    func testNoneRunningIsStartedWithNoTabAndCountsAsTheApps() throws {
        let (src, r, cleanup) = try source()
        defer { cleanup() }
        r.queue(.uiStatus, #"{"running":false}"#)
        r.queue(.uiStartQuiet, "")
        r.queue(.uiStatus, #"{"running":false}"#)
        r.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":0}"#)
        let got = src.dashboardForWindow(wait: 2, poll: 0.01)
        XCTAssertEqual(got.origin, origin)
        XCTAssertTrue(got.started)
        XCTAssertNil(got.error)
        XCTAssertEqual(r.labels, ["ui status", "ui --detach --no-open", "ui status", "ui status"])
        XCTAssertEqual(DozCommand.uiStartQuiet.arguments, ["ui", "--detach", "--no-open", "-q"])
        XCTAssertEqual(DozCommand.uiStartQuiet.output, .discard)
    }

    func testAFailedStartSaysWhy() throws {
        let (src, r, cleanup) = try source()
        defer { cleanup() }
        r.queue(.uiStatus, #"{"running":false}"#)
        r.queue(.uiStartQuiet, "", exit: 1)
        let got = src.dashboardForWindow(wait: 1, poll: 0.01)
        XCTAssertNil(got.origin)
        XCTAssertEqual(got.error, "the dashboard did not start (exit 1)")
    }

    func testTheLinkComesFromThePipeAndIsCheckedAgainstTheOrigin() throws {
        let (src, r, cleanup) = try source()
        defer { cleanup() }
        XCTAssertEqual(DozCommand.uiLinkToApp.arguments, ["ui", "link", "--to-app"])
        XCTAssertEqual(DozCommand.uiLinkToApp.output, .capture)
        XCTAssertFalse(DozCommand.uiLinkToApp.label.contains("cap="), "the log names the command words only")
        r.queue(.uiLinkToApp, origin + "/#cap=" + key + "\n")
        XCTAssertEqual(src.dashboardLink(origin: origin).link?.absoluteString, origin + "/#cap=" + key)
        let (src2, r2, cleanup2) = try source()
        defer { cleanup2() }
        r2.queue(.uiLinkToApp, "http://127.0.0.1:1/#cap=" + key + "\n")
        XCTAssertNil(src2.dashboardLink(origin: origin).link)
        let (src3, r3, cleanup3) = try source()
        defer { cleanup3() }
        r3.queue(.uiLinkToApp, "", exit: 64)
        XCTAssertEqual(src3.dashboardLink(origin: origin).error, "doz gave no sign-in link (exit 64)")
    }

    func testAtQuitTheAppsDashboardIsHandedToItsIdleStopAndOneStartedByHandIsNever() throws {
        XCTAssertEqual(DozCommand.uiStopWhenUnused.arguments, ["ui", "stop", "--when-unused", "-q"])
        let (src, r, cleanup) = try source()
        defer { cleanup() }
        r.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":1}"#)
        r.queue(.uiStopWhenUnused, "")
        XCTAssertTrue(src.stopDashboardIfOurs(origin: origin), "a page open elsewhere: it stops once that page closes")
        XCTAssertEqual(r.labels, ["ui status", "ui stop --when-unused"])

        let (src2, r2, cleanup2) = try source()
        defer { cleanup2() }
        r2.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:9999","pages":0}"#)
        XCTAssertFalse(src2.stopDashboardIfOurs(origin: origin), "another dashboard (started by hand): never stopped")
        XCTAssertEqual(r2.labels, ["ui status"])

        let (src3, r3, cleanup3) = try source()
        defer { cleanup3() }
        r3.queue(.uiStatus, #"{"running":false}"#)
        XCTAssertFalse(src3.stopDashboardIfOurs(origin: origin))
        XCTAssertEqual(r3.labels, ["ui status"])
    }

    // MARK: 791 (W-F2) — the dashboard is started for the app

    func testEveryWayTheAppStartsADashboardSaysForWhichApp() throws {
        for c in [DozCommand.dashboard, .uiStartQuiet, .openWorkspaces, .openWorkspace("alpha")] {
            XCTAssertTrue(c.startsDashboard, c.label)
            XCTAssertEqual(c.forApp(4242).arguments, c.arguments + ["--for-app", "4242"])
            XCTAssertEqual(c.forApp(4242).label, c.label, "the log names the words only")
        }
        for c in [DozCommand.uiStatus, .uiLinkToApp, .uiStopWhenUnused, .status, .start] { XCTAssertFalse(c.startsDashboard, c.label) }

        // The window: none runs → started for the app.
        let (src, r, cleanup) = try source(appPid: 4242)
        defer { cleanup() }
        r.queue(.uiStatus, #"{"running":false}"#)
        r.queue(.uiStartQuiet, "")
        r.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":0,"startedFor":{"app":"Dozable","pid":4242}}"#)
        XCTAssertTrue(src.dashboardForWindow(wait: 1, poll: 0.01).started)
        XCTAssertEqual(r.arguments[1], ["ui", "--detach", "--no-open", "-q", "--for-app", "4242"])

        // Open in Browser and a workspace's Open (the version doz said): for the app too — an older doz is never given the flag.
        for (version, flagged) in [("0.60.10", true), ("0.60.9", false)] {
            let f = FakeRunner()
            f.answer(.version, version + "\n")
            f.answer(.status, Fixture.noDaemon)
            f.answer(.dashboard, "")
            f.answer(.openWorkspace("alpha"), "")
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashwin-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let doz = dir.appendingPathComponent("doz").path
            try "#!/bin/sh\n".write(toFile: doz, atomically: true, encoding: .utf8)
            chmod(doz, 0o755)
            let s = SnapshotSource(locator: DozLocator(candidates: [doz]), runner: f, appVersion: "0.60.10", appPid: 4242)
            _ = s.snapshot(workspaces: false)
            XCTAssertNil(s.perform(.openInBrowser))
            XCTAssertNil(s.perform(.openWorkspace, workspace: "alpha"))
            let tail = f.arguments.suffix(2)
            XCTAssertEqual(tail.map { $0.suffix(2) == ["--for-app", "4242"] }, [flagged, flagged], version)
        }
        // A one-shot run (no app pid): never.
        XCTAssertEqual(SnapshotSource(locator: DozLocator(candidates: []), runner: FakeRunner(), appVersion: nil)
            .forApp(.dashboard, version: "0.60.10"), .dashboard)
    }

    func testARunningDashboardStartedForAnEarlierRunIsAdoptedAndOneStartedByHandNever() throws {
        // Started for an earlier run (pid 77): adopted — its watch moves here, and it is the app's to stop at quit.
        let (src, r, cleanup) = try source(appPid: 4242)
        defer { cleanup() }
        r.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":1,"startedFor":{"app":"Dozable","pid":77}}"#)
        r.queue(.uiStartQuiet, "")
        XCTAssertTrue(src.dashboardForWindow(wait: 1, poll: 0.01).started)
        XCTAssertEqual(r.arguments.last, ["ui", "--detach", "--no-open", "-q", "--for-app", "4242"])

        // At launch, the same.
        let (src2, r2, cleanup2) = try source(appPid: 4242)
        defer { cleanup2() }
        r2.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":0,"startedFor":{"app":"Dozable","pid":77}}"#)
        r2.queue(.uiStartQuiet, "")
        XCTAssertTrue(src2.adoptDashboardAtLaunch())
        XCTAssertEqual(r2.labels, ["ui status", "ui --detach --no-open"])

        // Started by hand: never adopted, never the app's — at the window, at launch, at quit.
        let (src3, r3, cleanup3) = try source(appPid: 4242)
        defer { cleanup3() }
        r3.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":0}"#)
        XCTAssertFalse(src3.dashboardForWindow(wait: 1, poll: 0.01).started)
        XCTAssertFalse(src3.adoptDashboardAtLaunch())
        XCTAssertFalse(src3.stopDashboardIfOurs(origin: nil))
        XCTAssertEqual(Set(r3.labels), ["ui status"], "nothing but looks")

        // At quit: started for THIS process (by Open in Browser, no window this run) → handed to its idle stop.
        let (src4, r4, cleanup4) = try source(appPid: 4242)
        defer { cleanup4() }
        r4.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":1,"startedFor":{"app":"Dozable","pid":4242}}"#)
        r4.queue(.uiStopWhenUnused, "")
        XCTAssertTrue(src4.stopDashboardIfOurs(origin: nil))
        XCTAssertEqual(r4.labels, ["ui status", "ui stop --when-unused"])
        // Started for another app process (not adopted): not this one's to stop (its own watch stops it).
        let (src5, r5, cleanup5) = try source(appPid: 4242)
        defer { cleanup5() }
        r5.queue(.uiStatus, #"{"running":true,"origin":"http://127.0.0.1:7681","pages":1,"startedFor":{"app":"Dozable","pid":77}}"#)
        XCTAssertFalse(src5.stopDashboardIfOurs(origin: "http://127.0.0.1:7681"))
    }

    // MARK: 791.B3 — the gate

    func testAClickWhileAJobRunsIsToldSoAndTheEndFreesIt() {
        var g = MenuJobGate()
        let t = Date()
        guard case .run(let a) = g.begin("Opening the dashboard", seconds: 30, now: t) else { return XCTFail() }
        XCTAssertEqual(g.begin("Starting the daemon", seconds: 30, now: t.addingTimeInterval(1)), .busy("Opening the dashboard… — wait for it to finish"))
        XCTAssertTrue(g.end(a))
        XCTAssertFalse(g.isBusy)
        guard case .run = g.begin("Starting the daemon", seconds: 30, now: t.addingTimeInterval(2)) else { return XCTFail("free again") }
    }

    func testAJobPastItsDeadlineNeverHoldsTheMenu() {
        var g = MenuJobGate()
        let t = Date()
        guard case .run(let a) = g.begin("Opening the dashboard", seconds: 10, now: t) else { return XCTFail() }
        XCTAssertNil(g.expire(a, now: t.addingTimeInterval(5)), "not yet")
        XCTAssertEqual(g.expire(a, now: t.addingTimeInterval(10)), "Opening the dashboard did not finish within 10 seconds — the menu is free again")
        XCTAssertFalse(g.isBusy)
        XCTAssertFalse(g.end(a), "its late answer is stale: never shown over the menu that moved on")
        // Even without the expiry timer, a click after the deadline is never refused.
        guard case .run(let b) = g.begin("x", seconds: 1, now: t) else { return XCTFail() }
        guard case .run(let c) = g.begin("y", seconds: 1, now: t.addingTimeInterval(2)) else { return XCTFail("a stuck job is replaced") }
        XCTAssertFalse(g.end(b))
        XCTAssertTrue(g.end(c))
    }

    func testTheBusyWordsNameTheJob() {
        XCTAssertEqual(MenuModel.busyWords(.openingDashboard), "Opening the dashboard")
        XCTAssertEqual(MenuModel.header(for: Snapshot(doz: .missing, busy: .openingDashboard)), MenuModel.busyWords(.openingDashboard) + "…")
    }

    // MARK: helpers

    func source(appPid: Int32? = nil) throws -> (SnapshotSource, SequenceRunner, () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dashwin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let doz = dir.appendingPathComponent("doz").path
        try "#!/bin/sh\n".write(toFile: doz, atomically: true, encoding: .utf8)
        chmod(doz, 0o755)
        let r = SequenceRunner()
        return (SnapshotSource(locator: DozLocator(candidates: [doz]), runner: r, appVersion: "0.60.10", appPid: appPid), r,
                { try? FileManager.default.removeItem(at: dir) })
    }
}

/// A runner that runs nothing: each command's answers in order (the last one repeats); records every command.
final class SequenceRunner: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [CommandResult]] = [:]
    private var calls: [String] = []
    private var argvs: [[String]] = []

    func queue(_ command: DozCommand, _ stdout: String, exit: Int32 = 0) {
        lock.lock(); defer { lock.unlock() }
        answers[command.label, default: []].append(CommandResult(exit: exit, stdout: Data(stdout.utf8)))
    }

    func run(_ command: DozCommand, doz: String) -> CommandResult {
        lock.lock(); defer { lock.unlock() }
        calls.append(command.label)
        argvs.append(command.arguments)
        guard var list = answers[command.label], let first = list.first else { return CommandResult(exit: 1) }
        if list.count > 1 { list.removeFirst(); answers[command.label] = list }
        return first
    }

    var labels: [String] { lock.lock(); defer { lock.unlock() }; return calls }
    var arguments: [[String]] { lock.lock(); defer { lock.unlock() }; return argvs }
}

/// 791 (W-F1): one copy of the app at a time; Restart to Update's new copy waits for the old one.
final class SingleInstanceTests: XCTestCase {
    func testASecondLaunchActivatesTheFirstAndExits() {
        XCTAssertEqual(SingleInstance.decide(others: [], replacing: nil), .run)
        XCTAssertEqual(SingleInstance.decide(others: [501], replacing: nil), .activateAndExit(501))
        XCTAssertEqual(SingleInstance.decide(others: [501], replacing: 777), .activateAndExit(501), "a stale replacing pid is not a pass")
    }

    func testRestartToUpdatesCopyWaitsForTheOneItReplaces() {
        XCTAssertEqual(SingleInstance.decide(others: [600], replacing: 600), .waitFor(600))
        XCTAssertEqual(SingleInstance.decide(others: [], replacing: 600), .run, "the old one has gone already")
        XCTAssertEqual(SingleInstance.decide(others: [600, 601], replacing: 600), .activateAndExit(601), "never a third copy")
        XCTAssertEqual(SingleInstance.replacing([SingleInstance.replacingKey: "600"]), 600)
        XCTAssertNil(SingleInstance.replacing([SingleInstance.replacingKey: "1"]))
        XCTAssertNil(SingleInstance.replacing([SingleInstance.replacingKey: "x"]))
        XCTAssertNil(SingleInstance.replacing([:]))
    }
}

/// 791 (W-F4): a navigation's end and the load the window waits for — the "Opening the dashboard…" page replaced by the
/// real load (-999), the one-use link's redirect (the awaited load cancelled, the next one finishing), a real failure.
final class DashboardLoadOutcomeTests: XCTestCase {
    let cancelled = DashboardLoadOutcome.Failure(domain: NSURLErrorDomain, code: NSURLErrorCancelled, words: "cancelled")
    let interrupted = DashboardLoadOutcome.Failure(domain: "WebKitErrorDomain", code: 102, words: "Frame load interrupted")
    let refused = DashboardLoadOutcome.Failure(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, words: "Could not connect to the server.")

    func testAReplacedLoadIsNeverAFailure() {
        // The opening page, cancelled by the real load: not the awaited one — nothing.
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: false, followingNext: false, failure: cancelled), .ignore)
        // …nor its finish, had it finished.
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: false, followingNext: false, failure: nil), .ignore)
        // Then the real one finishes: loaded.
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: true, followingNext: false, failure: nil), .loaded)
    }

    func testTheAwaitedLoadReplacedFollowsTheNextOne() {
        // The link's redirect cancels the awaited navigation: the next one to end answers.
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: true, followingNext: false, failure: cancelled), .followNext)
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: true, followingNext: false, failure: interrupted), .followNext)
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: false, followingNext: true, failure: cancelled), .followNext)
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: false, followingNext: true, failure: nil), .loaded)
    }

    func testARealFailureIsSaid() {
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: true, followingNext: false, failure: refused), .failed("Could not connect to the server."))
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: false, followingNext: true, failure: refused), .failed("Could not connect to the server."))
        XCTAssertEqual(DashboardLoadOutcome.decide(isAwaited: false, followingNext: false, failure: refused), .ignore, "another load's failure is not this one's")
    }
}
