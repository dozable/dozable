import Foundation
import XCTest
@testable import DozableHost

/// 934: a ping's answer is gathered once for every ping that asks meanwhile, its parts at the same time, each with a
/// budget — a slow part never holds the answer up (it keeps its last value and is named in `late`). Before, every part ran
/// in turn on the daemon's actor and 15 pings took 15 times one.
final class PingStatusTests: XCTestCase {
    var base: HostStatus {
        HostStatus(version: "test", protocolVersion: HostProtocol.version, pid: 1, startedAt: Date(), store: "/s", idleTimeoutMinutes: 0,
                   liveSandboxes: [], connections: 0)
    }

    static func part(_ name: String, ms: Int, _ f: @escaping @Sendable (inout HostStatus) -> Void) -> PingStatus.Part {
        .init(name) { _ in try? await Task.sleep(for: .milliseconds(ms)); return f }
    }

    func status(_ a: PingStatus.Answer) -> HostStatus {
        var st = base
        for f in a.apply { f(&st) }
        st.late = a.late.isEmpty ? nil : a.late
        return st
    }

    func testThePartsRunAtTheSameTime() async {
        let p = PingStatus(budget: 2)
        let t0 = Date()
        let a = await p.gather {
            [Self.part("a", ms: 200) { $0.liveSandboxes = ["x"] }, Self.part("b", ms: 200) { $0.preparations = ["y"] },
             Self.part("c", ms: 200) { $0.fencedSessions = ["z"] }]
        }
        let took = Date().timeIntervalSince(t0)
        XCTAssertLessThan(took, 0.5, "three 200 ms parts together, not one after another (\(took) s)")
        let st = status(a)
        XCTAssertEqual(st.liveSandboxes, ["x"])
        XCTAssertEqual(st.preparations, ["y"])
        XCTAssertEqual(st.fencedSessions, ["z"])
        XCTAssertNil(st.late)
        XCTAssertEqual(Set(a.timings.keys), ["a", "b", "c"], "every part timed")
    }

    func testASlowPartLeavesTheAnswerOnTimeAndKeepsItsLastValue() async throws {
        let p = PingStatus(budget: 0.1)
        let calls = PartCalls()
        let parts: @Sendable () -> [PingStatus.Part] = {
            [Self.part("fast", ms: 0) { $0.preparations = [] },
             .init("chat") { _ in
                let n = calls.next()
                try? await Task.sleep(for: .milliseconds(400))
                return { $0.liveSandboxes = ["seen \(n)"] }
             }]
        }
        var t0 = Date()
        var st = status(await p.gather(parts))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.3, "answered on time")
        XCTAssertEqual(st.late, ["chat"])
        XCTAssertEqual(st.liveSandboxes, [], "no value seen yet: nothing filled in")
        XCTAssertEqual(st.preparations, [])
        // Asked again while that run goes on: the same run is waited on, never a second beside it.
        st = status(await p.gather(parts))
        XCTAssertEqual(st.late, ["chat"])
        XCTAssertEqual(calls.value, 1, "the late part was not started again")
        try await Task.sleep(for: .milliseconds(500))
        // It finished in the background: its value is the last seen, and the next run starts.
        t0 = Date()
        st = status(await p.gather(parts))
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.3)
        XCTAssertEqual(st.late, ["chat"])
        XCTAssertEqual(st.liveSandboxes, ["seen 1"], "shown as last seen")
        XCTAssertEqual(calls.value, 2)
    }

    func testFifteenPingsAtOnceMakeOneGather() async {
        let p = PingStatus(budget: 2)
        let parts: @Sendable () -> [PingStatus.Part] = { [Self.part("a", ms: 200) { $0.liveSandboxes = ["x"] }] }
        let t0 = Date()
        let answers = await withTaskGroup(of: PingStatus.Answer.self) { g in
            for _ in 0..<15 { g.addTask { await p.gather(parts) } }
            return await g.reduce(into: []) { $0.append($1) }
        }
        let took = Date().timeIntervalSince(t0)
        XCTAssertEqual(answers.count, 15)
        let gathers = await p.gathers
        XCTAssertEqual(gathers, 1, "one gather for all fifteen")
        XCTAssertLessThan(took, 0.6, "fifteen take about as long as one (\(took) s)")
        XCTAssertTrue(answers.allSatisfy { status($0).liveSandboxes == ["x"] })
    }
}

private final class PartCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
    var value: Int { lock.withLock { n } }
}
