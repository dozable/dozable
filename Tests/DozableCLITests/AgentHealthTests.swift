import XCTest
@testable import DozableHost

/// 790b: "up means working" — the login decider (managername + the user lookup; DNS never decides), every probe
/// combination's verdict (a dead login is a survivor; DNS or the API down in a live login is network trouble and restarts
/// nothing), the seams, and the processes stranded in an older login.
final class AgentHealthTests: XCTestCase {
    typealias F = LoginGeneration.Facts

    func testTheLoginDeciderIsManagernamePlusTheUserLookup() {
        XCTAssertEqual(LoginGeneration.decide(F(asid: 1, managername: "Aqua", managernameExit: 0, userResolves: true)), .live)
        // A live login's Terminal is Aqua too: good (790.03 s2) — even with the user lookup flaking.
        XCTAssertEqual(LoginGeneration.decide(F(asid: 1, managername: "Aqua", managernameExit: 0, userResolves: false)), .live)
        // The outage: "Could not get manager name." exit 6, and `id -un` printing the bare uid.
        XCTAssertEqual(LoginGeneration.decide(F(asid: 1, managername: nil, managernameExit: 6, userResolves: false)), .dead)
        // managername failing alone is not a dead login.
        XCTAssertEqual(LoginGeneration.decide(F(asid: 1, managername: nil, managernameExit: 6, userResolves: true)), .background)
        // ssh's session.
        XCTAssertEqual(LoginGeneration.decide(F(asid: 1, managername: "Background", managernameExit: 0, userResolves: true)), .background)
    }

    func testTheAsidOnlyEverSaysDifferentOrUnknown() {
        XCTAssertEqual(LoginGeneration.differs(100, from: 200), true)
        XCTAssertEqual(LoginGeneration.differs(200, from: 200), false)
        XCTAssertNil(LoginGeneration.differs(nil, from: 200))
        XCTAssertNil(LoginGeneration.differs(100, from: nil))
        XCTAssertNil(LoginGeneration.differs(0, from: 200), "0 is no asid")
    }

    func testEveryProbeCombination() {
        let probes: [AgentHealth.Probe] = [.ok, .failed, .unknown]
        for login in [LoginGeneration.State.live, .dead, .background] {
            for alive in [true, false, nil] as [Bool?] {
                for inLogin in [true, false, nil] as [Bool?] {
                    for dns in probes {
                        for api in probes {
                            let v = AgentHealth.decide(.init(processAlive: alive, login: login, agentInDaemonLogin: inLogin, dns: dns, api: api))
                            XCTAssertFalse(v.restarts, "no probe ever restarts anything (\(v))")
                            switch login {
                            case .dead:
                                XCTAssertEqual(v, .survivor, "a dead login is a survivor, whatever the rest says")
                            case .background:
                                XCTAssertEqual(v, alive == false ? .notRunning : .noDesktopLogin)
                            case .live:
                                if alive == false { XCTAssertEqual(v, .notRunning); continue }
                                if inLogin == false { XCTAssertEqual(v, .oldLogin); continue }
                                if dns == .failed { XCTAssertEqual(v, .networkTrouble("DNS does not answer")); continue }
                                if api == .failed { XCTAssertEqual(v, .networkTrouble("the model's API does not answer")); continue }
                                XCTAssertEqual(v, .working)
                            }
                        }
                    }
                }
            }
        }
    }

    func testDNSDownInALiveLoginIsNetworkTroubleNeverAReplacement() {
        let v = AgentHealth.decideDaemon(login: .live, dns: .failed, api: .unknown)
        XCTAssertEqual(v, .networkTrouble("DNS does not answer"))
        XCTAssertTrue(v.words.contains("nothing is restarted"))
        let r = HealthReport(login: .live, dns: .failed, api: .unknown, verdict: v, at: Date())
        XCTAssertEqual(r.verdict, "network-trouble")
        XCTAssertEqual(LoginStart.decide(heldAt: nil, bootTime: .distantPast,
                                         daemon: LoginStart.Daemon(pid: 9, keychainLocked: nil, login: .live, loginSession: 1),
                                         alwaysOn: true, keepers: 0, me: LoginStart.Me(asid: 2, state: .live)), .running(9),
                       "a live login's daemon with no DNS is left running")
    }

