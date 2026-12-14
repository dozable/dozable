import Darwin
import Foundation
@testable import DozableKit
import XCTest
@testable import DozableHost

/// 683: a fenced session's network — its permissions (this Mac's Standard), its proxy variables, the profile's network
/// rules (only its proxy port and its own --local-ports; Locked closes certificate trust), the loopback socket, and that
/// sandbox-exec enforces those rules.
final class MacFenceNetworkTests: XCTestCase {
    var w: FenceScratch!
    override func setUpWithError() throws { w = try FenceScratch() }
    override func tearDown() { w.remove() }

    func testPermissions() throws {
        let std = try MacFenceNetwork.policy(words: ["standard"])
        XCTAssertEqual(std.permissions, AgentPermissions.normalized(["model", "update", "github", "error-reports", "install:node", "install:python",
                                                                     "install:go", "install:rust", "install:swift"]))
        XCTAssertFalse(std.permissions!.contains("install:system"), "this Mac has no apt/apk")
        XCTAssertEqual(AgentPermissions.presetName(std.permissions!, base: AgentPermissions.macBase), "agent")
        XCTAssertEqual(try MacFenceNetwork.policy(words: ["locked"]).permissions, ["model"])
        XCTAssertTrue(try MacFenceNetwork.policy(words: ["open"]).permissions!.contains("web"))
        let custom = try MacFenceNetwork.policy(words: ["standard,-install:rust", "web", "site:api.example.com"])
        XCTAssertFalse(custom.permissions!.contains("install:rust"))
        XCTAssertTrue(custom.permissions!.contains("web"))
        let site = try MacFenceNetwork.policy(words: ["locked", "site:api.example.com"])
        XCTAssertTrue(site.rules.contains { $0.host == "api.example.com" && $0.action == .allow })
        XCTAssertEqual(site.evaluateConnection(host: "api.example.com", port: 443).kind, .allow)
        XCTAssertThrowsError(try MacFenceNetwork.policy(words: ["no-such-permission"]))
        XCTAssertThrowsError(try MacFenceNetwork.policy(words: ["site:"]))
        XCTAssertFalse(MacFenceNetwork.trust(try MacFenceNetwork.policy(words: ["locked"])), "Locked: no certificate trust on its behalf")
        XCTAssertTrue(MacFenceNetwork.trust(std))
        // Swift's hosts are allowed under this Mac's Standard; a stored Open sandbox without install:swift is still Open.
        XCTAssertEqual(std.evaluateConnection(host: "download.swift.org", port: 443).kind, .allow)
        let oldOpen = AgentPermissions.preset("open", base: nil)!.filter { $0 != "install:swift" }
        XCTAssertEqual(AgentPermissions.presetName(oldOpen, base: nil), "open")
    }

