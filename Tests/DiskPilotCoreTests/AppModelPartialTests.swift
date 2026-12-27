import Foundation
import Testing
import DiskPilotCore
@testable import DiskPilot

@MainActor
@Suite(.serialized)
struct AppModelPartialTests {
    private func mixed() throws -> AppModelFixture {
        var fixture = try AppModelFixture()
        fixture.environment.inventoryLimits = InventoryLimits(entriesPerSource: 1)
        try fixture.write(".codex/cache/first.bin")
        try fixture.write(".codex/cache/second.bin")
        try fixture.write("Library/Application Support/Codex/Cache/verified.bin")
        return fixture
    }

    @Test func partialReportKeepsIndependentBytesAndBlocksFullScope() async throws {
        let fixture = try mixed()
        defer { try? fixture.dispose() }
        let model = AppModel(environment: fixture.environment)
        model.preferences.reading = .estimate
        await model.scan()
        #expect(model.incompleteGroups == [.agents])
        #expect(model.unverifiedSources.count == 1)
        #expect(model.unverifiedSources.first?.scanError != nil)
        #expect(model.estimate.total > 0)
        #expect(model.estimate.segments.map(\.group) == [.apps])
        #expect(model.menuBarText.contains(ByteText.compact(model.estimate.total)))
        #expect(model.printerLight == .ready)
        #expect(model.generalCleanDisabledReason != nil)
        #expect(model.agentCleanDisabledReason("codex") != nil)
        #expect(model.history.isEmpty)
        let full = await model.runGeneralClean()
        #expect(full == nil && model.history.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Library/Application Support/Codex/Cache/verified.bin").path))
    }

    @Test func onlyDisplayedFilesAreAuthorizedEvenAfterRefresh() async throws {
        var fixture = try mixed()
        defer { try? fixture.dispose() }
        var now = Date()
        fixture.environment.now = { now }
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let selection = try #require(model.verifiedSelection)
        let expected = model.estimate.total
        // The previously incomplete source is now eligible. Neither it nor a new
        // source was on the ticket the user clicked.
        try FileManager.default.removeItem(at: fixture.home.appendingPathComponent(".codex/cache/second.bin"))
        try fixture.write(".codex/cache/first.bin")
        let added = try fixture.write(".claude/cache/new.bin")
        now.addTimeInterval(91)
        let result = await model.runGeneralClean(verifiedOnly: selection)
        #expect(result?.filesRemoved == 1)
        #expect(result?.bytesRemoved == expected)
        #expect(result?.maintenanceInvoked == false)
        #expect(model.receipt?.strip.total == expected)
        #expect(FileManager.default.fileExists(atPath: added.path))
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/cache/first.bin").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent("Library/Application Support/Codex/Cache/verified.bin").path))
        let repeated = await model.runGeneralClean(verifiedOnly: selection)
        #expect(repeated == nil)
    }

    @Test func noVerifiedBytesCannotOfferCleanup() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        fixture.environment.inventoryLimits = InventoryLimits(entriesPerSource: 0)
        let file = try fixture.write(".codex/cache/one")
        let model = AppModel(environment: fixture.environment)
        model.preferences.reading = .estimate
        await model.scan()
        #expect(model.incompleteGroups == [.agents])
        #expect(model.estimate.total == 0 && model.verifiedSelection == nil)
        #expect(model.menuBarText == tr("统计不完整"))
        #expect(model.history.isEmpty && FileManager.default.fileExists(atPath: file.path))
    }

    @Test func partialSelectionExcludesIncompleteAndRecentSiblingsInSameGroup() async throws {
        let fixture = try mixed()
        defer { try? fixture.dispose() }
        let safe = try fixture.write(".claude/cache/ready")
        let recent = try fixture.write(".codex/.tmp/recent", old: false)
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let choice = try #require(model.verifiedSelection)
        #expect(model.incompleteGroups == [.agents])
        #expect(model.estimate.segments.map(\.group) == [.apps, .agents])
        let result = await model.runGeneralClean(verifiedOnly: choice)
        #expect(result?.filesRemoved == 2)
        #expect(result?.skipped.isEmpty == false)
        #expect(!FileManager.default.fileExists(atPath: safe.path))
        #expect(FileManager.default.fileExists(atPath: recent.path))
        for name in ["first.bin", "second.bin"] {
            #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/cache/" + name).path))
        }
    }

    @Test func changedAndExcludedSourcesCannotReenterSelection() async throws {
        var fixture = try mixed()
        defer { try? fixture.dispose() }
        var now = Date()
        fixture.environment.now = { now }
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let selection = try #require(model.verifiedSelection)
        model.preferences.excludedGroups = [.apps]
        #expect(model.verifiedSelection == nil)
        let excluded = await model.runGeneralClean(verifiedOnly: selection)
        #expect(excluded == nil)
        model.preferences.excludedGroups = [.agents]
        #expect(model.incompleteGroups.isEmpty && model.verificationIssue == nil)
        #expect(model.verifiedSelection == nil)
        model.preferences.excludedGroups = []
        let file = try fixture.write("Library/Application Support/Codex/Cache/verified.bin", bytes: 65536)
        now.addTimeInterval(91)
        let changed = await model.runGeneralClean(verifiedOnly: selection)
        #expect(changed == nil)
        #expect(model.history.isEmpty && model.receipt == nil)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}