    func testTheSeams() async {
        let g = ["DOZ_TEST_GUARD": "1"]
        // A guarded run without its seam looks at nothing of the real login.
        let f = LoginGeneration.facts(environment: g)
        XCTAssertNil(f.asid)
        XCTAssertEqual(LoginGeneration.decide(f), .live)
        XCTAssertEqual(LoginGeneration.asid(environment: g.merging(["DOZ_TEST_LOGIN_SESSION": "777"]) { $1 }), 777)
        XCTAssertFalse(LoginGeneration.userResolves(environment: g.merging(["DOZ_TEST_HEALTH_USER": "fail"]) { $1 }))
        XCTAssertTrue(LoginGeneration.userResolves(environment: g))
        var dead = g
        dead["DOZ_TEST_LOGIN_SESSION"] = "100"
        dead["DOZ_TEST_HEALTH_USER"] = "fail"
        dead["DOZ_TEST_LAUNCHCTL"] = "/usr/bin/false"
        XCTAssertEqual(LoginGeneration.state(environment: dead).0, .dead, "the seam launchctl failing + no user: dead")
        let dnsUnknown = await AgentHealth.dns(environment: g)
        let dnsOK = await AgentHealth.dns(environment: g.merging(["DOZ_TEST_HEALTH_DNS": "ok"]) { $1 })
        let dnsFail = await AgentHealth.dns(environment: g.merging(["DOZ_TEST_HEALTH_DNS": "fail"]) { $1 })
        XCTAssertEqual([dnsUnknown, dnsOK, dnsFail], [.unknown, .ok, .failed])
        let apiUnknown = await AgentHealth.api(environment: g)
        let apiOutside = await AgentHealth.api(environment: g.merging(["DOZ_TEST_HEALTH_API": "https://example.com/"]) { $1 })
        let apiDown = await AgentHealth.api(timeout: 2, environment: g.merging(["DOZ_TEST_HEALTH_API": "http://127.0.0.1:9/"]) { $1 })
        XCTAssertEqual(apiUnknown, .unknown)
        XCTAssertEqual(apiOutside, .unknown, "a guarded run never reaches beyond this Mac")
        XCTAssertEqual(apiDown, .failed, "nothing listening: down")
    }