    func testTheProxyVariables() {
        let e = MacFenceEnvironment.proxy(port: 41234, password: "PW", etc: "/s/etc")
        for k in ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy"] {
            XCTAssertEqual(e[k], "http://doz:PW@127.0.0.1:41234", k)
        }
        XCTAssertEqual(e["NO_PROXY"], "localhost,127.0.0.1,::1")
        XCTAssertEqual(e["NODE_USE_ENV_PROXY"], "1")
        XCTAssertEqual(e["GIT_CONFIG_KEY_0"], "http.proxyAuthMethod")
        XCTAssertEqual(e["NODE_EXTRA_CA_CERTS"], "/s/etc/ca.pem")
        XCTAssertEqual(e["SSL_CERT_FILE"], "/s/etc/ca-bundle.pem")
        XCTAssertNil(MacFenceEnvironment.proxy(port: 1, password: "x", etc: nil)["NODE_EXTRA_CA_CERTS"], "no CA: no CA variables")
    }

    func testTheProfilesNetworkRules() throws {
        var f = try w.fence()
        let sockRule = "(allow network-bind network-inbound (local unix-socket (subpath \"\(f.claudeSockets)\")))"
        let logRule = "(allow network-outbound (literal \"/private/var/run/syslog\"))"
        XCTAssertEqual(MacFenceProfile.render(f).split(separator: "\n").filter { $0.contains("network-") }.map(String.init), [sockRule, logRule],
                       "no proxy: no network at all — only its own Claude Code inbox socket (794) and the system logger (892)")
        f.proxyPort = 41234
        f.localPorts = [3000, 8765]
        let p = MacFenceProfile.render(f)
        let net = p.split(separator: "\n").filter { $0.contains("network-") }.map(String.init)
        XCTAssertEqual(net, [
            "(allow network-outbound (remote tcp \"localhost:41234\"))",
            "(allow network-bind network-inbound (local tcp \"localhost:3000\"))",
            "(allow network-outbound (remote tcp \"localhost:3000\"))",
            "(allow network-bind network-inbound (local tcp \"localhost:8765\"))",
            "(allow network-outbound (remote tcp \"localhost:8765\"))",
            sockRule,
            logRule,
        ], "the proxy's port and its own ports — nothing else (no DNS, no other bind but its inbox socket, no other send but the logger's)")
        XCTAssertTrue(p.contains("com.apple.trustd"))
        f.trust = false
        let locked = MacFenceProfile.render(f)
        XCTAssertFalse(locked.contains("com.apple.trustd") || locked.contains("com.apple.ocspd"), "Locked: trustd closed")
        XCTAssertTrue(f.line().contains("network through Dozable's proxy"))
    }

    /// 687: `mac.fence_loopback_listen` — bind and accept on any TCP port; NEVER an outbound rule beyond the proxy and its
    /// own ports (an outbound localhost:* would reach every other program's loopback port).
    func testListeningOnAnyPort_neverOutbound() throws {
        var f = try w.fence()
        f.proxyPort = 41234
        f.localPorts = [3000]
        XCTAssertFalse(MacFenceProfile.render(f).contains("localhost:*"), "off (the default): no rule for any port")
        XCTAssertFalse(f.line().contains("any port"))
        f.loopbackListen = true
        let net = MacFenceProfile.render(f).split(separator: "\n").filter { $0.contains("network-") }.map(String.init)
        XCTAssertTrue(net.contains("(allow network-bind network-inbound (local tcp \"localhost:*\"))"))
        XCTAssertEqual(net.filter { $0.contains("network-outbound") }, [
            "(allow network-outbound (remote tcp \"localhost:41234\"))",
            "(allow network-outbound (remote tcp \"localhost:3000\"))",
            "(allow network-outbound (literal \"/private/var/run/syslog\"))",
        ], "outbound unchanged")
        XCTAssertFalse(net.contains { $0.contains("udp") || $0.contains("local ip") }, "TCP only")
        XCTAssertTrue(f.line().contains("it may listen on any port"))
        // Recorded, and said in the capabilities.
        let rec = f.record(profileSHA256: "x", gitBaseline: nil)
        XCTAssertEqual(rec.loopbackListen, true)
        var shape = MacCapabilityShape(session: "s", workdir: f.workdir, fenced: true)
        XCTAssertFalse(MacFence.capabilities(shape).contains { $0.id == "listen" })
        shape.loopbackListen = true
        let cap = MacFence.capabilities(shape).first { $0.id == "listen" }
        XCTAssertEqual(cap?.state, "any port")
        XCTAssertTrue(cap?.sentence.contains("reachable from your network") == true, "the limit is said")
    }

    /// 822 (791.B9): `--any-local-port` — listen on any port and connect to any port of the loopback, but Dozable's own,
    /// refused after; recorded, kept, a widening, said with its trade; and enforced (sandbox-exec, below).
    func testAnyLocalPort() throws {
        var f = try w.fence()
        f.proxyPort = 41234
        XCTAssertFalse(MacFenceProfile.render(f).contains("localhost:*"))
        f.anyLocalPort = true
        f.dozablePorts = [8790, 8791, 51698]
        let net = MacFenceProfile.render(f).split(separator: "\n").filter { $0.contains("network-") }.map(String.init)
        XCTAssertTrue(net.contains("(allow network-bind network-inbound (local tcp \"localhost:*\"))"))
        let any = try XCTUnwrap(net.firstIndex(of: "(allow network-outbound (remote tcp \"localhost:*\"))"))
        for p in [8790, 8791, 51698] {
            let d = try XCTUnwrap(net.firstIndex { $0.hasPrefix("(deny network-outbound (remote tcp \"localhost:\(p)\") (with message") }, "Dozable's \(p) refused")
            XCTAssertGreaterThan(d, any, "after the wildcard (the last match wins)")
        }
        XCTAssertFalse(net.contains { $0.contains("udp") }, "TCP only")
        XCTAssertTrue(f.line().contains("any port of this Mac's loopback but Dozable's own"))
        let rec = f.record(profileSHA256: "x", gitBaseline: nil)
        XCTAssertEqual(rec.anyLocalPort, true)
        XCTAssertEqual(rec.dozablePorts, [8790, 8791, 51698])
        XCTAssertEqual(rec.request.anyLocalPort, true, "a restart keeps it")
        XCTAssertEqual(MacFenceRow(rec).state, "fenced · any local port")
        XCTAssertTrue(f.grants.widens(try w.fence().grants))
        XCTAssertTrue(MacAgentPrompt.facts(fence: f, agent: nil, workdir: f.workdir).contains("connect to any localhost port"))
        var shape = MacCapabilityShape(session: "s", workdir: f.workdir, fenced: true)
        shape.anyLocalPort = true
        let cap = MacFence.capabilities(shape).first { $0.id == "listen" }
        XCTAssertEqual(cap?.state, "any (not Dozable's own)")
        XCTAssertTrue(cap?.sentence.contains("other programs' local services") == true && cap?.sentence.contains("reachable from your network") == true,
                      "the trade is said")
        // Made from the request.
        var q = MacFenceRequest(); q.anyLocalPort = true
        XCTAssertTrue(try MacFence.make(session: "s1", workdir: w.work, request: q, places: w.places, path: "/usr/bin", fenceRead: [], hooksPathGlobal: nil,
                                        scratch: w.store).anyLocalPort)
        // Dozable's own: the chat server's ports from the settings.
        let mine = HostCore.dozableLocalPorts(DozableSettings(text: "[chat]\npage_port = 9001\nline_port = 9002\n"))
        XCTAssertTrue(mine.contains(9001) && mine.contains(9002))
    }

    /// 822, enforced: its own server on a free port answers; a Dozable port does not.
    func testAnyLocalPortIsHeld() throws {
        let (proxyFD, proxyPort) = try MacFenceNetwork.bindLoopback()
        defer { close(proxyFD) }
        let (dozFD, dozPort) = try MacFenceNetwork.bindLoopback()
        defer { close(dozFD) }
        listen(dozFD, 1)
        var f = try w.fence()
        _ = try MacFenceSessionFolder.prepare(f, previous: nil, person: .init())
        f.proxyPort = proxyPort
        f.anyLocalPort = true
        f.dozablePorts = [dozPort]
        let env = ["xcrun_db": f.cache + "/xcrun_db", "TMPDIR": f.tmp + "/", "PYTHONPYCACHEPREFIX": f.cache + "/python"]
        let p = MacFenceProfile.render(f)
        let own = "import socket; s=socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(1); c=socket.socket(); c.connect(s.getsockname())"
        XCTAssertEqual(w.sandboxed(p, ["/usr/bin/python3", "-c", own], env: env).code, 0, "its own server on a free port")
        XCTAssertNotEqual(w.sandboxed(p, ["/usr/bin/nc", "-z", "-w", "2", "127.0.0.1", String(dozPort)], env: env).code, 0, "Dozable's port refused")
        XCTAssertEqual(w.sandboxed(p, ["/usr/bin/nc", "-z", "-w", "2", "127.0.0.1", String(proxyPort)], env: env).code, 0, "its proxy still")
    }

    func testLocalPortsAreChecked() {
        XCTAssertEqual(try MacFence.localPorts([3000, 3000, 8080]), [3000, 8080])
        XCTAssertThrowsError(try MacFence.localPorts([80]), "below 1024")
        XCTAssertThrowsError(try MacFence.localPorts([70000]))
        XCTAssertThrowsError(try MacFence.localPorts(Array(4000...4008)), "at most 8")
    }

    func testTheLoopbackSocket() throws {
        let (fd, port) = try MacFenceNetwork.bindLoopback()
        defer { close(fd) }
        XCTAssertGreaterThan(port, 0)
        XCTAssertEqual(MacFenceNetwork.port(of: fd), port)
        // Nobody else can take the port while it is held (± SO_REUSEADDR / SO_REUSEPORT).
        for opt in [Int32(0), SO_REUSEADDR, SO_REUSEPORT] {
            let s = socket(AF_INET, SOCK_STREAM, 0)
            var one: Int32 = 1
            if opt != 0 { setsockopt(s, SOL_SOCKET, opt, &one, 4) }
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            XCTAssertNotEqual(r, 0, "bind on the held port refused (option \(opt))")
            close(s)
        }
    }

    /// sandbox-exec enforces the network rules: its proxy port only; DNS closed; its own port to listen on.
    func testTheProfileHoldsItsNetwork() throws {
        let (proxyFD, proxyPort) = try MacFenceNetwork.bindLoopback()
        defer { close(proxyFD) }
        let (otherFD, otherPort) = try MacFenceNetwork.bindLoopback()
        defer { close(otherFD) }
        var f = try w.fence()
        _ = try MacFenceSessionFolder.prepare(f, previous: nil, person: .init())
        f.proxyPort = proxyPort
        f.localPorts = [UInt16(47_000 + getpid() % 500)]
        let rendered = MacFenceProfile.render(f)
        // The xcrun shim in front of python3 keeps its cache where the fence lets it (as the session's environment does).
        let env = ["xcrun_db": f.cache + "/xcrun_db", "TMPDIR": f.tmp + "/", "PYTHONPYCACHEPREFIX": f.cache + "/python"]
        let scratch = self.w!
        func sandboxed(_ p: String, _ argv: [String]) -> (code: Int32, err: String) { scratch.sandboxed(p, argv, env: env) }
        let p = rendered
        XCTAssertEqual(sandboxed(p, ["/usr/bin/nc", "-z", "-w", "2", "127.0.0.1", String(proxyPort)]).code, 0, "its proxy's port")
        XCTAssertNotEqual(sandboxed(p, ["/usr/bin/nc", "-z", "-w", "2", "127.0.0.1", String(otherPort)]).code, 0, "another port of this Mac")
        XCTAssertNotEqual(sandboxed(p, ["/usr/bin/python3", "-c", "import socket; socket.getaddrinfo('example.com', 443)"]).code, 0, "DNS closed")
        XCTAssertEqual(sandboxed(p, ["/usr/bin/python3", "-c", "import socket; socket.getaddrinfo('localhost', 443)"]).code, 0, "localhost resolves")
        let port = f.localPorts[0]
        XCTAssertEqual(sandboxed(p, ["/usr/bin/python3", "-c", "import socket; s=socket.socket(); s.bind(('127.0.0.1', \(port))); s.listen(1)"]).code, 0,
                       "its own --local-port")
        XCTAssertNotEqual(sandboxed(p, ["/usr/bin/python3", "-c", "import socket; s=socket.socket(); s.bind(('127.0.0.1', \(port + 1))); s.listen(1)"]).code, 0,
                          "any other port")
        XCTAssertNotEqual(sandboxed(p, ["/usr/bin/python3", "-c", "import socket; socket.socket(socket.AF_INET, socket.SOCK_DGRAM).sendto(b'x', ('127.0.0.1', 9))"]).code, 0,
                          "UDP")
    }

    /// 892: the system logger's socket — a fenced program may connect to it (libSystem's own reports go there) and do
    /// nothing else with it: no file rule names it or its folder, and no other socket beside it (mDNSResponder's stays shut —
    /// the control: unfenced, that connect succeeds).
    /// Connect only — the test sends nothing to the real log.
    func testTheSystemLoggerSocketIsSendOnly() throws {
        var f = try w.fence()
        _ = try MacFenceSessionFolder.prepare(f, previous: nil, person: .init())
        let (proxyFD, proxyPort) = try MacFenceNetwork.bindLoopback()
        defer { close(proxyFD) }
        f.proxyPort = proxyPort
        let p = MacFenceProfile.render(f)
        let env = ["xcrun_db": f.cache + "/xcrun_db", "TMPDIR": f.tmp + "/", "PYTHONPYCACHEPREFIX": f.cache + "/python"]
        func py(_ code: String) -> Int32 { w.sandboxed(p, ["/usr/bin/python3", "-c", code], env: env).code }
        let connect = { (path: String) in "import socket; s=socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM); s.connect('\(path)')" }
        XCTAssertEqual(py(connect(MacFenceProfile.systemLogSocket)), 0, "the system logger's socket: connect")
        XCTAssertFalse(p.split(separator: "\n").contains { $0.contains("file-") && $0.contains("/private/var/run") },
                       "no file rule reaches it or its folder: send only")
        XCTAssertNotEqual(py("import socket; s=socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect('/private/var/run/mDNSResponder')"), 0,
                          "another system socket stays shut")
    }

    func testTheSeamIsGuarded() {
        XCTAssertTrue(MacFenceNetwork.upstreamsForTests(["DOZ_TEST_REAL_MAC": "1", "DOZ_TEST_FENCE_UPSTREAMS": "a.doz.test=127.0.0.1:9"]).isEmpty,
                      "not in an unguarded run")
        let m = MacFenceNetwork.upstreamsForTests(["DOZ_TEST_GUARD": "1", "DOZ_TEST_FENCE_UPSTREAMS": "A.doz.test=127.0.0.1:9,b=10.0.0.1:9,c"])
        XCTAssertEqual(m, ["a.doz.test": EgressProxy.UpstreamAddress(host: "127.0.0.1", port: 9)], "only 127.0.0.1, only well-formed")
    }
}

