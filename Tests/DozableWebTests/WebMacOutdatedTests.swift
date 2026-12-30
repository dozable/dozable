import Foundation
import XCTest
import DozableKit
import DozableHost
@testable import DozableWeb

/// 942: This Mac's sessions in the dashboard say which runs an older doz — the projection carries the row's holder (live
/// rows only) and whether its program continues its conversation; the chip's click is the existing Restart action (no new
/// web action: `WebActionTests` holds the table).
final class WebMacOutdatedTests: XCTestCase {
    func testTheProjectionCarriesTheHolder() throws {
        let behind = MacHolderRow(version: "0.60.92", current: "0.60.93", behind: true)
        var claude = SessionRow(SessionInfo(name: "agent", pid: 7, command: "claude"))
        claude.argv = ["claude"]
        claude.holder = behind
        var shell = SessionRow(SessionInfo(name: "sh", pid: 8, command: "/bin/zsh -l"))
        shell.argv = ["/bin/zsh", "-l"]
        shell.holder = behind
        var current = SessionRow(SessionInfo(name: "now", pid: 9, command: "claude"))
        current.holder = MacHolderRow(version: "0.60.93", current: "0.60.93", behind: false)
        var ended = SessionRow(SessionInfo(name: "done", exitCode: 0))
        ended.holder = behind
        let p = [claude, shell, current, ended].map(WebMacSession.init)
        XCTAssertEqual(p[0].holder, behind)
        XCTAssertEqual(p[0].holderContinues, true, "Claude Code continues its conversation")
        XCTAssertEqual(p[1].holderContinues, false, "a shell starts afresh")
        XCTAssertEqual(p[2].holder?.behind, false)
        XCTAssertNil(p[2].holderContinues)
        XCTAssertNil(p[3].holder, "an ended session is never behind")
        let json = String(decoding: try WebJSON.encoder.encode(p[0]), as: UTF8.self)
        XCTAssertTrue(json.contains("\"holder\":{") && json.contains("\"behind\":true") && json.contains("\"current\":\"0.60.93\""), json)
    }

    /// The chip and the confirmation's words are the page's: the chip opens the usual Restart (`mac-session-restart`).
    func testThePageOpensTheUsualRestart() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/DozableWeb/WebSource/app/views/mac.js")
        let js = try String(contentsOf: src, encoding: .utf8)
        XCTAssertTrue(js.contains("export function outdatedChip(s, can)"))
        XCTAssertTrue(js.contains("'↻ older doz'"))
        XCTAssertTrue(js.contains("It comes back on doz "))
        XCTAssertTrue(js.contains("macRestart(s)"))
        XCTAssertFalse(js.contains("mac-sessions-restart-outdated"), "no new web action")
    }
}
