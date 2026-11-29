import Darwin
import Foundation
import XCTest
@testable import DozableHost

/// 791e: services' rules, pure — names, health, ports and their holders, the state in a word, three failed probes, a
/// deploy window's length, a secret file's rules, the store's file. The daemon end to end is `make test-cli-host` S1–S10.
final class ServicePolicyTests: XCTestCase {
    func svc(_ n: String, port: Int? = nil, owner: String = "mac") -> ServiceRecord {
        var s = ServiceRecord(name: n, owner: owner, command: ["/bin/true"], folder: "/tmp")
        s.port = port
        return s
    }

    func testNamesAndTheirSessions() {
        XCTAssertNil(ServicePolicy.nameRefusal("agent-bridge"))
        XCTAssertNotNil(ServicePolicy.nameRefusal("Bridge"))
        XCTAssertNotNil(ServicePolicy.nameRefusal("a b"))
        XCTAssertEqual(svc("bridge").session, "svc-bridge")
    }

    func testHealth() {
        XCTAssertNil(ServicePolicy.healthRefusal("http:/healthz", port: 80))
        XCTAssertNotNil(ServicePolicy.healthRefusal("http:/", port: nil), "http needs a port")
        XCTAssertNotNil(ServicePolicy.healthRefusal("http:healthz", port: 80))
        XCTAssertNil(ServicePolicy.healthRefusal("tcp", port: 80))
        XCTAssertNotNil(ServicePolicy.healthRefusal("tcp", port: nil))
        XCTAssertNil(ServicePolicy.healthRefusal("command:test -f ok", port: nil), "a portless service may probe by command")
        XCTAssertNotNil(ServicePolicy.healthRefusal("ping", port: 80))
    }

    /// Two services on one port: refused at add, naming the first; a port another program holds: refused, naming it.
    func testPortClashesNameTheHolder() {
        let have = [svc("bridge", port: 8770, owner: "group")]
        XCTAssertEqual(ServicePolicy.portRefusal(8770, name: "town", services: have, holder: nil),
                       "port 8770 is the service bridge's (workspace group) — one port, one service")
        XCTAssertNil(ServicePolicy.portRefusal(8770, name: "bridge", services: have, holder: nil), "its own port")
        XCTAssertTrue(ServicePolicy.portRefusal(8771, name: "town", services: have, holder: "python3 (pid 812)")?.contains("taken on this Mac by python3 (pid 812)") == true)
        XCTAssertNil(ServicePolicy.portRefusal(8771, name: "town", services: have, holder: nil))
        XCTAssertNotNil(ServicePolicy.portRefusal(70000, name: "x", services: [], holder: nil))
        XCTAssertEqual(PortHolder.parseLsof("p812\ncpython3\nf5\n"), "python3 (pid 812)")
        XCTAssertNil(PortHolder.parseLsof(""))
    }