/// 683: the fence's refusals in the system log — only the kernel's lines, and a line is a session's ONLY when the text
/// after its LAST newline is that session's tag.
final class MacFenceDenialsTests: XCTestCase {
    func line(_ msg: String, pid: Int = 0, image: String = "/kernel") -> Data {
        let o: [String: Any] = ["processID": pid, "processImagePath": image, "eventMessage": msg, "timestamp": "2026-11-13 09:49:09.318022+1100"]
        return try! JSONSerialization.data(withJSONObject: o)
    }

    func testParse() {
        let tag = "0123456789abcdef"
        let got = MacFenceDenials.parse(line("Sandbox: cat(14656) deny(1) file-read-data /Users/x/.ssh/id\ndoz-fence:\(tag)"))
        XCTAssertEqual(got?.0, tag)
        XCTAssertEqual(got?.1.process, "cat")
        XCTAssertEqual(got?.1.pid, 14656)
        XCTAssertEqual(got?.1.operation, "file-read-data")
        XCTAssertEqual(got?.1.target, "/Users/x/.ssh/id")
        XCTAssertNil(MacFenceDenials.parse(line("Sandbox: cat(1) deny(1) file-read-data /x\ndoz-fence:\(tag)", pid: 123, image: "/usr/bin/logger")),
                     "a user process's line is never taken")
        XCTAssertNil(MacFenceDenials.parse(line("Sandbox: cat(1) deny(1) file-read-data /x")), "no tag")
        XCTAssertNil(MacFenceDenials.parse(line("Sandbox: cat(1) deny(1) file-read-data /x\ndoz-fence:short")), "not a tag")
        // A path that holds another session's tag: the line still belongs to the session whose tag is LAST.
        let spoof = MacFenceDenials.parse(line("Sandbox: cat(1) deny(1) file-read-data /x\ndoz-fence:ffffffffffffffff\ndoz-fence:\(tag)"))
        XCTAssertEqual(spoof?.0, tag)
        XCTAssertTrue(spoof?.1.target.contains("ffffffffffffffff") == true)
    }

