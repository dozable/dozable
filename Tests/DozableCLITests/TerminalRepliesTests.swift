import Foundation
import XCTest
@testable import DozableHost

/// Two terminals attached to one session: what a terminal answers by itself never takes the session's size, so the
/// two do not swap it back and forth on every redraw. Only what a person types does.
final class TerminalRepliesTests: XCTestCase {
    private func only(_ s: String) -> Bool { TerminalReplies.only(Data(s.utf8)) }

    func testATerminalsOwnRepliesAreReplies() {
        XCTAssertTrue(only("\u{1B}[I"), "focus in")
        XCTAssertTrue(only("\u{1B}[O"), "focus out")
        XCTAssertTrue(only("\u{1B}[?62;22c"), "device attributes")
        XCTAssertTrue(only("\u{1B}[>1;10;0c"), "secondary device attributes")
        XCTAssertTrue(only("\u{1B}[0n"), "status report")
        XCTAssertTrue(only("\u{1B}[12;40R"), "cursor position")
        XCTAssertTrue(only("\u{1B}[?2026;2$y"), "a mode's report")
        XCTAssertTrue(only("\u{1B}[?1u"), "the keyboard protocol's flags")
        XCTAssertTrue(only("\u{1B}[4;800;1200t"), "a window report")
        XCTAssertTrue(only("\u{1B}]11;rgb:1e1e/1e1e/1e1e\u{1B}\\"), "a colour, ST")
        XCTAssertTrue(only("\u{1B}]10;rgb:ffff/ffff/ffff\u{07}"), "a colour, BEL")
        XCTAssertTrue(only("\u{1B}P>|ghostty 1.2\u{1B}\\"), "the terminal's version")
        XCTAssertTrue(only("\u{1B}[I\u{1B}]11;rgb:0/0/0\u{07}\u{1B}[?62c"), "several at once")
    }

    func testWhatAPersonTypesIsNot() {
        XCTAssertFalse(only(""))
        XCTAssertFalse(only("a"))
        XCTAssertFalse(only("\r"))
        XCTAssertFalse(only("\u{1B}"), "Escape")
        XCTAssertFalse(only("\u{1B}[A"), "an arrow")
        XCTAssertFalse(only("\u{1B}[97u"), "a key in the keyboard protocol")
        XCTAssertFalse(only("\u{1B}[<0;10;5M"), "a mouse click")
        XCTAssertFalse(only("\u{1B}[200~hello\u{1B}[201~"), "a paste")
        XCTAssertFalse(only("\u{1B}[Ix"), "a reply followed by a key")
        XCTAssertFalse(only("\u{1B}]11;rgb:0/0/0"), "an unfinished string")
    }
}