    func testAPortHeldHereIsSeen() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        listen(fd, 1)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        XCTAssertFalse(PortHolder.free(port))
        XCTAssertTrue(HealthProbe.tcp(port))
        XCTAssertNotNil(PortHolder.holder(port))
    }

    func testTheStateInAWord() {
        var s = svc("web", port: 1)
        let now = Date()
        XCTAssertEqual(ServicePolicy.state(s, running: true, keep: MacKeep(since: now), now: now), "running")
        XCTAssertEqual(ServicePolicy.state(s, running: false, keep: nil, now: now), "not-running")
        var k = MacKeep(since: now)
        k.nextAt = now.addingTimeInterval(5)
        XCTAssertEqual(ServicePolicy.state(s, running: false, keep: k, now: now), "restarting")
        k.nextAt = nil; k.stoppedAt = now
        XCTAssertEqual(ServicePolicy.state(s, running: false, keep: k, now: now), "stopped-restarting")
        s.stoppedByYou = now
        XCTAssertEqual(ServicePolicy.state(s, running: false, keep: nil, now: now), "stopped", "a person's stop")
        s.stoppedByYou = nil
        s.pausedUntil = now.addingTimeInterval(60)
        XCTAssertEqual(ServicePolicy.state(s, running: false, keep: nil, now: now), "paused")
        s.pausedUntil = nil
        s.launchd = "com.example.chat"
        XCTAssertEqual(ServicePolicy.state(s, running: false, keep: nil, now: now), "managed-elsewhere")
    }

    /// Three failed probes in a row restart it; a good one clears the count.
    func testThreeFailedProbesRestart() {
        var s = svc("web", port: 1)
        let t = Date()
        var restart = false
        for _ in 0..<2 { (s, restart) = ServicePolicy.probed(s, ok: false, now: t); XCTAssertFalse(restart) }
        (s, restart) = ServicePolicy.probed(s, ok: true, now: t)
        XCTAssertEqual(s.healthFailures, 0)
        for _ in 0..<2 { (s, restart) = ServicePolicy.probed(s, ok: false, now: t) }
        (s, restart) = ServicePolicy.probed(s, ok: false, now: t)
        XCTAssertTrue(restart)
        XCTAssertEqual(s.healthFailures, 0, "counted again from the restart")
    }

    func testADeployWindowsLength() {
        XCTAssertEqual(ServicePolicy.pauseSeconds("10m"), 600)
        XCTAssertEqual(ServicePolicy.pauseSeconds("90s"), 90)
        XCTAssertNil(ServicePolicy.pauseSeconds("2d"), "at most a day")
        XCTAssertNil(ServicePolicy.pauseSeconds("soon"))
    }

    /// A secret file: absolute, regular, yours, 0600, small, outside the service's folder — and its value never kept.
    func testASecretFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("svc-secret-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
        let inside = dir.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ok = dir.appendingPathComponent("token")
        FileManager.default.createFile(atPath: ok.path, contents: Data("t0k\n".utf8), attributes: [.posixPermissions: 0o600])
        XCTAssertNil(ServicePolicy.secretFileRefusal(ok.path, folder: inside.path))
        let open = dir.appendingPathComponent("open")
        FileManager.default.createFile(atPath: open.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o644])
        XCTAssertTrue(ServicePolicy.secretFileRefusal(open.path, folder: inside.path)?.contains("chmod go-rwx") == true)
        let inRepo = inside.appendingPathComponent("token")
        FileManager.default.createFile(atPath: inRepo.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o600])
        XCTAssertTrue(ServicePolicy.secretFileRefusal(inRepo.path, folder: inside.path)?.contains("inside the folder") == true)
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: ok)
        XCTAssertTrue(ServicePolicy.secretFileRefusal(link.path, folder: inside.path)?.contains("never a link") == true)
        XCTAssertNotNil(ServicePolicy.secretFileRefusal("token", folder: inside.path))
        XCTAssertEqual(ServicePolicy.envValue(Data("t0k\n".utf8)), "t0k")
        XCTAssertEqual(ServicePolicy.envValue(Data("t0k\r\n".utf8)), "t0k")
    }

    /// The store's file: 0600 in a 0700 folder; a row names variables, never a value.
    func testTheStoresFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("svc-store-\(UUID().uuidString.prefix(6))")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DozableStore(root: root)
        var f = ServiceFile()
        var s = svc("bridge", port: 8770, owner: "group")
        s.createdAt = Date(timeIntervalSince1970: 1_800_000_000)
        s.envFiles = [.init(variable: "BRIDGE_TOKEN", path: "/Users/ada/.secrets/bridge")]
        f.services["bridge"] = s
        try ServiceStore.write(store, f)
        XCTAssertEqual(ServiceStore.read(store), f)
        let mode = (try FileManager.default.attributesOfItem(atPath: ServiceStore.url(store).path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(mode & 0o777, 0o600)
        XCTAssertEqual(ServiceStore.forSession(store, "svc-bridge")?.name, "bridge")
        XCTAssertNil(ServiceStore.forSession(store, "bridge"))
        let line = ServicePolicy.line(ServiceRow(name: "bridge", owner: "group", state: "running", pid: 1, port: 8770, health: nil, healthState: "ok",
                                                 folder: "/x", isolation: "fenced", command: ["node"], environment: ["BRIDGE_TOKEN"], tailnet: nil,
                                                 launchd: nil, pausedUntil: nil, keep: nil, session: "svc-bridge"))
        XCTAssertEqual(line, "bridge  running  port 8770  health ok  Fenced  owner group")
    }
}