    func testRingsPerSession() {
        let d = MacFenceDenials(environment: ["DOZ_TEST_GUARD": "1", "DOZ_TEST_FENCE_LOG": "unavailable"])
        d.watch(session: "a", tag: "aaaaaaaaaaaaaaaa")
        d.watch(session: "b", tag: "bbbbbbbbbbbbbbbb")
        XCTAssertEqual(d.status, "unavailable", "the seam: as an account that may not read the log")
        for i in 0..<300 { d.take(line("Sandbox: cat(\(i)) deny(1) file-read-data /p\(i)\ndoz-fence:aaaaaaaaaaaaaaaa")) }
        d.take(line("Sandbox: cat(9) deny(1) file-read-data /x\ndoz-fence:bbbbbbbbbbbbbbbb\ndoz-fence:aaaaaaaaaaaaaaaa"))
        XCTAssertEqual(d.denials("a").count, MacFenceDenials.ringSize)
        XCTAssertEqual(d.denials("b").count, 0, "a's path naming b's tag never reaches b")
        d.take(line("Sandbox: cat(9) deny(1) file-read-data /y\ndoz-fence:cccccccccccccccc"))
        XCTAssertEqual(d.denials("a").count + d.denials("b").count, MacFenceDenials.ringSize, "an unknown tag goes nowhere")
    }

