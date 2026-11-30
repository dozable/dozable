import XCTest
@testable import DozableCLI
@testable import DozableHost

/// 790c: doctor's rows for kept agents — sleep, auto-login, FileVault, folder trust, the Remote Control login; never a
/// token in any line; nothing of the Mac looked at in a guarded run.
final class MacKeepDoctorTests: XCTestCase {
    func facts(sleep: Int? = 0, auto: String? = "you", fv: Bool? = false, untrusted: [String] = [], login: String? = "signed in as you@example.com",
               good: Bool? = true, rc: Bool = true) -> KeptAgentFacts {
        KeptAgentFacts(sleepMinutes: sleep, autoLoginUser: auto, autoLoginKnown: true, fileVaultOn: fv, untrustedFolders: untrusted,
                       claudeLogin: login, claudeLoginGood: good, remoteControl: rc)
    }

    func row(_ rows: [DoctorCheck], _ name: String) -> DoctorCheck? { rows.first { $0.check == name } }

    func testAMacThatBringsKeptAgentsBackIsAllOK() {
        let rows = Doctor.keptAgentChecks(facts())
        XCTAssertEqual(rows.map(\.check), ["sleep", "auto-login", "FileVault", "folder trust", "Remote Control login"])
        XCTAssertTrue(rows.allSatisfy { $0.status == .ok }, "\(rows)")
    }

    func testEachThingThatStopsThemComingBackWarnsWithWhatToDo() {
        XCTAssertEqual(row(Doctor.keptAgentChecks(facts(sleep: 10)), "sleep")?.status, .warn)
        let noAuto = row(Doctor.keptAgentChecks(facts(auto: nil)), "auto-login")
        XCTAssertEqual(noAuto?.status, .warn)
        XCTAssertTrue(noAuto?.detail.contains("Automatically log in") == true)
        XCTAssertEqual(row(Doctor.keptAgentChecks(facts(fv: true)), "FileVault")?.status, .warn, "FileVault on: a restart waits for your password")
        let trust = row(Doctor.keptAgentChecks(facts(untrusted: ["/tmp/x"])), "folder trust")
        XCTAssertEqual(trust?.status, .warn)
        XCTAssertTrue(trust?.detail.contains("never answers") == true)
        XCTAssertEqual(row(Doctor.keptAgentChecks(facts(login: "expired", good: false)), "Remote Control login")?.status, .warn)
        XCTAssertNil(row(Doctor.keptAgentChecks(facts(rc: false)), "Remote Control login"), "no Remote Control asked: no row")
    }

    /// F9: a kept Fenced agent that bypasses by its settings is named: Claude asks it to accept bypass at every start.
    func testAFencedAgentBypassedBySettingsIsNamed() {
        var f = facts()
        XCTAssertNil(row(Doctor.keptAgentChecks(f), "bypass question"))
        f.bypassQuestion = ["admin"]
        let r = row(Doctor.keptAgentChecks(f), "bypass question")
        XCTAssertEqual(r?.status, .warn)
        XCTAssertTrue(r?.detail.contains("answer in it, or with doz sessions answer @mac admin bypass") == true && r?.detail.contains("admin") == true, r?.detail ?? "")
    }

    func testNoTokenInAnyLineAndNothingLookedAtInATest() {
        for f in [facts(), facts(sleep: 3, auto: nil, fv: true, untrusted: ["/tmp/y"], login: "expired", good: false)] {
            for r in Doctor.keptAgentChecks(f) {
                for bad in ["sk-ant-", "token", "Bearer", "oauth"] { XCTAssertFalse(r.detail.lowercased().contains(bad.lowercased()), "\(r.detail)") }
            }
        }
        XCTAssertNil(Doctor.keptAgentFacts(records: MacSessionRecords(), accounts: [], environment: ["DOZ_TEST_GUARD": "1"]))
    }
}
