import Darwin
@testable import DozableChat
import Foundation
import XCTest
@testable import DozableCLI
@testable import DozableHost

/// 934: a ping reads chat's state from the supervisor's snapshot, which never waits on its queue — a look, a reload or a
/// server's start holds the queue for seconds, and a ping waited behind it. The supervisor runs against the FAKE process
/// table; its settings are read through a gate the test holds shut.
final class ChatStatusSnapshotTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        root = "/tmp/dzc-sn-\(getpid())-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: root) }

    func testTheSnapshotAnswersWhileTheQueueIsHeld() async throws {
        let box = SettingsBox()
        box.set(true)
        let held = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let blocking = SnapshotHold()
        let sup = ChatSupervisor(paths: ChatPaths(folder: root + "/chat"), executable: "/usr/bin/false", release: "0.0.0",
                                 processes: FakeChatProcesses(), environment: [:],
                                 readSettings: { if blocking.value { entered.signal(); held.wait() }; return box.get() })
        _ = try await sup.sync(human: "ada", retry: true, waitReady: false, blocked: false)
        let before = sup.statusSnapshot()
        XCTAssertTrue(before.enabled, "the last call's state")

        // A look that cannot finish (its settings read is held): the queue is busy.
        blocking.value = true
        let look = Task { _ = try? await sup.sync(human: nil, retry: false, waitReady: false, blocked: false) }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success, "the look holds the queue")
        let t0 = DispatchTime.now()
        let snap = sup.statusSnapshot()
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1e6
        XCTAssertLessThan(ms, 50, "answered at once, the queue held")
        XCTAssertEqual(snap, before)
        blocking.value = false
        held.signal()
        await look.value
        _ = await sup.status()
        XCTAssertEqual(sup.statusSnapshot().enabled, true)
    }
}

final class SnapshotHold: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.withLock { v } }
        set { lock.withLock { v = newValue } }
    }
}