    /// 885: the predicate asks `log` for no more than `parse` can keep — and keeps every line `parse` keeps (the kernel's,
    /// pid 0, carrying `doz-fence:`): it is never what decides.
    func testThePredicateIsNarrowButLosesNothing() {
        let p = MacFenceDenials.predicate
        XCTAssertTrue(p.contains(#"sender == "Sandbox""#))
        XCTAssertTrue(p.contains("processID == 0"))
        XCTAssertTrue(p.contains(#"eventMessage CONTAINS "doz-fence:""#))
        XCTAssertFalse(p.contains(" OR "), "only ANDs: it can only narrow")
        // What parse keeps is exactly within it: pid 0 and a message carrying the tag.
        let kept = line("Sandbox: cat(1) deny(1) file-read-data /x\ndoz-fence:0123456789abcdef")
        XCTAssertNotNil(MacFenceDenials.parse(kept))
        let o = try! JSONSerialization.jsonObject(with: kept) as! [String: Any]
        XCTAssertEqual(o["processID"] as? Int, 0)
        XCTAssertTrue((o["eventMessage"] as! String).contains("doz-fence:"))
    }

    /// 885: lines out of reads, wherever the reads split them; an over-long line dropped whole.
    func testTheLineSplitter() {
        func lines(_ chunks: [String], limit: Int = 1 << 20) -> [String] {
            var s = LineSplitter(limit: limit), out: [String] = []
            for c in chunks { Array(c.utf8).withUnsafeBytes { s.feed($0) { out.append(String(decoding: $0, as: UTF8.self)) } } }
            return out
        }
        XCTAssertEqual(lines(["a\nb\n"]), ["a", "b"])
        XCTAssertEqual(lines(["a", "b\nc", "d\n", "\n"]), ["ab", "cd", ""])
        XCTAssertEqual(lines(["abc"]), [], "no newline yet: nothing")
        XCTAssertEqual(lines(["0123456789", "ab\nok\n"], limit: 8), ["ok"], "over the limit: dropped up to its newline")
        XCTAssertEqual(lines(["0123456789ab", "cd\nok\n"], limit: 8), ["ok"])
        var s = LineSplitter()
        Array("x\nhalf".utf8).withUnsafeBytes { s.feed($0) { _ in } }
        XCTAssertEqual(s.pendingCount, 4)
    }

    /// 885 — the leak: the reader thread has no autorelease pool of its own, and every line used to leave ~18 KB behind
    /// (14 GB in 2.7 days). Thousands of real-sized lines, matching and not, through the per-read handler on THIS thread
    /// (whose pool does not drain during the test either): the process's malloc'd bytes stay within a small bound once
    /// the ring is full.
    func testPerLineMemoryStaysFlat() {
        let d = MacFenceDenials(environment: ["DOZ_TEST_GUARD": "1", "DOZ_TEST_FENCE_LOG": "unavailable"])
        d.watch(session: "a", tag: "aaaaaaaaaaaaaaaa")
        let pad = String(repeating: "/very/long/path/segment", count: 30)
        func chunk(_ i: Int) -> [UInt8] {
            var o: [String: Any] = ["processID": 0, "processImagePath": "/kernel", "timestamp": "2026-11-13 09:49:09.318022+1100",
                                    "subsystem": "com.apple.sandbox.reporting", "category": "violation", "senderImagePath": "/System/Library/Extensions/Sandbox.kext"]
            o["eventMessage"] = i % 3 == 0 ? "Sandbox: other(\(i)) deny(1) mach-lookup com.apple.x\(pad)"
                : "Sandbox: cat(\(i)) deny(1) file-read-data \(pad)/\(i)\ndoz-fence:aaaaaaaaaaaaaaaa"
            return Array(try! JSONSerialization.data(withJSONObject: o)) + [10]
        }
        let chunks = (0..<64).map(chunk)
        var lines = LineSplitter()
        func run(_ n: Int, from: Int) { for i in from..<(from + n) { chunks[i % chunks.count].withUnsafeBytes { d.consume($0, &lines) } } }
        func inUse() -> Int {
            var st = malloc_statistics_t()
            malloc_zone_statistics(nil, &st)
            return Int(st.size_in_use)
        }
        run(1000, from: 0)                      // the ring fills (256), every formatter and cache is made
        let before = inUse()
        run(4000, from: 1000)
        let grew = inUse() - before
        XCTAssertEqual(d.denials("a").count, MacFenceDenials.ringSize)
        // Without the pools this grows by several MB (4000 lines × ≥ 1.5 KB); with them it is noise.
        XCTAssertLessThan(grew, 1 << 20, "malloc'd bytes grew \(grew) over 4000 lines")
    }
}

/// A first-run bug: an allowed HTTPS site failed every tool's certificate check inside the fence (curl 60) — the session's
/// bundle was `/etc/ssl/cert.pem` + its CA, and Apple's cert.pem lacks roots the System Roots keychain has (the site's
/// chain ended at one); outside the fence the tools fall back to the keychain's trust, which the fence closes. The bundle
/// is now cert.pem, then every system anchor it lacks, then the session's CA.
final class MacFenceCABundleTests: XCTestCase {
    func ders(_ pem: String) -> [Data] {
        pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().compactMap { b in
            guard let e = b.range(of: "-----END CERTIFICATE-----") else { return nil }
            return Data(base64Encoded: String(b[..<e.lowerBound].filter { !$0.isWhitespace }))
        }
    }

    func testTheBundleHoldsEverySystemAnchorOnce() throws {
        let anchors = MacFenceNetwork.systemAnchorsDER()
        XCTAssertGreaterThan(anchors.count, 50, "this Mac's system anchors are read")
        let bundle = MacFenceNetwork.systemBundle()
        let held = ders(bundle)
        for a in anchors { XCTAssertTrue(held.contains(a), "a system anchor is in the bundle") }
        XCTAssertEqual(Set(held).count, held.count, "each root once")
        let file = (try? String(contentsOfFile: "/private/etc/ssl/cert.pem", encoding: .utf8)) ?? ""
        XCTAssertTrue(bundle.hasPrefix(file), "cert.pem first, unchanged")
    }

    func testMergeIsPureAndDeduplicates() throws {
        let a = Data((0..<200).map { UInt8($0) }), b = Data((0..<90).map { UInt8(255 - $0) })
        let pemA = "-----BEGIN CERTIFICATE-----\n" + a.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n-----END CERTIFICATE-----"
        let m = MacFenceNetwork.mergedBundle(file: pemA, anchors: [a, b, b])
        XCTAssertEqual(ders(m), [a, b])
        XCTAssertTrue(m.hasPrefix(pemA + "\n"))
        XCTAssertEqual(ders(MacFenceNetwork.mergedBundle(file: "", anchors: [b])), [b])
        XCTAssertEqual(MacFenceNetwork.mergedBundle(file: "", anchors: []), "")
    }
}
