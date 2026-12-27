import DiskPilotCore
import Foundation
import Testing

@MainActor
@Suite(.serialized)
struct AppModelSelectionTests {
    @Test func settingsNarrowTheActualRunAndReload() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let cache = try fixture.write(".codex/cache/a.bin")
        let temp = try fixture.write(".codex/.tmp/b.bin")
        let other = try fixture.write(".claude/cache/c.bin")
        let desktop = try fixture.write("Library/Caches/com.openai.codex/d.bin")
        let tool = try fixture.write("Library/Application Support/Codex/CachedExtensionVSIXs/tool.vsix")
        let suite = "DiskPilot.fixture." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let model = AppModel(environment: fixture.environment, defaults: store)
        await model.scan()
        #expect(model.estimate.segments.map(\.group) == [.apps, .development, .agents])
        let full = model.estimate.total
        model.preferences.includeTemporary = false
        model.preferences.excludedGroups = [.apps, .development]
        model.preferences.excludedAgents = ["claude-code"]
        model.preferences.reading = .estimate
        let accepted = model.estimate.total
        #expect(accepted > 0 && accepted < full)
        #expect(AppModel(environment: fixture.environment, defaults: store).preferences == model.preferences)
        let attempt = await model.runGeneralClean()
        let result = try #require(attempt)
        #expect(result.filesRemoved == 1)
        #expect(result.bytesRemoved == accepted)
        #expect(model.receipt?.strip.removed == accepted)
        #expect(model.receipt?.strip.total == accepted)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
        for item in [temp, other, desktop, tool] { #expect(FileManager.default.fileExists(atPath: item.path)) }
        model.dismissReceipt()
        #expect(model.receipt == nil)
        #expect(model.generalCleanDisabledReason != nil)
        let single = await model.cleanAgent("claude-code")
        #expect(single?.filesRemoved == 1)
        #expect(!FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: temp.path))
    }

    @Test func generalPlanRefreshesOnceAndRejectsDisappearedAgent() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        var now = Date()
        fixture.environment.now = { now }
        try fixture.write(".codex/cache/old.bin")
        let other = try fixture.write(".claude/cache/other.bin")
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        try FileManager.default.moveItem(at: fixture.home.appendingPathComponent(".codex"),
                                         to: fixture.home.appendingPathComponent("missing"))
        now.addTimeInterval(91)
        let skipped = await model.cleanAgent("codex")
        #expect(skipped == nil && model.scanError != nil)
        #expect(model.history.isEmpty && model.lastResult == nil)
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(fixture.store.loadScanRecords().count == 2)
        now.addTimeInterval(91)
        let added = try fixture.write(".claude/cache/new.bin")
        let changed = await model.runGeneralClean()
        #expect(changed?.filesRemoved == 0 && model.history.isEmpty)
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: added.path))
        model.dismissReceipt()
        let general = await model.runGeneralClean()
        #expect(general?.filesRemoved == 2)
        #expect(fixture.store.loadScanRecords().count == 5)
        #expect(model.history.count == 1)
    }

    @Test func incompleteScopeDoesNotExecute() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let cache = try fixture.write(".codex/cache/a.bin")
        fixture.environment.inventoryLimits = InventoryLimits(entriesPerSource: 0)
        let model = AppModel(environment: fixture.environment)
        let a = await model.runGeneralClean()
        let b = await model.cleanAgent("codex")
        #expect(a == nil && b == nil)
        #expect(model.scanError != nil && model.history.isEmpty)
        #expect(model.receipt == nil)
        #expect(FileManager.default.fileExists(atPath: cache.path))
        #expect(fixture.store.loadScanRecords().count == 2)
    }

    @Test func changedTreeRemainsOnOriginalStrip() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".codex/cache/a.bin")
        try fixture.write(".claude/cache/b.bin")
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let before = model.estimate.total
        let added = try fixture.write(".codex/cache/new.bin")
        let result = await model.runGeneralClean()
        let receipt = try #require(model.receipt)
        #expect(result?.filesRemoved == 1 && result?.skipped.count == 1)
        #expect(receipt.strip.total == before)
        #expect(receipt.strip.removed == result?.bytesRemoved)
        #expect(receipt.strip.removed > 0 && receipt.strip.removed < before)
        #expect(FileManager.default.fileExists(atPath: added.path))
    }

    @Test func surveyFindsUnregisteredFoldersButDoesNotAuthorizeThem() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let unknown = try fixture.write(".brand-new-tool/large.bin", bytes: 262144)
        let work = try fixture.write("Projects/Example/node_modules/file.bin")
        try fixture.write("Library/Application Support/Unknown/cache/one.bin")
        let link = fixture.home.appendingPathComponent("indirect")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: work.deletingLastPathComponent())
        let model = AppModel(environment: fixture.environment)
        model.surveyHome()
        while model.surveying { try await Task.sleep(nanoseconds: 10_000_000) }
        let survey = try #require(model.survey)
        #expect(survey.entries.contains { $0.id == "~/.brand-new-tool" && $0.bytes > 0 })
        #expect(survey.entries.contains { $0.id == "~/Library/Application Support/Unknown" })
        #expect(!survey.entries.contains { $0.id.contains("indirect") })
        #expect(model.report == nil && model.history.isEmpty)
        #expect(fixture.store.loadScanRecords().isEmpty)
        await model.scan()
        #expect(!model.estimate.canRun)
        let result = await model.runGeneralClean()
        #expect(result?.filesRemoved == 0)
        #expect(FileManager.default.fileExists(atPath: unknown.path))
        #expect(FileManager.default.fileExists(atPath: work.path))
    }
}

private final class FixtureMaintenance: UVPruning {
    var invocations = 0
    func prune(executable: URL, home: URL, cacheRoot: URL, timeout: TimeInterval) -> UVPruneOutcome {
        invocations += 1
        return UVPruneOutcome(exitCode: 0, output: "", timedOut: false, launchError: nil)
    }
}

extension AppModelSelectionTests {
    @Test func maintenanceIsNeverCountedAsReclaimableAndCanBeExcluded() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let tool = FixtureMaintenance()
        fixture.environment.uvPruner = tool
        fixture.environment.uvExecutableOverride = URL(fileURLWithPath: "/usr/bin/true")
        try fixture.write(".cache/uv/cache.bin")
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        #expect(model.estimate.total == 0)
        #expect(model.estimate.maintenanceAvailable)
        #expect(model.generalCleanDisabledReason == nil)
        model.preferences.excludedGroups.insert(.development)
        #expect(!model.estimate.canRun)
        await model.runGeneralClean()
        #expect(tool.invocations == 0)
        model.preferences.excludedGroups.remove(.development)
        await model.runGeneralClean()
        #expect(tool.invocations == 1)
        #expect(model.receipt?.strip.total == 0)
    }

    @Test func surveyLimitsMarkUnknownAndNeverPopulatePlan() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write("NewApp/SomeFolder/private.dat")
        fixture.environment.inventoryLimits = InventoryLimits(totalEntries: 0)
        let model = AppModel(environment: fixture.environment)
        model.surveyHome()
        while model.surveying { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.survey?.incomplete == true)
        #expect(!model.estimate.canRun && model.report == nil)
    }
}
