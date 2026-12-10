import Foundation
import XCTest
@testable import DozableKit
@testable import DozableHost
@testable import DozableCLI

/// 599 (594.B1/B2): the host's reader of a session's output — the two sequences a bridge owns are taken
/// out (whole, even when a read cuts them), everything else passes through unchanged.
final class SessionBridgeTests: XCTestCase {
    private func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
    private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

    func testACopyIsTakenOutAndDecoded() {
        var s = SessionBridgeScanner()
        let (out, ev) = s.feed(bytes("before\u{1B}]52;c;\(b64("hello"))\u{07}after"))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "beforeafter")
        XCTAssertEqual(ev, [.copy(Data("hello".utf8))])
    }

    func testSTEndsItAndPaddingIsOptional() {
        var s = SessionBridgeScanner()
        let (out, ev) = s.feed(bytes("\u{1B}]52;;aGk\u{1B}\\x"))
        XCTAssertEqual(out, bytes("x"))
        XCTAssertEqual(ev, [.copy(Data("hi".utf8))])
    }

    func testASequenceCutByEveryPossibleReadIsStillWhole() {
        let whole = bytes("ab\u{1B}]52;c;\(b64("split me"))\u{07}cd\u{1B}]6340;doz-open;https://example.com/x\u{07}ef")
        for cut in 1..<whole.count {
            var s = SessionBridgeScanner()
            let a = s.feed(whole[..<cut]), b = s.feed(whole[cut...])
            XCTAssertEqual(String(decoding: a.out + b.out, as: UTF8.self), "abcdef", "cut at \(cut)")
            XCTAssertEqual(a.events + b.events, [.copy(Data("split me".utf8)), .openURL("https://example.com/x")], "cut at \(cut)")
        }
    }

    func testAReadIsNeverPassedOn() {
        var s = SessionBridgeScanner()
        let (out, ev) = s.feed(bytes("\u{1B}]52;c;?\u{07}"))
        XCTAssertTrue(out.isEmpty)
        XCTAssertEqual(ev, [.copyRead])
    }

    func testOtherSequencesPassThroughUnchanged() {
        let text = "\u{1B}]0;title\u{07}\u{1B}]8;;https://x\u{1B}\\link\u{1B}]8;;\u{1B}\\\u{1B}[31mred\u{1B}]5;x\u{07}\u{1B}]63;y\u{07}\u{1B}\u{1B}]52"
        var s = SessionBridgeScanner()
        let a = s.feed(bytes(text))
        let b = s.feed(bytes("x"))                  // `ESC ] 5 2` then `x`: not ours after all
        XCTAssertEqual(String(decoding: a.out + b.out, as: UTF8.self), text + "x")
        XCTAssertTrue(a.events.isEmpty && b.events.isEmpty)
    }

    func testTooLargeIsDroppedWholeAndSaid() {
        var s = SessionBridgeScanner()
        let big = String(repeating: "A", count: SessionBridgeScanner.maximumCopyEncoded + 100)
        let (out, ev) = s.feed(bytes("x\u{1B}]52;c;\(big)\u{07}y"))
        XCTAssertEqual(out, bytes("xy"))
        guard case .copyTooLarge = ev.first else { return XCTFail("\(ev)") }
        let (o2, e2) = s.feed(bytes("\u{1B}]6340;doz-open;https://\(String(repeating: "a", count: 3000))\u{07}z"))
        XCTAssertEqual(o2, bytes("z"))
        XCTAssertEqual(e2, [.openTooLong])
    }

    func testAnAbortedStringIsDroppedAndWhatFollowsIsKept() {
        var s = SessionBridgeScanner()
        let (out, ev) = s.feed(bytes("\u{1B}]52;c;aGk\u{1B}[1mB\u{1B}]52;c;aGk\u{18}C"))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), "\u{1B}[1mBC")
        XCTAssertTrue(ev.isEmpty)
    }

    func testASnapshotStartsClean() {
        var s = SessionBridgeScanner()
        _ = s.feed(bytes("\u{1B}]52;c;aG"))
        s.reset()
        let (out, ev) = s.feed(bytes("k\u{07}plain"))
        XCTAssertEqual(out, bytes("k\u{07}plain"))
        XCTAssertTrue(ev.isEmpty)
    }

    func testOnlyDozOpenIsAnOpen() {
        var s = SessionBridgeScanner()
        let (out, ev) = s.feed(bytes("\u{1B}]6340;open-url;https://a\u{07}\u{1B}]6340;doz-open;http://b/c?d=e\u{07}"))
        XCTAssertTrue(out.isEmpty)
        XCTAssertEqual(ev, [.openURL("http://b/c?d=e")])
    }

    // MARK: the notices (host → viewer)

    func testNoticesAreTakenOutWhereverTheyAre() {
        var b = bytes("A") + [UInt8](ClientWire.notice(BridgeNotice("clipboard", "lab copied 5 chars"))) + bytes("B")
            + [UInt8](ClientWire.notice(BridgeNotice("open", "x;y"))) + bytes("C")
        let n = ClientWire.takeNotices(&b)
        XCTAssertEqual(n, [BridgeNotice("clipboard", "lab copied 5 chars"), BridgeNotice("open", "x;y")])
        XCTAssertEqual(b, bytes("ABC"))
    }

    func testANoticeCarriesNoControlCharacter() {
        let d = ClientWire.notice(BridgeNotice("k;ind\u{07}", "a\u{1B}]52;c;?\u{07}b\u{9B}"))
        var b = [UInt8](d)
        XCTAssertEqual(b.filter { $0 == 0x07 }.count, 1)
        XCTAssertEqual(b.filter { $0 == 0x1B }.count, 1)
        XCTAssertEqual(ClientWire.takeNotices(&b), [BridgeNotice("kind", "a]52;c;?b")])
    }

    func testAnUnfinishedNoticeIsHeldBack() {
        let full = [UInt8](ClientWire.notice(BridgeNotice("clipboard", String(repeating: "long text ", count: 30))))
        let cut = bytes("screen") + full.prefix(200)
        XCTAssertEqual(ClientWire.unfinishedNotice(cut), 200)
        XCTAssertEqual(AttachClient.holdBack(cut), 200)
        XCTAssertEqual(ClientWire.unfinishedNotice(bytes("screen") + full), 0)
        XCTAssertEqual(AttachClient.holdBack(bytes("x\u{1B}]77")), 4)
    }

    func testTheRepaintFrameIsParsed() {
        var p = ClientWire.Parser()
        XCTAssertEqual(p.feed(bytes("ab") + ClientWire.repaint + bytes("c")), [.input(Data("ab".utf8)), .repaint, .input(Data("c".utf8))])
    }

    // MARK: B2 — the browser bridge

    func testOnlyHttpAndHttpsOpenAndNeverTheMacsLoopback() {
        for ok in ["https://example.com/a?b=c", "http://example.com", "HTTPS://Claude.ai/oauth/authorize?x=1"] {
            guard case .open = BrowserBridge.check(ok) else { return XCTFail(ok) }
        }
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "ftp://x/y", "data:text/html,hi", "https://", "not a url",
                    "http://localhost:3000/", "http://127.0.0.1:8080", "http://[::1]:80/", "http://app.localhost/", "http://0.0.0.0/",
                    "https://example.com/\u{07}"] {
            guard case .refused = BrowserBridge.check(bad) else { return XCTFail(bad) }
        }
    }

    func testTheCallbackIsReadOnlyFromRedirectURIFailClosed() throws {
        func cb(_ s: String) -> Int? { BrowserBridge.callback(in: URL(string: s)!)?.port }
        XCTAssertEqual(cb("https://a/x?redirect_uri=http%3A%2F%2Flocalhost%3A54545%2Fcallback&state=s"), 54545)
        XCTAssertEqual(cb("https://a/x?redirect_uri=http://127.0.0.1:1024/cb"), 1024)
        XCTAssertEqual(BrowserBridge.callback(in: URL(string: "https://a/x?redirect_uri=http%3A%2F%2Flocalhost%3A54545%2Fcallback")!)?.path, "/callback")
        XCTAssertNil(cb("https://a/x?redirect_uri=https://localhost:54545/cb"), "a loopback callback is http")
        XCTAssertNil(cb("https://a/x?redirect_uri=http://localhost/cb"), "no implicit port")
        XCTAssertNil(cb("https://a/x?redirect_uri=http://localhost:80/cb"), "not a privileged port")
        XCTAssertNil(cb("https://a/x?redirect_uri=http://127.0.0.2:5000/cb"), "only localhost and 127.0.0.1")
        XCTAssertNil(cb("https://a/x?redirect_uri=http://localhost.evil.test:5000/cb"), "never by suffix")
        XCTAssertNil(cb("https://a/x?callback=http://localhost:5000/cb"), "only redirect_uri counts")
        XCTAssertNil(cb("http://localhost:5000/x"), "not the URL's own port")
    }

    func testANoticeShowsThePageNeverTheQuery() {
        XCTAssertEqual(BrowserBridge.shown(URL(string: "https://claude.ai/oauth/authorize?code=true&state=secret")!), "https://claude.ai/oauth/authorize")
        XCTAssertEqual(BrowserBridge.shown(URL(string: "http://example.com:8080/")!), "http://example.com:8080")
    }

    func testTheShimLeadsEverySessionsPathAndIsBrowser() {
        let lab = Sandbox.sessionContext(imageSpec: nil, environment: [:], workingDirectory: nil, user: nil).environment
        XCTAssertEqual(lab["PATH"], GuestCommand.openShimDirectory + ":" + GuestCommand.path)
        XCTAssertEqual(lab["BROWSER"], GuestCommand.openShimPath)
        let own = Sandbox.sessionContext(imageSpec: nil, environment: ["PATH": "/x", "BROWSER": "/y"], workingDirectory: nil, user: nil).environment
        XCTAssertEqual(own["PATH"], "/x", "the caller's own PATH is kept")
        XCTAssertEqual(own["BROWSER"], "/y")
        let agent = Sandbox.sessionContext(imageSpec: AgentImages.claudeCode, environment: [:], workingDirectory: nil, user: nil).environment
        XCTAssertTrue(agent["PATH"]?.hasPrefix(GuestCommand.openShimDirectory + ":") == true, agent["PATH"] ?? "")
        XCTAssertEqual(GuestCommand.withOpenShim(GuestCommand.withOpenShim("/a:/b")), GuestCommand.openShimDirectory + ":/a:/b", "once")
        XCTAssertTrue(GuestCommand.prepareGuest(imageSpec: nil).contains(GuestCommand.openShimPath), "installed at every boot, the lab too")
        // The marker the scanner reads: `ESC ] 6340 ; doz-open ; URL BEL` (599b: the body is built per target).
        XCTAssertTrue(GuestCommand.openShim.contains("\\033]6340;%s\\007") && GuestCommand.openShim.contains("send \"doz-open;$1\""),
                      "the marker the scanner reads")
    }

    // MARK: B3 — tmux

    func testASessionInTmuxHasItsOwnServerAndKeepsDozsFeatures() throws {
        XCTAssertEqual(GuestCommand.inTmux(session: "claude", argv: ["claude", "--x"]),
                       ["/usr/local/lib/doz/bin/tmux", "-L", "doz-claude", "-f", GuestCommand.tmuxConfPath, "new-session", "-A", "-s", "claude", "claude", "--x"],
                       "Dozable's tmux, by its path (the tools layer copies it in)")
        XCTAssertEqual(GuestCommand.inTmux(session: "a.b", argv: ["sh"])[2], "doz-a_b", "tmux refuses a . in a name")
        XCTAssertEqual(GuestCommand.inTmux(session: "s", argv: ["sh"], binary: "/usr/bin/tmux")[0], "/usr/bin/tmux")
        for line in ["set -g mouse on", "set -s set-clipboard on", "terminal-features ',*:clipboard'", "set -g set-titles on"] {
            XCTAssertTrue(GuestCommand.tmuxConf.contains(line), line)
        }
        // Which tmux runs a session: Dozable's, the distro's (by its path), a bare one from an older doz, or none.
        XCTAssertEqual(GuestCommand.tmuxBinary(fromPrepare: "noise\ntmux=doz\n"), GuestCommand.dozTmuxPath)
        XCTAssertEqual(GuestCommand.tmuxBinary(fromPrepare: "tmux=sys:/usr/bin/tmux\n"), "/usr/bin/tmux")
        XCTAssertEqual(GuestCommand.tmuxBinary(fromPrepare: "tmux=yes\n"), "tmux")
        XCTAssertNil(GuestCommand.tmuxBinary(fromPrepare: "tmux=no\n"))
        XCTAssertNil(GuestCommand.tmuxBinary(fromPrepare: "tmux=sys:relative/tmux\n"), "only an absolute path")
        XCTAssertNil(GuestCommand.tmuxBinary(fromPrepare: "tmux=sys:/a b\n"))
        let prep = GuestCommand.tmuxPrepare(session: "a.b")
        XCTAssertTrue(prep.contains("/tmp/tmux-*/doz-a_b"), "this session's server, any user's")
        XCTAssertTrue(prep.contains("list-sessions -F '#{version}'"), "a running server's version decides")
        XCTAssertTrue(prep.contains("'/usr/share/terminfo/x/xterm-256color'") && prep.contains("'/etc/terminfo/x/xterm-256color'"),
                      "Dozable's tmux only where the session's terminal is described")
        XCTAssertTrue(prep.hasSuffix("if [ \"$use\" = doz ]; then echo tmux=doz; elif [ -n \"$sys\" ]; then echo \"tmux=sys:$sys\"; else echo tmux=no; fi"))
        XCTAssertEqual(GuestCommand.inTmuxForms(session: "c", argv: ["claude"]).map { $0[0] }, [GuestCommand.dozTmuxPath, "tmux", "/usr/bin/tmux", "/bin/tmux"])
        XCTAssertTrue(AgentImages.devBaselinePackages.contains("tmux") && DozableImages.labPackages.contains("tmux"))
        XCTAssertTrue(DozableSettings.perSandbox.contains(SettingKey.tmux))
        XCTAssertEqual(DozableSettings.definition(SettingKey.tmux)?.defaultValue, .bool(false), "off by default")
        let p = try DozableProject.parse("version: 1\nname: p\nimage: lab\ntmux: true\n")
        XCTAssertEqual(p.settings[SettingKey.tmux], .bool(true))
        XCTAssertTrue(GuestCommand.openShim.contains("[ -n \"${TMUX:-}\" ]"), "inside tmux the marker goes to the session's own terminal")
    }

    // MARK: settings

    func testTheClipboardIsAPerSandboxSetting() throws {
        XCTAssertTrue(DozableSettings.perSandbox.contains(SettingKey.clipboard))
        let d = try XCTUnwrap(DozableSettings.definition(SettingKey.clipboard))
        XCTAssertEqual(d.defaultValue, .string("write"))
        XCTAssertThrowsError(try d.parse("maybe"))
        XCTAssertThrowsError(try HostCore.checkedSandboxSettings([SettingKey.theme: .string("dark")]))
        XCTAssertEqual(try HostCore.checkedSandboxSettings([SettingKey.clipboard: .string("off")]), [SettingKey.clipboard: .string("off")])
    }

    func testTheSandboxValueWinsOverTheSetting() throws {
        var cfg = SandboxConfig(name: "s", image: "lab", spec: SandboxSpec(name: "s", storeRoot: URL(fileURLWithPath: "/tmp/dzb")), workspace: nil)
        let empty = DozableSettings(text: "")
        XCTAssertEqual(HostCore.sandboxValue(cfg, SettingKey.clipboard, settings: empty), .string("write"))
        cfg.settings = [SettingKey.clipboard: .string("off")]
        XCTAssertEqual(HostCore.sandboxValue(cfg, SettingKey.clipboard, settings: empty), .string("off"))
    }

    func testTheProjectFileTakesClipboard() throws {
        let p = try DozableProject.parse("version: 1\nname: p\nimage: lab\nclipboard: off\n")
        XCTAssertEqual(p.settings[SettingKey.clipboard], .string("off"))
        XCTAssertEqual(p.createOptions(folder: URL(fileURLWithPath: "/tmp/p"), file: URL(fileURLWithPath: "/tmp/p/doz_project.yaml")).settings,
                       [SettingKey.clipboard: .string("off")])
        XCTAssertThrowsError(try DozableProject.parse("version: 1\nname: p\nimage: lab\nclipboard: maybe\n"))
        XCTAssertTrue(DozableProject(name: "p", image: "lab").render().contains("# clipboard: write"))
    }

    // MARK: 853 — OSC 7501 for a program whose adapter asks it (Antigravity)

    func testStatusReportsPassThroughByDefault() {
        var s = SessionBridgeScanner()
        let input = bytes("a\u{1B}]7501;state=idle:app=antigravity\u{07}b")
        XCTAssertEqual(s.feed(input).out, input, "off by default: every other session's viewers get it as written")
    }

    func testStatusReportsAreRemovedAtEveryCutAndOtherOSCsKept() {
        let whole = bytes("ab\u{1B}]7501;?\u{1B}\\cd\u{1B}]7501;state=working:app=antigravity:msg=\(b64("Hi"))\u{07}ef\u{1B}]0;title\u{07}gh\u{1B}]7501;state=done\u{1B}\\ij")
        let want = bytes("abcdef\u{1B}]0;title\u{07}ghij")
        for cut in 0...whole.count {
            var s = SessionBridgeScanner(dropStatus: true)
            let first = s.feed(whole[..<cut]), second = s.feed(whole[cut...])
            XCTAssertEqual(first.out + second.out, want, "cut at \(cut)")
            XCTAssertTrue(first.events.isEmpty && second.events.isEmpty)
        }
    }

    func testATooLongStatusReportIsDroppedSilently() {
        var s = SessionBridgeScanner(dropStatus: true)
        let r = s.feed(bytes("x\u{1B}]7501;" + String(repeating: "a", count: 5000) + "\u{07}y"))
        XCTAssertEqual(r.out, bytes("xy"))
        XCTAssertTrue(r.events.isEmpty)
    }
}
