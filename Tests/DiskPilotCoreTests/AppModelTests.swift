import Foundation
import Testing
import DiskPilotCore
@testable import DiskPilot

struct AppModelFixture {
    let home: URL
    var environment: DiskPilotEnvironment

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiskPilotBinding-" + UUID().uuidString, isDirectory: true)
        let apps = home.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        environment = DiskPilotEnvironment(
            homeDirectory: home, stateDirectory: home.appendingPathComponent("state"),
            applicationDirectories: [apps], processList: StaticProcessListProvider(processes: []),
            diskFreeSettleTimeout: 0
        )
    }

    func dispose() throws {
        try FileManager.default.removeItem(at: home)
    }

    @discardableResult
    func write(_ path: String, bytes: Int = 8192, old: Bool = true) throws -> URL {
        let url = home.appendingPathComponent(path)
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data(repeating: 65, count: bytes).write(to: url)
        if old {
            for item in [url, parent] {
                try FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSinceNow: -172_800)], ofItemAtPath: item.path
                )
            }
        }
        return url
    }

    var store: StateStore { StateStore(directory: environment.stateDirectory) }
}

@Suite(.serialized)
@MainActor
struct AppModelTests {
    @Test func launchMonitorCoalescedScanAndGrowth() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let file = try fixture.write(".codex/cache/first.bin")
        let model = AppModel(environment: fixture.environment)
        #expect(model.generalCleanDisabledReason != nil)
        model.startMonitor(intervalNanoseconds: 5_000_000)
        model.start()
        model.start()
        defer { model.stop() }
        #expect(model.started)
        #expect(model.isScanning)
        let early = await model.runGeneralClean()
        #expect(early == nil)
        let scan = await model.scan()
        #expect(scan?.id == model.report?.id)
        #expect(model.disk.totalBytes > 0)
        #expect(model.agent("codex")?.growthBytes == nil)
        #expect(model.generalCleanDisabledReason == nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(fixture.store.loadScanRecords().count == 1)
        #expect(fixture.store.loadHistory().isEmpty)
        #expect(model.lastResult == nil)
        try fixture.write(".codex/cache/second.bin", bytes: 16384)
        await model.scan()
        let agent = try #require(model.agent("codex"))
        #expect(agent.cacheFiles == 2)
        #expect((agent.growthBytes ?? 0) > 0)
        #expect(model.report?.previousScanAt != nil)
        #expect(!model.isWorking)
        #expect(model.scanProgress == nil)
    }

    @Test func scopedButtonRefreshesExpiredPlanAndKeepsOtherBuckets() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let first = try fixture.write(".codex/cache/item.bin")
        let other = try fixture.write(".claude/cache/item.bin")
        let shared = try fixture.write(".npm/_cacache/item.bin")
        let mixed = try fixture.write(".gemini/tmp/item.bin")
        let protected = try fixture.write(".codex/.tmp/new.bin", old: false)
        var now = Date()
        fixture.environment.now = { now }
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        #expect(model.agentCleanDisabledReason("codex") == nil)
        #expect(model.agentCleanDisabledReason("unknown") != nil)
        let added = try fixture.write(".codex/cache/added.bin")
        now.addTimeInterval(100)
        let refreshed = await model.cleanAgent("codex")
        #expect(refreshed?.filesRemoved == 0 && model.history.isEmpty)
        for url in [first, added, other, shared, mixed, protected] {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        // The changed tree is eligible only after the user sees it and clicks again.
        model.dismissReceipt()
        let attempt = await model.cleanAgent("codex")
        let run = try #require(attempt)
        #expect(run.scope.agentID == "codex")
        #expect(run.outcome == .completed)
        #expect(run.filesRemoved == 2)
        #expect(run.bytesRemoved > 0)
        #expect(run.skipped.contains { $0.reason != nil })
        for url in [first, added] {
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
        for url in [other, shared, mixed, protected] {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
        #expect(model.agent("codex")?.cacheFiles == 0)
        #expect(model.agentCleanDisabledReason("codex") != nil)
        #expect(model.agentCleanDisabledReason("claude-code") == nil)
        #expect(model.history.first?.id == run.id)
        #expect(!model.historySaveFailed)
        #expect(fixture.store.loadScanRecords().count == 4)
        let reopened = AppModel(environment: fixture.environment)
        #expect(reopened.lastResult?.id == run.id)
        #expect(reopened.history.count == 1)
        #expect(reopened.history.first?.diskFreeDelta == run.diskFreeAfter - run.diskFreeBefore)
    }

    @Test func generalButtonRejectsDuplicateAndDoesNotPersistNoOp() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let file = try fixture.write(".codex/cache/item.bin")
        let other = try fixture.write(".claude/cache/item.bin")
        let shared = try fixture.write(".npm/_cacache/item.bin")
        let model = AppModel(environment: fixture.environment)
        let scannedReport = await model.scan()
        let plan = try #require(scannedReport)
        let scanned = plan.agents.flatMap(\.sources).map { "\($0.id): \($0.status.reasons)" }
        #expect(plan.totals.agentReclaimableFiles == 2, "Before click: \(scanned)")
        async let first = model.runGeneralClean()
        async let second = model.runGeneralClean()
        let results = await [first, second].compactMap { $0 }
        #expect(results.count == 1)
        let run = try #require(results.first)
        #expect(run.scope.kind == "general")
        let outcomes = run.outcomes.map { "\($0.id): \($0.reason ?? $0.outcome.label)" }
        #expect(run.filesRemoved == 2, "At execution: \(outcomes)")
        #expect(model.history.count == 1)
        #expect(model.lastResult?.id == run.id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: other.path))
        #expect(FileManager.default.fileExists(atPath: shared.path))
        #expect(!model.isWorking)
        #expect(model.cleanProgress == nil)
        #expect(model.generalCleanDisabledReason != nil)
        let noOp = await model.runGeneralClean()
        #expect(noOp?.outcome == .noSafeCandidates)
        #expect(model.lastResult?.id == noOp?.id)
        #expect(model.history.map(\.id) == [run.id])
        #expect(!model.historySaveFailed)
    }

    @Test func noCandidatesAndUnavailableStorageAreDistinct() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".codex/cache/active.bin")
        fixture.environment.processList = StaticProcessListProvider(processes: [
            RunningProcess(pid: 999999, executablePath: "/fixture/codex", arguments: "")
        ])
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let agent = try #require(model.agent("codex"))
        #expect(agent.isActive)
        #expect(model.agentCleanDisabledReason(agent.id) != nil)
        #expect(model.generalCleanDisabledReason != nil)
        #expect(Storage.size(0, partial: true) == tr("未知"))
        #expect(Storage.size(0, partial: false) == "0 B")
        #expect(Storage.growth(nil) == "—")
        #expect(Storage.growth(7, partial: true) == "+7 B" + tr("（部分）"))
        let attempt = await model.cleanAgent("missing")
        #expect(attempt == nil && model.scanError != nil)
        #expect(model.lastResult == nil)
        #expect(model.history.isEmpty)
    }

    @Test func unsavedResultRemainsVisibleWithWarning() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".codex/cache/item.bin")
        try Data([1]).write(to: fixture.environment.stateDirectory)
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        #expect(model.report?.recordSaved == false)
        let run = await model.runGeneralClean()
        #expect(run?.outcome == .completed)
        #expect(model.lastResult?.id == run?.id)
        #expect(model.history.isEmpty)
        #expect(model.historySaveFailed)
    }

    @Test func measuredChangeCanBeNegativeOrZeroDespiteRemoval() {
        var result = CleanResult(
            scope: CleanScopeRecord(kind: "general", agentID: nil, label: "一键清理"),
            startedAt: Date(), finishedAt: Date(), outcome: .completed, message: "",
            bytesRemoved: 8000, filesRemoved: 1, diskFreeBefore: 500, diskFreeAfter: 300,
            diskTotalBytes: 80000, outcomes: [], duration: 0, maintenanceInvoked: false
        )
        #expect(ResultMeasures.diskChange(result) == "-200 B")
        result.diskFreeAfter = 500
        #expect(ResultMeasures.diskChange(result) == "0 B")
        result.outcome = .rejectedBusy
        #expect(ResultMeasures.diskChange(result) == tr("未测量"))
        result.outcome = .failed
        #expect(ResultMeasures.diskChange(result) == tr("未知"))
        result.diskTotalBytes = 0
        #expect(ResultMeasures.diskChange(result) == tr("未知"))
        #expect(result.bytesRemoved == 8000)
    }
}
