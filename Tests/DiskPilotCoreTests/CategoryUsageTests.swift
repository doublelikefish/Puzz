import Foundation
import Testing
@testable import DiskPilotCore
@testable import DiskPilot

private final class FixtureActivity: ProcessListProviding, OpenFileInspecting {
    var codexRunning = true
    var holdingClaude = true
    func snapshot() -> ProcessListResult {
        .ok(codexRunning ? [RunningProcess(pid: 990_184, executablePath: "/test/Codex", arguments: "")] : [])
    }
    func openPaths(under root: URL) -> OpenFileCheckResult {
        holdingClaude && root.path.hasSuffix("/.claude/cache") ? .busy(["synthetic"]) : .none
    }
}

@MainActor
@Suite(.serialized)
struct CategoryUsageTests {
    private func mixed() throws -> (AppModelFixture, FixtureActivity) {
        var fixture = try AppModelFixture()
        let activity = FixtureActivity()
        fixture.environment.processList = activity
        fixture.environment.openFiles = activity
        try fixture.write("Library/Application Support/Codex/Cache/a.bin")
        try fixture.write("Library/Application Support/Codex/CachedExtensionVSIXs/a.vsix")
        try fixture.write(".codex/cache/a.bin")
        try fixture.write(".codex/.tmp/a.bin")
        try fixture.write("Library/Application Support/Claude/GPUCache/recent.bin", old: false)
        try fixture.write(".claude/cache/active.bin")
        try fixture.write(".npm/_cacache/data.bin")
        try fixture.write(".omp/cache/important.sqlite")
        return (fixture, activity)
    }

    @Test func oneActiveOwnerCannotLabelThreeMixedCategories() async throws {
        let (fixture, activity) = try mixed()
        defer { try? fixture.dispose() }
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let report = try #require(model.report)
        #expect(report.agents.filter(\.isActive).map(\.id) == ["codex"])
        #expect(model.showsHeldUsage && model.estimate.total == 0)
        #expect(model.categoryUsage.map(\.id) == CacheGroup.allCases)
        for row in model.categoryUsage {
            #expect(row.observed > 0 && row.cleanable == 0)
            #expect(row.retained[.ownerRunning] != nil && row.retained.count >= 2)
            #expect(model.cacheReview.primaryHold(for: row.id) == nil)
            #expect(CategoryUsageTable.eligible(row, excluded: false) == ByteText.format(0))
            #expect(row.retained.values.reduce(0, +) == row.observed)
        }
        #expect(model.categoryUsage[0].retained[.recent] != nil)
        #expect(model.categoryUsage[1].retained[.readOnly] != nil)
        #expect(model.categoryUsage[2].retained[.openFile] != nil)
        #expect(model.categoryUsage[2].retained[.protectedData] != nil)
        let amounts = model.categoryUsage.map(\.observed)
        activity.holdingClaude = false
        await model.scan()
        let claudeBytes = try #require(model.agent("claude-code")?.reclaimableBytes)
        #expect(claudeBytes > 0)
        #expect(model.categoryUsage.map(\.cleanable) == [0, 0, claudeBytes])
        #expect(model.categoryUsage.map(\.observed) == amounts)
        #expect(model.estimate.total == claudeBytes)
        activity.codexRunning = false
        await model.scan()
        #expect(model.categoryUsage.allSatisfy { $0.cleanable > 0 })
        #expect(model.categoryUsage.reduce(0) { $0 + $1.cleanable } == model.estimate.total)
        let before = model.estimate.total
        model.preferences.includeTemporary = false
        #expect(model.estimate.total < before)
        model.preferences.excludedGroups = [.apps]
        #expect(model.categoryUsage[0].cleanable == 0 && model.categoryUsage.map(\.observed) == amounts)
        #expect(model.history.isEmpty)
    }

    @Test func openPanelRechecksAnExpiredSnapshotWithoutDeletingOrRewritingHistory() async throws {
        var (fixture, activity) = try mixed()
        defer { try? fixture.dispose() }
        // Isolate the TTL boundary from the independent owner-exit trigger.
        activity.codexRunning = false
        var clock = Date()
        fixture.environment.now = { clock }
        let model = AppModel(environment: fixture.environment)
        model.start()
        defer { model.stop() }
        await model.scan()
        model.panelWillOpen()
        let original = model.report?.id
        clock.addTimeInterval(90)
        model.reviewIfNeeded(exited: { _ in false })
        #expect(!model.isScanning && model.report?.id == original)
        activity.holdingClaude = false
        clock.addTimeInterval(1)
        model.reviewIfNeeded(exited: { _ in false })
        let until = Date().addingTimeInterval(10)
        while model.isScanning && Date() < until { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.report?.id != original && model.estimate.total > 0)
        #expect(model.history.isEmpty && fixture.store.loadScanRecords().count == 1)
        model.panelDidClose()
        let current = model.report?.id
        clock.addTimeInterval(91)
        model.reviewIfNeeded(exited: { _ in false })
        #expect(!model.isScanning && model.report?.id == current)
    }

