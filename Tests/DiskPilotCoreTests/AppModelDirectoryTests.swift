import Foundation
import Testing
import DiskPilotCore
@testable import DiskPilot

@Suite(.serialized)
@MainActor
struct AppModelDirectoryTests {
    @Test func providerIDsNeverConferOwnership() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let registry = ["a": "codex", "b": "codex", "c": "dsh", "d": "claude-code",
                        "e": "other", "f": "opencode2"]
        for (key, provider) in registry {
            let url = try fixture.write(".orca/bots/\(key)/bot.json")
            let fields = ["id": key, "name": "Bot \(key)", "agent": provider]
            try JSONEncoder().encode(fields).write(to: url)
        }
        try fixture.write(".orca/bots/a/.cache/item")
        try fixture.write(".orca/bots/c/.cache/item")
        let report = DiskPilotEngine(environment: fixture.environment).scan(persist: false)
        let bots = report.agents.filter(\.isBot)
        let data = Data("""
        {"ok":true,"result":{"agents":[{"id":"codex","name":"Codex"},
          {"id":"claude","name":"Claude"},{"id":"dsh","name":"DeepSeek Harness"},
          {"id":"opencode2","name":"OpenCode 2"},{"id":"gemini","name":"Gemini"}]}}
        """.utf8)
        let list = try #require(OrcaProviders(data: data))
        #expect(list.entries.count == 5)
        #expect(bots.count == registry.count)
        #expect(bots.compactMap { list.provider(for: $0)?.id }.filter { $0 == "codex" }.count == 2)
        let a = try #require(report.agent("orca-bot:a"))
        let b = try #require(report.agent("orca-bot:b"))
        #expect(a.sources.first?.ownerID == a.id && a.cacheFiles == 1)
        #expect(b.sources.isEmpty && b.actionDisabledReason != nil)
        #expect(report.agent("orca-bot:c")?.underlyingTool == "DeepSeek Harness")
        let alias = try #require(report.agent("orca-bot:d"))
        #expect(alias.providerID == "claude-code" && list.provider(for: alias)?.id == "claude")
        let unknown = try #require(report.agent("orca-bot:e"))
        #expect(unknown.providerID == "other" && list.provider(for: unknown) == nil)
        let versioned = try #require(report.agent("orca-bot:f"))
        #expect(list.provider(for: versioned)?.name == "OpenCode 2")
        #expect(report.agent("gemini") == nil && report.agent("codex") == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.environment.stateDirectory.path))
    }

    @Test func malformedOrAmbiguousProvidersStayUnknown() {
        for json in [
            #"{"ok":false,"result":{"agents":[]}}"#,
            #"{"ok":true,"result":{"agents":[{"id":"one","name":"A"},{"id":"ONE","name":"B"}]}}"#,
            #"{"ok":true,"result":{"agents":[{"id":"../path","name":"A"}]}}"#,
            #"{"ok":true,"result":{"agents":[{"id":"a","name":"A\nB"}]}}"#
        ] {
            #expect(OrcaProviders(data: Data(json.utf8)) == nil)
        }
        #expect(OrcaProviders(data: Data(repeating: 32, count: OrcaProviders.byteLimit + 1)) == nil)
    }

    @Test func historyGroupsOnlyMatchingReasonsWithoutDroppingEntries() {
        func skipped(_ id: String, _ why: String) -> SourceCleanOutcome {
            SourceCleanOutcome(id: id, ownerID: "codex", name: "cache", displayPath: id, kind: .cache,
                               outcome: .skipped, reason: why, attributionBasis: "fixture")
        }
        let groups = ResultBreakdown.groups([skipped("a", "busy"), skipped("b", "new"), skipped("c", "busy")])
        #expect(groups.map(\.reason) == ["busy", "new"])
        #expect(groups.flatMap { $0.items.map(\.id) } == ["a", "c", "b"])
    }
}
