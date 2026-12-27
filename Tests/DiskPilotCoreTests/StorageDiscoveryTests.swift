import Foundation
import Testing
@testable import DiskPilotCore

@Suite(.serialized)
@MainActor
struct StorageDiscoveryTests {
    private func settle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(20)
        while (model.discoveringStorage || model.surveying) && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!model.discoveringStorage && !model.surveying)
    }

    @Test func newToolsAndOverridesAreMeasuredButNeverAuthorized() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let paths = [
            ".orbit/cache-v3/a", "Library/Caches/io.example.Editor/a",
            "Library/Application Support/New Agent/Code Cache/a", ".cache/other/a",
            "Moved/Agent/cache/a", "Stores/pip-v4/a", "Stores/xdg/not-installed/a"
        ]
        let files = try paths.map { try fixture.write($0) }
        try fixture.write(".orbit/sessions/history")
        try fixture.write(".codex/cache/registered")
        try fixture.write(".cache/pip/shared")
        let locations = StorageDiscovery.locations(in: [
            "CODEX_HOME": fixture.home.appendingPathComponent("Moved/Agent").path,
            "PIP_CACHE_DIR": fixture.home.appendingPathComponent("Stores/pip-v4").path,
            "XDG_CACHE_HOME": fixture.home.appendingPathComponent("Stores/xdg").path,
            "OTHER": "ignored"
        ])
        #expect(locations.count == 3)
        fixture.environment.discoveryLocations = locations
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        let original = model.estimate
        try await settle(model)
        let findings = try #require(model.storageDiscovery)
        let expected = Set(paths.map { "~/" + $0.dropLast(2) })
        #expect(Set(findings.findings.map(\.id)) == expected)
        #expect(findings.findings.first { $0.id == "~/Moved/Agent/cache" }?.origin == .configured("CODEX_HOME"))
        #expect(model.estimate == original && original.total > 0)
        #expect(model.history.isEmpty && fixture.store.loadScanRecords().count == 1)
        #expect(model.report?.allSources.allSatisfy { !expected.contains($0.displayPath) } == true)
        let cleaned = await model.runGeneralClean()
        #expect(cleaned?.filesRemoved == 1)
        try await settle(model)
        for url in files { #expect(FileManager.default.fileExists(atPath: url.path)) }
        #expect(model.estimate.total == 0)
        #expect(model.storageDiscovery?.observedBytes == findings.observedBytes)
    }

    @Test func linksOverlapAndInvalidOverridesStayOut() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let first = try fixture.write(".cache/tool/inner/data")
        let second = fixture.home.appendingPathComponent("Library/Caches/other")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: first, to: second.appendingPathComponent("copy"))
        try FileManager.default.createSymbolicLink(at: fixture.home.appendingPathComponent(".cache/link"),
                                                  withDestinationURL: second)
        try fixture.write(".cache/pip/known")
        try fixture.write("Library/Application Support/Google/Cache/user")
        try fixture.write(".cache/models/large")
        let report = DiskPilotEngine(environment: fixture.environment).scan(persist: false)
        let result = StorageDiscovery.inspect(home: fixture.environment.homeDirectory, report: report, locations: [
            "PIP_CACHE_DIR": first.deletingLastPathComponent().path,
            "UV_CACHE_DIR": fixture.home.path + "/.cache/pip",
            "BUN_INSTALL_CACHE_DIR": fixture.home.path + "/../not-a-child",
            "NPM_CONFIG_CACHE": fixture.home.path + "-other/cache",
            "HOMEBREW_CACHE": fixture.home.path
        ], limits: InventoryLimits())
        #expect(result.findings.count == 1)
        #expect(result.findings.first?.files == 1)
        #expect(result.findings.first?.id == "~/.cache/tool")
        #expect(fixture.store.loadScanRecords().isEmpty)
    }

    @Test func customFolderAndManualTestOutputsAreReadOnly() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let file = try fixture.write("Projects/app/coverage/result")
        try fixture.write("Projects/app/.next/cache/item")
        try fixture.write("Projects/app/build/test-results/archive")
        let model = AppModel(environment: fixture.environment)
        let folder = file.deletingLastPathComponent()
        model.inspectFolder(folder)
        try await settle(model)
        #expect(model.selectedFolder?.id == "~/Projects/app/coverage" && model.selectedFolder?.files == 1)
        let link = fixture.home.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        for invalid in [link, fixture.home, fixture.home.deletingLastPathComponent()] {
            model.inspectFolder(invalid)
            try await settle(model)
            #expect(model.folderCheckFailed && model.selectedFolder == nil)
        }
        model.surveyHome()
        try await settle(model)
        let survey = try #require(model.survey)
        #expect(Set(survey.buildOutputs.map(\.id)) == [
            "~/Projects/app/coverage", "~/Projects/app/.next/cache", "~/Projects/app/build/test-results"
        ])
        #expect(survey.entries.first { $0.id == "~/Projects" }?.files == 3)
        #expect(model.report == nil && model.history.isEmpty && !model.estimate.canRun)
        #expect(fixture.store.loadScanRecords().isEmpty && FileManager.default.fileExists(atPath: file.path))
    }

    @Test func rankedRowsAreBoundedAndAChangedHomeCannotPublishFindings() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        for i in 1...33 { try fixture.write(".cache/tool-\(i)/entry", bytes: 8192 * i) }
        var report = DiskPilotEngine(environment: fixture.environment).scan(persist: false)
        func observations(_ limits: InventoryLimits = InventoryLimits()) -> StorageDiscovery {
            StorageDiscovery.inspect(home: fixture.environment.homeDirectory, report: report,
                                     locations: [:], limits: limits)
        }
        let measured = observations()
        #expect(measured.findings.count == 30)
        #expect(measured.findings.first?.id == "~/.cache/tool-33")
        #expect(measured.observedBytes > measured.findings.reduce(0) { $0 + $1.bytes })
        let timedOut = observations(InventoryLimits(seconds: 0))
        #expect(timedOut.incomplete && timedOut.findings.isEmpty)
        report.homeIdentity?.inode &+= 1
        let stale = observations()
        #expect(stale.incomplete && stale.findings.isEmpty)
    }

    @Test func partialAndSupersededResultsCannotMaskCompletedChecks() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".cache/large/a")
        try fixture.write(".cache/large/b")
        fixture.environment.inventoryLimits = InventoryLimits(entriesPerSource: 1)
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        try await settle(model)
        #expect(model.storageDiscovery?.incomplete == true)
        #expect(model.storageDiscovery?.findings.first?.partial == true)
        #expect(model.verificationIssue == nil && !model.estimate.canRun)
        try FileManager.default.moveItem(at: fixture.home.appendingPathComponent(".cache/large"),
                                         to: fixture.home.appendingPathComponent("elsewhere"))
        await model.scan()
        try await settle(model)
        #expect(model.storageDiscovery?.findings.isEmpty == true)
        #expect(model.history.isEmpty)
        model.stop()
        #expect(!model.discoveringStorage)
    }
}
