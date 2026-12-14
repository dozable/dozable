import Darwin
import Foundation
@testable import DozableCLI
@testable import DozableKit
import XCTest
@testable import DozableHost

/// `sessions.json` is decoded once per version of the file (`MacSessionRecordsCache`): the cache answers what a fresh
/// decode would, this process's writes are seen at once, and another process's change (another inode, size or mtime) is
/// read again.
final class MacSessionRecordsCacheTests: XCTestCase {
    private var root: URL!
    private var mac: MacSessions!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/dzrc-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        mac = MacSessions(store: DozableStore(root: root), readOnly: false, environment: ["DOZ_TEST_GUARD": "1"],
                          directory: root.appendingPathComponent("s").path)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func rec(_ argv: String, at: Date = Date()) -> MacSessionRecord {
        MacSessionRecord(argv: [argv], workdir: "/tmp", openedAt: at)
    }

    private func fresh() throws -> MacSessionRecords {
        try HostWire.decoder.decode(MacSessionRecords.self, from: Data(contentsOf: mac.recordsURL))
    }

    func testTheCacheAnswersWhatAFreshDecodeDoes() async throws {
        XCTAssertEqual(mac.records(), MacSessionRecords(), "no file: none")
        // A date with more than milliseconds: the writer's value is NOT what the file holds — the cache holds the file's.
        await mac.record("a", rec("sh", at: Date(timeIntervalSince1970: 1_797_207_810.123456)))
        XCTAssertEqual(mac.records(), try fresh())
        XCTAssertEqual(mac.records().sessions["a"]?.openedAt, try fresh().sessions["a"]?.openedAt)
    }

    func testUnchangedIsDecodedOnce() async throws {
        await mac.record("a", rec("sh"))
        let before = MacSessionRecordsCache.shared.decodeCount
        for _ in 0..<50 { _ = mac.records(); _ = MacSessions.keptCount(store: mac.store) }
        XCTAssertEqual(MacSessionRecordsCache.shared.decodeCount, before, "no decode while the file is unchanged")
    }

    func testAWriteIsSeenAtOnce() async throws {
        await mac.record("a", rec("one"))
        XCTAssertEqual(mac.records().sessions["a"]?.argv, ["one"])
        await mac.record("a", rec("two"))
        XCTAssertEqual(mac.records().sessions["a"]?.argv, ["two"])
        await mac.updateRecord("a") { $0.pid = 42 }
        XCTAssertEqual(mac.records().sessions["a"]?.pid, 42)
        await mac.record("a", nil)
        XCTAssertNil(mac.records().sessions["a"])
        XCTAssertEqual(mac.records(), try fresh())
    }

    func testAnOutsideChangeIsReadAgain() async throws {
        await mac.record("a", rec("sh"))
        _ = mac.records()
        // Another process: an atomic replace (a new inode).
        var other = MacSessionRecords()
        other.sessions["b"] = rec("other")
        try HostWire.encoder.encode(other).write(to: mac.recordsURL, options: .atomic)
        XCTAssertEqual(Set(mac.records().sessions.keys), ["b"])
        // In place, the same size, only the mtime moved.
        var same = other
        same.sessions["b"]?.argv = ["OTHER"]
        let data = try HostWire.encoder.encode(same)
        XCTAssertEqual(data.count, try HostWire.encoder.encode(other).count)
        let fd = open(mac.recordsURL.path, O_WRONLY | O_TRUNC)
        XCTAssertGreaterThanOrEqual(fd, 0)
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        var times = [timespec(tv_sec: 1_000_000, tv_nsec: 0), timespec(tv_sec: 1_000_000, tv_nsec: 0)]
        futimens(fd, &times)
        close(fd)
        XCTAssertEqual(mac.records().sessions["b"]?.argv, ["OTHER"])
        // Removed: none.
        try FileManager.default.removeItem(at: mac.recordsURL)
        XCTAssertEqual(mac.records(), MacSessionRecords())
        XCTAssertEqual(MacSessions.keptCount(store: mac.store), 0)
    }

    func testKeptCountReadsThroughTheCache() async throws {
        var r = rec("sh")
        r.keep = MacKeep(since: Date()).startedNow()
        await mac.record("k", r)
        XCTAssertEqual(MacSessions.keptCount(store: mac.store), MacSessions.keptCount(try fresh()))
    }

    /// Readers on many threads while one writes: every read is a whole version, and the last read is the last write.
    func testConcurrentReadersAndAWriter() async throws {
        await mac.record("a", rec("v0"))
        let m = mac!
        let reading = Task.detached {
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                for _ in 0..<200 {
                    let argv = m.records().sessions["a"]?.argv.first ?? ""
                    XCTAssertTrue(argv.hasPrefix("v"), "a whole version: \(argv)")
                }
            }
        }
        for i in 1...40 { await mac.record("a", rec("v\(i)")) }
        await reading.value
        XCTAssertEqual(mac.records().sessions["a"]?.argv, ["v40"])
    }
}

/// 885: `sessions` with `session` set answers that one session's row alone (the frame's folder poll), and the attach
/// client asks that way; with no `session`, every row as before.
final class MacSessionsOneRowTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: "/tmp/dzor-\(getpid())-\(UInt32.random(in: 0...UInt32.max))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func recorded(_ names: [String]) async -> MacSessions {
        let mac = MacSessions(store: DozableStore(root: root), readOnly: false, environment: ["DOZ_TEST_GUARD": "1"],
                              directory: root.appendingPathComponent("s").path)
        for n in names { await mac.record(n, MacSessionRecord(argv: ["sh"], workdir: "/tmp", openedAt: Date())) }
        return mac
    }

    func testRowsOnly() async throws {
        let mac = await recorded(["a", "b", "c"])
        let all = await mac.rows()
        XCTAssertEqual(all.map(\.name), ["a", "b", "c"])
        let one = await mac.rows(only: "b")
        XCTAssertEqual(one.map(\.name), ["b"])
        XCTAssertEqual(one.first, all.first { $0.name == "b" }, "the same row the whole list has")
        let none = await mac.rows(only: "zz")
        XCTAssertEqual(none, [])
    }

    func testTheDaemonsSessionsFilter() async throws {
        _ = await recorded(["a", "b"])
        let core = HostCore(store: DozableStore(root: root), readOnly: true, version: "test")
        await core.load()
        var r = HostRequest(.sessions, name: MacPlace.name)
        let m1 = await core.handle(r)
        let all = try XCTUnwrap(m1.result).decode([SessionRow].self)
        XCTAssertEqual(all.map(\.name), ["a", "b"])
        r.session = "a"
        let m2 = await core.handle(r)
        let one = try XCTUnwrap(m2.result).decode([SessionRow].self)
        XCTAssertEqual(one.map(\.name), ["a"])
    }

    func testTheAttachClientAsksForItsOwnRow() throws {
        let r = oneSessionRequest("@mac", "s1")
        XCTAssertEqual(r.op, .sessions)
        XCTAssertEqual(r.name, "@mac")
        XCTAssertEqual(r.session, "s1")
        // On the wire as an optional field an older daemon ignores (it decodes HostRequest field by field).
        let json = String(decoding: try HostWire.encoder.encode(r), as: UTF8.self)
        XCTAssertTrue(json.contains(#""session":"s1""#))
    }
}
