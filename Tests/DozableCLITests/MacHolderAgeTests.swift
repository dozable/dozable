import Darwin
import Foundation
@testable import DozableKit
import XCTest
@testable import DozableHost

/// 942: a session on this Mac whose holder is older than the running doz — the decision, the version a holder's path names,
/// the words, and where a row carries it.
final class MacHolderAgeTests: XCTestCase {
    let build = MacHolderBuild(version: "0.60.92", sha256: "aaaa")

    /// Every row of the plan's table.
    func testTheDecisionTable() {
        func j(_ v: String?, _ sha: String?, _ b: MacHolderBuild? = nil) -> MacHolderRow? {
            MacHolderAge.judge(recordVersion: v, recordSHA: sha, build: b ?? build)
        }
        // No holder beside doz: nothing judged, whatever the record says.
        XCTAssertNil(j("0.60.1", "bbbb", MacHolderBuild(version: "0.60.92", sha256: nil)))
        XCTAssertNil(j(nil, nil, MacHolderBuild(version: "0.60.92", sha256: nil)))
        // Older: behind, with its version — the sha does not matter.
        XCTAssertEqual(j("0.60.87", "aaaa"), MacHolderRow(version: "0.60.87", current: "0.60.92", behind: true))
        XCTAssertEqual(j("0.60.87", "bbbb"), MacHolderRow(version: "0.60.87", current: "0.60.92", behind: true))
        XCTAssertEqual(j("0.60.87", nil), MacHolderRow(version: "0.60.87", current: "0.60.92", behind: true))
        XCTAssertEqual(j("0.60.92-rc.1", "aaaa")?.behind, true, "a pre-release sorts before its release")
        // Equal: the sha decides — another build of the same version, or current.
        XCTAssertEqual(j("0.60.92", "bbbb"), MacHolderRow(version: "0.60.92", current: "0.60.92", behind: true, sameVersion: true))
        XCTAssertEqual(j("0.60.92", "aaaa"), MacHolderRow(version: "0.60.92", current: "0.60.92", behind: false))
        XCTAssertEqual(j("0.60.92", nil), MacHolderRow(version: "0.60.92", current: "0.60.92", behind: false))
        // Newer: never behind (an older daemon answers).
        XCTAssertEqual(j("0.60.93", "bbbb"), MacHolderRow(version: "0.60.93", current: "0.60.92", behind: false, newer: true))
        // No version (a record before it was recorded) or one that is not a version: the sha alone.
        XCTAssertNil(j(nil, nil))
        XCTAssertNil(j("not-a-version", nil))
        XCTAssertEqual(j(nil, "bbbb"), MacHolderRow(version: nil, current: "0.60.92", behind: true))
        XCTAssertEqual(j("junk", "bbbb"), MacHolderRow(version: nil, current: "0.60.92", behind: true))
        XCTAssertEqual(j(nil, "aaaa"), MacHolderRow(version: nil, current: "0.60.92", behind: false))
        // A daemon whose own version is not one (a plain swift build reports a fixed one; any string): the sha decides.
        XCTAssertEqual(j("0.60.87", "aaaa", MacHolderBuild(version: "dev", sha256: "aaaa"))?.behind, false)
        XCTAssertEqual(j("0.60.87", "bbbb", MacHolderBuild(version: "dev", sha256: "aaaa"))?.behind, true)
    }