    func testAnyHTTPStatusIsUp() async throws {
        // A one-shot local server that answers 404 (the bare API address's answer from a healthy login: 790.03 #1).
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 4)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        let t = Thread {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var buf = [UInt8](repeating: 0, count: 2048)
            _ = read(c, &buf, buf.count)
            let resp = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            _ = resp.withCString { write(c, $0, strlen($0)) }
            close(c)
        }
        t.start()
        defer { close(fd) }
        let p = await AgentHealth.api(environment: ["DOZ_TEST_GUARD": "1", "DOZ_TEST_HEALTH_API": "http://127.0.0.1:\(port)/"])
        XCTAssertEqual(p, .ok, "a 404 is an answer: up")
    }

    func testStrandedProcessesAreOnlyOursFromBeforeThisLogin() {
        let ws = Date(timeIntervalSince1970: 2_000_000)
        let before = ws.addingTimeInterval(-3600), after = ws.addingTimeInterval(3600)
        let me: uid_t = 502
        let procs: [StrandedProcesses.Proc] = [
            .init(pid: 10, ppid: 1, uid: me, startedAt: before, name: "doz", path: "/opt/homebrew/opt/doz/libexec/doz/doz", args: ["doz", "ui", "start"]),
            .init(pid: 11, ppid: 1, uid: me, startedAt: before, name: "claude", path: "/Users/x/.local/bin/claude", args: ["claude", "daemon", "run"]),
            .init(pid: 12, ppid: 1, uid: me, startedAt: before, name: "deckhold-mac", path: "/x/deckhold-mac", args: ["deckhold-mac", "serve"]),
            .init(pid: 13, ppid: 1, uid: me, startedAt: after, name: "doz", path: "/x/doz", args: ["doz", "daemon"]),           // this login
            .init(pid: 14, ppid: 1, uid: 501, startedAt: before, name: "doz", path: "/x/doz", args: ["doz", "daemon"]),         // not ours
            .init(pid: 15, ppid: 1, uid: me, startedAt: before, name: "Safari", path: "/Applications/Safari.app/x", args: []), // not named
            .init(pid: 16, ppid: 99, uid: me, startedAt: before, name: "doz", path: "/x/doz", args: ["doz", "ls"]),            // a child
            .init(pid: 17, ppid: 1, uid: me, startedAt: before, name: "claude", path: "/x/claude", args: ["claude", "-p", "hi"]),
        ]
        let found = StrandedProcesses.stranded(procs, uid: me, windowServerStart: ws)
        XCTAssertEqual(found.map(\.pid), [10, 11, 12])
        XCTAssertEqual(found.first { $0.pid == 11 }?.what, "Claude Code's own background host (claude daemon run)")
        XCTAssertEqual(found.first { $0.pid == 11 }?.whose, "claude")
        XCTAssertEqual(found.first { $0.pid == 10 }?.what, "another Dozable store's doz ui start")
        // B10: this store's own stale `doz ui` is named first, as this Dozable's own, with what to do (by its own name).
        let ui = StrandedProcesses.Proc(pid: 31105, ppid: 1, uid: me, startedAt: before, name: "doz", path: "/Users/x/.local/doz-dev/libexec/doz/doz",
                                         args: ["doz", "ui", "start", "--launched", "--no-open", "--store", "/Users/x/doz-dev-store", "--restarted"])
        let canary = StrandedProcesses.Proc(pid: 7861, ppid: 1, uid: me, startedAt: before.addingTimeInterval(-60), name: "doz", path: "/opt/homebrew/opt/doz-canary/libexec/doz/doz",
                                             args: ["doz", "ui", "start", "--launched", "--no-open", "--store", "/Users/x/Library/Application Support/doz", "--restarted"])
        let mine = StrandedProcesses.stranded([canary, ui], uid: me, windowServerStart: ws, store: "/Users/x/doz-dev-store", command: "doz-dev")
        XCTAssertEqual(mine.map(\.pid), [31105, 7861], "this store's first")
        XCTAssertEqual(mine.first?.whose, "this-store")
        XCTAssertEqual(mine.first?.what, "this Dozable's own doz ui start")
        XCTAssertEqual(mine.first?.todo, "doz-dev ui stop, then doz-dev ui (it starts again in this login)")
        XCTAssertEqual(mine.last?.whose, "other-store")
        XCTAssertTrue(mine.last?.what.contains("another Dozable store's doz ui start") == true)
        XCTAssertTrue(StrandedProcesses.stranded(procs, uid: me, windowServerStart: nil).isEmpty, "no WindowServer: nothing said")
        XCTAssertNil(StrandedProcesses.look(environment: ["DOZ_TEST_GUARD": "1"]), "a guarded run looks at nothing")
        // B10's cause: WindowServer is another user's process — proc_pidinfo refuses it; the scan reads it through sysctl.
        let scan = StrandedProcesses.scan()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-x", "WindowServer"]
        p.standardOutput = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        if p.terminationStatus == 0 { XCTAssertNotNil(scan.windowServer, "WindowServer runs: its start is read") }
    }

    func testWhatARestartLosesIsWorded() {
        XCTAssertEqual(ChildProgram.words([ChildProgram(pid: 1, name: "node", ports: [4319]), ChildProgram(pid: 2, name: "python3", ports: [])]),
                       "node :4319, python3")
        // A real child of this process: its name and its listening port.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 1)
        XCTAssertTrue(ChildProgram.listeningPorts(getpid()).count >= 1, "this process listens on one port")
        close(fd)
    }
}