    @Test func unavailableAndUnattributedMeasurementsDoNotInventZeros() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        fixture.environment.inventoryLimits = InventoryLimits(entriesPerSource: 1)
        try fixture.write(".codex/cache/a.bin")
        try fixture.write(".codex/cache/b.bin")
        try fixture.write(".gemini/tmp/view-only.bin")
        try fixture.write("Library/Caches/Google/Chrome/Default/Cache/content.bin")
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let unknown = model.categoryUsage[2]
        #expect(unknown.partial && unknown.observed > 0 && unknown.incompleteSelection)
        #expect(CategoryUsageTable.observed(unknown).hasPrefix("≥"))
        #expect(CategoryUsageTable.eligible(unknown, excluded: false) == "—")
        #expect(model.categoryUsage[0].observed > 0 && model.categoryUsage[0].cleanable == 0)
        #expect(model.categoryUsage[1].observed == 0)
        let report = try #require(model.report)
        #expect(report.totals.unattributedBytes > 0)
        #expect(model.categoryUsage.reduce(0) { $0 + $1.observed } + report.totals.unattributedBytes == report.totals.totalCountedBytes)
    }

    @Test func staleClickCannotAddNewlyIdleOrNewSources() async throws {
        var (fixture, activity) = try mixed()
        defer { try? fixture.dispose() }
        var now = Date()
        fixture.environment.now = { now }
        activity.holdingClaude = false
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let ticket = try #require(model.displayedSelection)
        let expected = model.estimate.total
        let newSource = try fixture.write(".grok/marketplace-cache/late.bin")
        activity.codexRunning = false
        now.addTimeInterval(91)
        let run = await model.runGeneralClean(ifShowing: ticket)
        #expect(run?.filesRemoved == 1 && run?.bytesRemoved == expected)
        #expect(model.receipt?.strip.total == expected)
        #expect(FileManager.default.fileExists(atPath: newSource.path))
        #expect(FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".codex/cache/a.bin").path))
        model.dismissReceipt()
        let repeated = await model.runGeneralClean(ifShowing: ticket)
        #expect(repeated == nil && model.history.count == 1)
        let second = try #require(model.displayedSelection)
        model.preferences.includeTemporary = false
        let preferenceChange = await model.cleanAgent("codex", ifShowing: second)
        #expect(preferenceChange == nil)
    }

    @Test func mixedSensitiveContentsVetoTheWholeSourceAtScanAndExecution() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let activity = FixtureActivity()
        activity.codexRunning = false
        activity.holdingClaude = false
        fixture.environment.processList = activity
        fixture.environment.openFiles = activity
        let other = try fixture.write(".claude/cache/old.bin")
        let safeNeighbor = try fixture.write(".codex/cache/disposable.bin")
        let names = ["main.swift", "client.py", "package.json", "README.md", ".env.local", "secret.pem",
                     "cookies", "history", "memory", "sessions", "skills", "profile", "model.gguf", "notes.txt",
                     "wallet.kdbx", "user.db", "photo.HEIC", "private.mov", "backup.zip", "disk.vhdx",
                     "project.xcodeproj", "key.p8", "weights.safetensors", "Main.SWIFT.cache", "report.pdf"]
        var files = [URL]()
        for name in names {
            #expect(ProtectedContent.matches(name), "Missing protected marker")
            files.append(try fixture.write(".codex/cache/" + name))
        }
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        #expect(model.agent("codex")?.sources.first?.status.hold == .protectedData)
        #expect(model.agentCleanDisabledReason("codex") != nil)
        let run = await model.runGeneralClean()
        #expect(run?.filesRemoved == 1 && !FileManager.default.fileExists(atPath: other.path))
        for url in files + [safeNeighbor] { #expect(FileManager.default.fileExists(atPath: url.path)) }
    }

    @Test func oldSourceFileAloneBlocksEvenAReportClaimingItIsEligible() throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let active = FixtureActivity()
        active.codexRunning = false
        fixture.environment.processList = active
        fixture.environment.openFiles = active
        let item = try fixture.write(".codex/cache/Build.swift")
        let chain = try FileTreeScanner.checkedChain(home: fixture.environment.homeDirectory, path: ".codex/cache")
        let fingerprint = FileTreeScanner.scan(opened: chain).fingerprint
        chain.close()
        let engine = DiskPilotEngine(environment: fixture.environment)
        var report = engine.scan(persist: false)
        let index = try #require(report.agents.firstIndex { $0.id == "codex" })
        #expect(report.agents[index].sources[0].status.hold == .protectedData)
        report.agents[index].sources[0].status = SourceStatus(availability: .reclaimable)
        report.agents[index].sources[0].fingerprint = fingerprint
        for scope in [CleanScope.general, CleanScope.agent("codex")] {
            let run = engine.clean(scope: scope, using: report)
            #expect(run.filesRemoved == 0 && run.bytesRemoved == 0)
            #expect(FileManager.default.fileExists(atPath: item.path))
        }
    }
}
