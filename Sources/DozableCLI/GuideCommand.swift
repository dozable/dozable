import ArgumentParser
import Foundation
import DozableKit
import DozableHost

// 617.11 (owner: "our companion guide"): `doz guide NAME` — the sandbox page's Guide tab in a terminal: what its agent or
// tool is, this sandbox's facts (version, key and model, network, folder), the first steps and the tips. Looking: it
// never starts a host.

struct GuideCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "guide",
        abstract: "How to use a sandbox's agent or tool: what it is, this sandbox's facts, the first steps (commands to run) and tips.")
    @OptionGroup var g: GlobalOptions
    @Argument(help: "The sandbox — or a program doz hold knows on this Mac (claude, codex, agy) when no sandbox has that name.") var name: String

    func run() async throws {
        let m = try await queryMessage(HostRequest(.inspect, name: name), g)
        // 853: no sandbox of that name, and a program on this Mac is called that: its guide (doz guide agy).
        if m.ok != true, let a = VendorAgents.adapter(holdName: name) {
            if g.json { Out.json(["program": a.id, "title": a.title, "hold": "doz hold " + a.holdNames[0], "guide": a.guide]); return }
            Out.stdout(a.guide)
            return
        }
        guard m.ok == true else { throw fail(m.error ?? HostError(.failed, "no reason"), g) }
        let d = try decode(m.result ?? .null, SandboxDetail.self, g)
        guard let guide = d.guide else {
            throw fail(HostError(.notFound, "\(name) has no guide — its image runs no agent or tool Dozable has a recipe for"), g)
        }
        if g.json { Out.json(guide); return }
        Out.stdout(guide.plainText())
    }
}
