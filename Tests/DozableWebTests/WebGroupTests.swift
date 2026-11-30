import Foundation
import XCTest
@testable import DozableHost
@testable import DozableWeb

/// A workspace group's page (#/g/NAME): its two read routes are exactly the CLI's read-only HostOps (`doz group ls`,
/// `doz group show G`), allowed wherever a workspace's page is, and another computer sees this Mac's sessions only as
/// serve.mac_sessions allows. No group action exists in the browser (a group is changed in a terminal on this Mac).
final class WebGroupTests: XCTestCase {
    func testTheRoutesAreTheCLIsReads() throws {
        XCTAssertEqual(WebRoute.parse(method: .get, target: "/api/v1/groups"), .groups)
        XCTAssertEqual(WebRoute.parse(method: .get, target: "/api/v1/groups/studio"), .group("studio"))
        XCTAssertNil(WebRoute.parse(method: .get, target: "/api/v1/groups?x=1"))
        XCTAssertNil(WebRoute.parse(method: .post, target: "/api/v1/groups/studio"), "no group action in the browser")
        let ls = try XCTUnwrap(WebWorkspaceReads.request(for: .groups))
        XCTAssertEqual(ls.op, .groupList)
        XCTAssertTrue(ls.op.isReadOnly)
        let show = try XCTUnwrap(WebWorkspaceReads.request(for: .group("studio")))
        XCTAssertEqual(show.op, .groupShow)
        XCTAssertEqual(show.group?.name, "studio")
        XCTAssertEqual(show.group?.version, HostProtocol.groupsVersion)
        XCTAssertEqual(WebExposure.kind(.group("studio")), WebExposure.kind(.workspace("demo")))
        XCTAssertNil(WebExposure.decide(.group("studio"), .remote(secure: true)))
    }

    func testAnotherComputerSeesThisMacsSessionsOnlyAsServeMacSessionsAllows() {
        let m = GroupManagerRow(name: "gm", isolation: "unfenced", isolationWords: "No fence (acts as you)", actsAsYou: true, trusted: false,
                                roleWords: "no superadmin", session: "gm-session", running: true)
        let member = GroupMemberRow(workspace: "town", manager: nil, watcher: "gm", watcherWords: "gm (the group manager — town has no manager)",
                                    seat: true, seatWords: "gm's seat in #town", room: "town", agents: 1, running: 1, openRun: nil,
                                    problems: ["helper stopped restarting"])
        let svc = ServiceRow(name: "web", owner: "group:studio", state: "running", pid: 42, port: 4330, health: nil, healthState: nil, folder: "/x",
                             isolation: "fenced", command: ["x"], environment: nil, tailnet: nil, launchd: nil, pausedUntil: nil, keep: "kept",
                             session: "svc-web")
        let d = GroupDetail(name: "studio", createdAt: Date(), manager: m, members: [member], room: "studio", roomMembers: ["gm"], folder: "/f",
                            services: [svc], schedules: [], notes: nil)
        XCTAssertEqual(WebWorkspaceReads.forBrowser(d, macAllowed: true), d)
        let remote = WebWorkspaceReads.forBrowser(d, macAllowed: false)
        XCTAssertNil(remote.manager?.session)
        XCTAssertNil(remote.manager?.running)
        XCTAssertEqual(remote.members[0].problems, [])
        XCTAssertEqual(remote.services[0].session, "")
        XCTAssertNil(remote.services[0].pid)
        XCTAssertEqual(remote.manager?.isolationWords, "No fence (acts as you)", "how it runs is still said")
    }
}
