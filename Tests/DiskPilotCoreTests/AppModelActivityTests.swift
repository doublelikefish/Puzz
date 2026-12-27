import Foundation
import Testing
@testable import DiskPilotCore

private final class ActivityProcesses: ProcessListProviding {
    var active = Set<Int32>()
    func snapshot() -> ProcessListResult {
        .ok(active.map { pid in
            RunningProcess(pid: pid, executablePath: pid == 501_101 ? "/synthetic/Codex" : "/synthetic/Codex Helper",
                           arguments: "")
        })
    }
}

private final class ActivityHandles: OpenFileInspecting {
    var state = OpenFileCheckResult.none
    func openPaths(under root: URL) -> OpenFileCheckResult { state }
}

@Suite(.serialized)
@MainActor
struct AppModelActivityTests {
    private func settle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(12)
        while model.isWorking && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        try #require(!model.isWorking)
    }

    @Test func ownerAndHelpersMustFinishBeforeAutomaticReview() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let processes = ActivityProcesses()
        processes.active = [501_101, 501_102]
        let handles = ActivityHandles()
        fixture.environment.processList = processes
        fixture.environment.openFiles = handles
        let file = try fixture.write(".codex/cache/old")
        let model = AppModel(environment: fixture.environment)
        model.start()
        defer { model.stop() }
        await model.scan()
        let original = try #require(model.report)
        #expect(model.cacheReview.groups.map(\.id) == [.ownerRunning])
        #expect(model.showsHeldUsage && !model.estimate.canRun)
        processes.active.remove(501_101)
        model.reviewIfNeeded(exited: { !processes.active.contains($0) })
        #expect(!model.isScanning && model.report?.id == original.id)
        processes.active.removeAll()
        handles.state = .busy(["not-printed"])
        model.reviewIfNeeded(exited: { _ in true })
        try await settle(model)
        #expect(model.report?.id != original.id && !model.estimate.canRun)
        #expect(model.cacheReview.groups.map(\.id) == [.openFile])
        handles.state = .none
        model.didWake()
        model.reviewIfNeeded()
        try await settle(model)
        #expect(model.estimate.total > 0 && !model.showsHeldUsage)
        #expect(model.report?.recordSaved == false)
        #expect(fixture.store.loadScanRecords().count == 1)
        #expect(model.history.isEmpty && FileManager.default.fileExists(atPath: file.path))
        processes.active.insert(501_101)
        model.applicationActivityChanged(pid: 501_101, launchedName: "Codex")
        model.reviewIfNeeded()
        try await settle(model)
        #expect(!model.estimate.canRun && model.history.isEmpty)
    }

    @Test func exitWriteRestartsTheAgeWindowEvenAfterRestart() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let processes = ActivityProcesses()
        processes.active = [501_101]
        var now = Date()
        fixture.environment.processList = processes
        fixture.environment.openFiles = ActivityHandles()
        fixture.environment.now = { now }
        let file = try fixture.write(".codex/cache/last")
        let model = AppModel(environment: fixture.environment)
        model.start()
        await model.scan()
        let previous = model.report?.id
        processes.active.removeAll()
        try fixture.write(".codex/cache/last", old: false)
        model.reviewIfNeeded(exited: { _ in true })
        try await settle(model)
        #expect(model.report?.id != previous && !model.estimate.canRun)
        #expect(model.cacheReview.groups.map(\.id) == [.recent])
        model.stop()
        let reopened = AppModel(environment: fixture.environment)
        reopened.start()
        defer { reopened.stop() }
        await reopened.scan()
        let entry = try #require(reopened.report?.allSources.first)
        let date = try #require(entry.status.reviewAfter)
        now = date
        reopened.reviewIfNeeded()
        #expect(!reopened.isScanning && !reopened.estimate.canRun)
        now = date.addingTimeInterval(1)
        reopened.reviewIfNeeded()
        try await settle(reopened)
        #expect(reopened.estimate.total == entry.byteCount && entry.byteCount > 0)
        #expect(reopened.history.isEmpty && FileManager.default.fileExists(atPath: file.path))
    }

    @Test func mixedSourcesStayIndependentAndProtectedMarkersTakePriority() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let processes = ActivityProcesses()
        processes.active = [501_101]
        fixture.environment.processList = processes
        fixture.environment.openFiles = ActivityHandles()
        let active = try fixture.write(".codex/cache/old")
        let marker = try fixture.write(".codex/.tmp/private.sqlite")
        let unrelated = try fixture.write(".claude/cache/old")
        let shared = try fixture.write(".npm/_cacache/example")
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        #expect(model.cacheReview.groups.map(\.id) == [.ownerRunning, .protectedData, .readOnly])
        #expect(!model.showsHeldUsage && model.estimate.total > 0)
        model.preferences.excludedAgents = ["claude-code"]
        #expect(model.showsHeldUsage && model.cacheReview.groups.last?.id == .excluded)
        model.preferences.excludedAgents = []
        let result = await model.runGeneralClean()
        #expect(result?.filesRemoved == 1 && !FileManager.default.fileExists(atPath: unrelated.path))
        for url in [active, marker, shared] { #expect(FileManager.default.fileExists(atPath: url.path)) }
        model.dismissReceipt()
        processes.active.removeAll()
        await model.scan()
        #expect(model.cacheReview.groups.map(\.id) == [.protectedData, .readOnly])
        #expect(model.estimate.total > 0)
    }

    @Test func reopeningDuringAReadyScanWithdrawsCleanupWithoutMutation() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let handles = ActivityHandles()
        let processes = ActivityProcesses()
        fixture.environment.openFiles = handles
        fixture.environment.processList = processes
        let file = try fixture.write(".codex/cache/old")
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        #expect(model.estimate.total > 0)
        processes.active.insert(501_101)
        let staleClick = await model.runGeneralClean()
        #expect(staleClick?.filesRemoved == 0)
        #expect(model.history.isEmpty && FileManager.default.fileExists(atPath: file.path))
        model.dismissReceipt()
        processes.active.removeAll()
        handles.state = .unavailable("fixture")
        await model.scan()
        #expect(model.cacheReview.groups.map(\.id) == [.unavailable])
        #expect(!model.estimate.canRun)
        handles.state = .none
        let lock = try fixture.write(".codex/cache/task.lock", old: false)
        await model.scan()
        #expect(model.cacheReview.groups.map(\.id) == [.openFile])
        #expect(!model.estimate.canRun && FileManager.default.fileExists(atPath: lock.path))
    }

    @Test func anOldMenuRefreshIsReadOnlyAndCannotLoop() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        var now = Date()
        fixture.environment.now = { now }
        fixture.environment.openFiles = ActivityHandles()
        let file = try fixture.write(".codex/cache/old")
        let model = AppModel(environment: fixture.environment)
        model.start()
        defer { model.stop() }
        await model.scan()
        let original = model.report?.id
        now.addTimeInterval(91)
        model.panelWillOpen()
        try await settle(model)
        let refreshed = model.report?.id
        #expect(refreshed != original)
        #expect(model.report?.recordSaved == false)
        model.panelWillOpen()
        model.reviewIfNeeded()
        #expect(!model.isScanning && model.report?.id == refreshed)
        #expect(model.history.isEmpty && fixture.store.loadScanRecords().count == 1)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func actualExitNotificationIsDebouncedAndNeverClearsAReceipt() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let processes = ActivityProcesses()
        processes.active = [501_101]
        fixture.environment.processList = processes
        fixture.environment.openFiles = ActivityHandles()
        let file = try fixture.write(".codex/cache/item")
        let model = AppModel(environment: fixture.environment)
        model.start()
        defer { model.stop() }
        await model.scan()
        let initial = model.report?.id
        model.applicationActivityChanged(pid: 987_654)
        model.reviewIfNeeded(exited: { _ in false })
        #expect(!model.isScanning && model.report?.id == initial)
        processes.active.removeAll()
        model.applicationActivityChanged(pid: 501_101)
        model.applicationActivityChanged(pid: 501_101)
        try await Task.sleep(nanoseconds: 1_800_000_000)
        try await settle(model)
        #expect(model.estimate.total > 0 && model.history.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(fixture.store.loadScanRecords().count == 1)
        let result = await model.runGeneralClean()
        let id = try #require(result?.id)
        model.didWake()
        model.reviewIfNeeded()
        #expect(!model.isScanning && model.receipt?.id == id)
        model.stop()
        model.reviewIfNeeded()
        #expect(!model.isScanning)
    }
}