    func testTheJSONCarriesOnlyWhatIsTrue() throws {
        let behind = try JSONEncoder().encode(MacHolderRow(version: "0.60.92", current: "0.60.93", behind: true))
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: behind) as? [String: Any])
        XCTAssertEqual(Set(o.keys), ["version", "current", "behind"])
        XCTAssertEqual(o["behind"] as? Bool, true)
        let current = try JSONEncoder().encode(MacHolderRow(version: nil, current: "0.60.93", behind: false))
        let c = try XCTUnwrap(JSONSerialization.jsonObject(with: current) as? [String: Any])
        XCTAssertEqual(Set(c.keys), ["current", "behind"])
        // An older client's row (no holder) decodes; a newer row decodes in this one.
        XCTAssertNil(try HostWire.decoder.decode(SessionRow.self, from: Data(#"{"name":"s","clients":0,"command":"sh","ended":false}"#.utf8)).holder)
    }

    /// The version a holder's own path names: a Homebrew keg's alone (the path stays readable after Homebrew deleted it).
    func testTheVersionFromAHoldersPath() {
        XCTAssertEqual(MacHolderAge.versionFromHolderPath("/opt/homebrew/Cellar/doz/0.60.87/libexec/doz/deckhold-mac"), "0.60.87")
        XCTAssertEqual(MacHolderAge.versionFromHolderPath("/opt/homebrew/Cellar/doz-canary/0.60.91/libexec/doz/deckhold-mac"), "0.60.91")
        XCTAssertEqual(MacHolderAge.versionFromHolderPath("/usr/local/Cellar/doz-beta/1.2.3-rc.1/libexec/doz/deckhold-mac"), "1.2.3-rc.1")
        XCTAssertNil(MacHolderAge.versionFromHolderPath("/opt/homebrew/Cellar/other/0.60.87/libexec/doz/deckhold-mac"), "another formula")
        XCTAssertNil(MacHolderAge.versionFromHolderPath("/opt/homebrew/Cellar/doz/HEAD-abc/libexec/doz/deckhold-mac"), "not a version")
        XCTAssertNil(MacHolderAge.versionFromHolderPath("/opt/homebrew/Cellar/doz/0.60.87/libexec/doz/doz"), "not the holder")
        XCTAssertNil(MacHolderAge.versionFromHolderPath("/opt/homebrew/opt/doz/libexec/doz/deckhold-mac"), "the opt link names no version")
        XCTAssertNil(MacHolderAge.versionFromHolderPath("/somewhere/libexec/doz/deckhold-mac"))
        XCTAssertNil(MacHolderAge.versionFromHolderPath("Cellar/doz/0.60.87/libexec/doz/deckhold-mac"), "not absolute")
    }

    func testTheWords() {
        let older = MacHolderRow(version: "0.60.87", current: "0.60.92", behind: true)
        let unknown = MacHolderRow(version: nil, current: "0.60.92", behind: true)
        let same = MacHolderRow(version: "0.60.92", current: "0.60.92", behind: true, sameVersion: true)
        let newer = MacHolderRow(version: "0.60.93", current: "0.60.92", behind: false, newer: true)
        let current = MacHolderRow(version: "0.60.92", current: "0.60.92", behind: false)
        XCTAssertEqual(MacHolderAge.stateWords(older), "on an older doz (0.60.87)")
        XCTAssertEqual(MacHolderAge.stateWords(unknown), "on an older doz")
        XCTAssertEqual(MacHolderAge.stateWords(same), "on another build of 0.60.92")
        XCTAssertEqual(MacHolderAge.stateWords(newer), "on a newer doz (0.60.93)")
        XCTAssertNil(MacHolderAge.stateWords(current))
        XCTAssertNil(MacHolderAge.stateWords(nil))
        XCTAssertEqual(MacHolderAge.footer(behind: 2, current: "0.60.92", command: "doz"),
                       "2 sessions run an older doz than 0.60.92 — doz sessions restart @mac --outdated restarts them (each continues its conversation); one: doz sessions restart @mac NAME")
        XCTAssertEqual(MacHolderAge.footer(behind: 1, current: "0.60.92", command: "doz-dev")?.hasPrefix("1 session runs an older doz than 0.60.92 — doz-dev sessions restart @mac --outdated"), true)
        XCTAssertNil(MacHolderAge.footer(behind: 0, current: "0.60.92"))
        XCTAssertEqual(MacHolderAge.attachNote(session: "s", older, command: "doz"),
                       "s runs doz 0.60.87 — Ctrl-] r (or doz sessions restart @mac s) restarts it on 0.60.92")
        XCTAssertNil(MacHolderAge.attachNote(session: "s", current))
        XCTAssertNil(MacHolderAge.attachNote(session: "s", newer))
        XCTAssertEqual(MacHolderAge.runsWords(unknown), "an older doz")
        XCTAssertEqual(MacHolderAge.runsWords(same), "another build of doz 0.60.92")
    }

    /// The build is read again only when the holder's file changed.
    func testTheBuildCacheHashesAgainOnlyWhenTheFileChanges() throws {
        let dir = URL(fileURLWithPath: "/tmp/dzha-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("deckhold-mac")
        try Data("one".utf8).write(to: f)
        let c = MacHolderBuildCache(version: "0.60.92", locate: { f })
        let a = c.current()
        XCTAssertEqual(a.version, "0.60.92")
        XCTAssertEqual(a.sha256, MacSessions.sha256(f))
        XCTAssertEqual(c.current(), a)
        try Data("two!".utf8).write(to: f)
        XCTAssertNotEqual(c.current().sha256, a.sha256, "a new file: a new sha")
        XCTAssertNil(MacHolderBuildCache(version: "0.60.92", locate: { nil }).current().sha256, "no holder: nothing to judge against")
    }

    /// The 0.50 store's record (its holderVersion filled by that build) still decodes, with its version.
    func testTheOlderStoresRecordDecodes() throws {
        let d = try Data(contentsOf: Pins.packageRoot.appendingPathComponent("Tests/Fixtures/store-0.50/mac-sessions.json"))
        let r = try HostWire.decoder.decode(MacSessionRecords.self, from: d)
        XCTAssertEqual(r.sessions.values.first?.holderVersion, "0.50.9")
    }

    /// A row carries `holder` only while its program runs (never ended, never gone); with no build, never.
    func testOnlyLiveRowsCarryIt() async throws {
        let root = URL(fileURLWithPath: "/tmp/dzhr-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("dh").path
        try MacPlace.ensureFolder(dir)
        let path = dir + "/live.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { r in r.copyBytes(from: Array(path.utf8)); r[path.utf8.count] = 0 }
        _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        Darwin.listen(fd, 4)
        defer { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
        let frame = DeckholdFrame.info("live\tpid=4242\tsize=80x24\tclients=0\tscreen=primary\thistory=0\tbytes=1\tsh").encoded
        Thread.detachNewThread {
            while true {
                let c = Darwin.accept(fd, nil, nil)
                if c < 0 { return }
                var b = [UInt8](repeating: 0, count: 64)
                _ = Darwin.read(c, &b, b.count)
                frame.withUnsafeBytes { _ = Darwin.write(c, $0.baseAddress, $0.count) }
                Darwin.close(c)
            }
        }
        try "0\n".write(toFile: dir + "/ended.exit", atomically: true, encoding: .utf8)
        let store = DozableStore(root: root.appendingPathComponent("store"))
        let build = MacHolderBuild(version: "0.60.93", sha256: "aaaa")
        let m = MacSessions(store: store, readOnly: false, environment: ["HOME": "/tmp"], directory: dir, holderBuild: { build })
        for s in ["live", "ended", "gone"] {
            await m.record(s, MacSessionRecord(argv: ["sh"], workdir: "/tmp", openedAt: Date(), holderVersion: "0.60.92", holderSHA256: "aaaa"))
        }
        let rows = Dictionary(uniqueKeysWithValues: await m.rows().map { ($0.name, $0) })
        XCTAssertEqual(rows["live"]?.holder, MacHolderRow(version: "0.60.92", current: "0.60.93", behind: true))
        XCTAssertNil(rows["ended"]?.holder, "an ended session has no program to bring up to date")
        XCTAssertNil(rows["gone"]?.holder)
        let watch = await m.rows(detail: false).first { $0.name == "live" }
        XCTAssertEqual(watch.map(SessionWatchRow.init)?.holder?.behind, true, "the watch carries it too")
        let none = MacSessions(store: store, readOnly: true, directory: dir)
        let plain = await none.rows().first { $0.name == "live" }
        XCTAssertNil(plain?.holder, "no build: not judged")
    }
}
