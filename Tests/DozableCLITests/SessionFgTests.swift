import Foundation
import XCTest
@testable import DozableHost
import DozableKit

/// 865: `doz sessions fg` (`session-fg`) — refused for a session stopped for git (naming `resume`), its holder asked only when
/// it announced CONTINUE (an older one's program gets SIGCONT from the daemon), and the notice a terminal is told.
final class SessionFgTests: XCTestCase {
    func testASessionStoppedForGitIsRefusedNamingResume() {
        let plan = SessionFgPlan.decide(session: "agent", stoppedForGit: "core.hooksPath", holderAnnouncesContinue: true)
        guard case .refuse(let why) = plan else { return XCTFail("\(plan)") }
        XCTAssertTrue(why.contains("stopped for a git config change") && why.contains("doz sessions resume @mac agent"), why)
        XCTAssertEqual(SessionFgPlan.decide(session: "agent", stoppedForGit: "core.hooksPath", holderAnnouncesContinue: false), plan,
                       "an older holder changes nothing: still refused")
    }

    func testTheHolderIsAskedOnlyWhenItAnnouncedContinue() {
        XCTAssertEqual(SessionFgPlan.decide(session: "agent", stoppedForGit: nil, holderAnnouncesContinue: true), .holder)
        XCTAssertEqual(SessionFgPlan.decide(session: "agent", stoppedForGit: nil, holderAnnouncesContinue: false), .signal,
                       "an older holder would drop a 'C': the daemon's own SIGCONT")
    }

    func testTheOpIsPlacedLikeResumeAndTakenByThisMac() {
        XCTAssertEqual(HostOp(rawValue: "session-fg"), .sessionFg)
        XCTAssertTrue(MacPlace.operations.contains(.sessionFg))
        guard case .needs(let p, _) = ActionClasses.classify(HostRequest(.sessionFg, name: "@mac")) else { return XCTFail("unclassified") }
        XCTAssertEqual(p, ["agent.start"])
        XCTAssertEqual(ActionClasses.classify(HostRequest(.sessionFg, name: "@mac")), ActionClasses.classify(HostRequest(.sessionResume, name: "@mac")))
    }

    func testTheContinuedNoticeIsForThatSessionsTerminalsOnly() {
        var e = HostEvent(kind: .note, sandbox: "@mac", text: "session claude: claude was suspended (Ctrl-Z) — continued; nothing here can fg it")
        e.session = "claude"
        e.notice = "continued"
        let n = HostCore.continuedNotice(e, place: "@mac", session: "claude")
        XCTAssertEqual(n, BridgeNotice("continued", "claude was suspended (Ctrl-Z) — continued; nothing here can fg it"))
        XCTAssertNil(HostCore.continuedNotice(e, place: "@mac", session: "other"))
        XCTAssertNil(HostCore.continuedNotice(e, place: "lab", session: "claude"))
        var plain = e
        plain.notice = nil
        XCTAssertNil(HostCore.continuedNotice(plain, place: "@mac", session: "claude"), "a plain note is no notice")
        XCTAssertFalse(e.line.contains("\u{1B}"), "the line names the program only")
    }
}
