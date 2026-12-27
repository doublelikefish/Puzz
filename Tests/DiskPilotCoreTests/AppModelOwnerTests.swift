import DiskPilotCore
import Foundation
import Testing
@testable import DiskPilot

@MainActor
@Suite(.serialized)
struct AppModelOwnerTests {
    @Test func scopeUsesRegisteredRolesNotProductNames() throws {
        let fx = try AppModelFixture()
        defer { try? fx.dispose() }
        try fx.write(".grok/marketplace-cache/blob")
        try fx.write("Library/Application Support/Grok Bot/Cache/blob")
        try fx.write("Library/Application Support/openmausbot/Cache/blob")
        try fx.write("Library/Application Support/Claude/Cache/blob")
        for id in ["first", "second", "empty"] {
            let target = try fx.write(".orca/bots/\(id)/bot.json")
            try JSONEncoder().encode(["id": id, "name": "Codex", "agent": "grok"]).write(to: target)
            if id != "empty" { try fx.write(".orca/bots/\(id)/.cache/blob") }
        }
        let report = DiskPilotEngine(environment: fx.environment).scan(persist: false)
        let providers = OwnerSection.provider.owners(in: report.agents)
        let bots = OwnerSection.bot.owners(in: report.agents)
        let apps = OwnerSection.application.owners(in: report.agents)
        #expect(providers.map(\.id) == ["grok"])
        #expect(bots.count == 3 && bots.allSatisfy(\.isBot))
        #expect(bots.contains { $0.sources.isEmpty })
        #expect(Set(apps.map(\.id)) == ["orca", "grok-bot", "openmausbot", "claude-desktop"])
        #expect((providers + bots + apps).count == report.agents.count)

        let provider = try #require(providers.first?.sources.first)
        let first = try #require(report.agent("orca-bot:first")?.sources.first)
        let second = try #require(report.agent("orca-bot:second")?.sources.first)
        var prefs = PilotPreferences()
        prefs.excludedAgents = ["grok"]
        #expect(!prefs.includes(provider, for: .general))
        #expect(prefs.includes(first, for: .general) && prefs.includes(second, for: .general))
        prefs.excludedAgents = ["orca-bot:first"]
        #expect(!prefs.includes(first, for: .general))
        #expect(prefs.includes(second, for: .general) && prefs.includes(provider, for: .general))
        #expect(prefs.includes(first, for: .agent("orca-bot:first")))
    }

    @Test func historyUsesTheRecordedOwnerAndKeepsEveryItem() throws {
        func cache(_ id: String, _ owner: String, _ bytes: Int64) -> SourceCleanOutcome {
            let key = String(owner.dropFirst("orca-bot:".count))
            return SourceCleanOutcome(id: id, ownerID: owner, name: "Cache", displayPath: "~/fixture/\(id)",
                                      kind: .cache, outcome: .cleaned, bytesRemoved: bytes, filesRemoved: 2,
                                      attributionBasis: "Orca (~/.orca/bots/\(key)/bot.json：name=Same label, agent=codex)")
        }
        let items = [cache("a", "grok-bot", 561), cache("b", "orca-bot:x", 180_000),
                     cache("c", "grok-bot", 561), cache("d", "orca-bot:y", 180_000)]
        let rows = OwnerResult.summarize(items)
        #expect(rows.map(\.id) == ["orca-bot:x", "orca-bot:y", "grok-bot"])
        #expect(rows.map(\.name) == ["Same label", "Same label", "Grok Bot"])
        #expect(rows.map(\.section) == [.bot, .bot, .application])
        #expect(rows.last?.bytes == 1122 && rows.last?.files == 4)
        #expect(rows.flatMap(\.sources).map(\.id).sorted() == items.map(\.id).sorted())
        var legacy = items[1]
        legacy.attributionBasis = "Unknown format"
        #expect(OwnerResult.summarize([legacy]).first?.name == "x")
    }

    @Test func appLabelsRetainUnknownSourceNames() {
        #expect(SourcePresentation.title(id: "orca.app.cache", original: "Cache") == tr("网页内容"))
        #expect(SourcePresentation.title(id: "orca.app.code-cache", original: "Code Cache") == tr("脚本代码"))
        #expect(SourcePresentation.title(id: "orca.app.future", original: "Unmapped") == "Unmapped")
    }
}
