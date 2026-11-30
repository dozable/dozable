import ArgumentParser
import Foundation
@testable import DozableKit
import XCTest
@testable import DozableCLI
@testable import DozableHost

/// 791r: `doz bot` became `doz agent` — the identity noun. `doz bot` is its alias for good (the same commands, exit codes
/// and --json); search's listing is also `doz agent available`; `doz agent show PROGRAM` points to the program's listing.
final class AgentCommandParsingTests: XCTestCase {
    override func setUp() { super.setUp(); AgentRecipes.publishEverythingForTests(true) }
    override func tearDown() { AgentRecipes.publishEverythingForTests(false); super.tearDown() }

    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("doz-agentcmd-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func parse(_ args: [String]) throws -> ParsableCommand { try DozableCommand.parseAsRoot(args) }

    func testAgentAndBotParseToTheSameCommands() throws {
        let a = try XCTUnwrap(try parse(["agent", "new", "mira", "--program", "claude-code", "--deliver", "inbox"]) as? BotNew)
        let b = try XCTUnwrap(try parse(["bot", "new", "mira", "--agent", "claude-code", "--deliver", "inbox"]) as? BotNew)
        XCTAssertEqual(a.name, b.name)
        XCTAssertEqual(a.agent, "claude-code")
        XCTAssertEqual(b.agent, "claude-code", "--agent stays the program's second name")
        XCTAssertEqual(a.deliver, b.deliver)
        let ad = try XCTUnwrap(try parse(["agent", "adopt", "otto", "--program", "codex", "--yes"]) as? BotAdopt)
        XCTAssertEqual(ad.agent, "codex")
        XCTAssertNotNil(try parse(["bot", "adopt", "otto", "--agent", "codex", "--yes"]) as? BotAdopt)

        let verbs: [(String, [String], ParsableCommand.Type)] = [
            ("ls", [], BotList.self), ("show", ["mira"], BotShow.self), ("set", ["mira", "--model", "m"], BotSet.self),
            ("retire", ["mira", "--yes"], BotRetire.self), ("token", ["mira"], BotTokenCommand.self),
            ("ceiling", ["mira"], BotCeiling.self), ("available", ["grok"], AgentAvailable.self),
        ]
        for (verb, rest, type) in verbs {
            for noun in ["agent", "bot"] {
                let c = try parse([noun, verb] + rest)
                XCTAssertTrue(Swift.type(of: c) == type, "\(noun) \(verb) → \(Swift.type(of: c))")
            }
        }
        XCTAssertTrue(try parse(["agent"]) is BotList, "ls is the default")
        XCTAssertTrue(try parse(["bot"]) is BotList)
        XCTAssertTrue(try parse(["agent", "ls", "--retired", "--json"]) is BotList)
    }

    func testWorkerFromAgentKeepsFromBot() throws {
        let a = try XCTUnwrap(try parse(["worker", "add", "demo", "--task", "t", "--from-agent", "otto"]) as? WorkerAdd)
        let b = try XCTUnwrap(try parse(["worker", "add", "demo", "--task", "t", "--from-bot", "otto"]) as? WorkerAdd)
        XCTAssertEqual(a.fromBot, "otto")
        XCTAssertEqual(b.fromBot, "otto")
    }

    func testAgentAvailableIsSearch() async throws {
        let a = try XCTUnwrap(try parse(["agent", "available", "opencode@1", "--details"]) as? AgentAvailable)
        let s = try XCTUnwrap(try parse(["search", "opencode@1", "--details"]) as? SearchCommand)
        XCTAssertEqual(a.o.resolvedTerms, s.resolvedTerms)
        XCTAssertEqual(a.o.details, s.o.details)
        XCTAssertThrowsError(try parse(["agent", "available", "--tag", "nonsense"]), "the same validation")

        func code(_ args: [String]) async -> Int32 {
            do {
                let c = try parse(args + ["--json", "--store", root.path])
                if let x = c as? SearchCommand { try await x.run(); return 0 }
                if let x = c as? AgentAvailable { try await x.run(); return 0 }
                return -2
            } catch let e as ExitCode { return e.rawValue } catch { return -1 }
        }
        for terms in [["grok"], ["cursor-cli"], ["grokk"], []] {
            let viaSearch = await code(["search"] + terms)
            let viaAgent = await code(["agent", "available"] + terms)
            XCTAssertEqual(viaSearch, viaAgent, "\(terms)")
            XCTAssertNotEqual(viaSearch, -1)
            XCTAssertNotEqual(viaSearch, -2)
        }
        let grokk = await code(["agent", "available", "grokk"])
        XCTAssertEqual(grokk, DozableExit.notFound)
    }

    /// `doz agent show claude-code` once showed the program; now, with no agent of that name, exit 2 and the hint.
    func testShowAProgramPointsToAvailable() async throws {
        let hint = try XCTUnwrap(agentShowProgramHint("claude-code"))
        XCTAssertTrue(hint.contains("no agent called claude-code"), hint)
        XCTAssertTrue(hint.hasSuffix("agent available claude-code --details"), hint)
        XCTAssertNil(agentShowProgramHint("mira"), "not a program: the plain not-found")

        var c = try XCTUnwrap(try parse(["agent", "show", "claude-code", "--store", root.path]) as? BotShow)
        do {
            try await c.run()
            XCTFail("no agent claude-code here")
        } catch let e as ExitCode {
            XCTAssertEqual(e.rawValue, DozableExit.notFound)
        }
        c = try XCTUnwrap(try parse(["bot", "show", "mira", "--store", root.path]) as? BotShow)
        do {
            try await c.run()
            XCTFail("no agent mira here")
        } catch let e as ExitCode {
            XCTAssertEqual(e.rawValue, DozableExit.notFound)
        }
    }

    func testHelpNamesAgentAndSearchAndTheAlias() {
        let top = DozableCommand.helpMessage()
        XCTAssertTrue(top.contains("  agent, bot "), "agent listed, bot as its alias")
        XCTAssertTrue(top.contains("  search "))
        let agent = DozableCommand.helpMessage(for: BotCommand.self)
        XCTAssertTrue(agent.contains("doz bot is the earlier name of doz agent; it keeps working."), agent)
        XCTAssertTrue(agent.contains("available"))
        XCTAssertFalse(top.contains("Agents / Bots"))
    }
}
