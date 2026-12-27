import Darwin
import Foundation
import Testing
@testable import DiskPilotCore

private struct InventoryOpenFiles: OpenFileInspecting {
    var result: OpenFileCheckResult = .none
    func openPaths(under root: URL) -> OpenFileCheckResult { result }
}

@Suite(.serialized)
final class InventoryTests {
    private let fm = FileManager.default
    private var home: URL!
    private var environment: DiskPilotEnvironment!
    private var instant = Date()

    init() throws {
        home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("DiskPilot-inventory-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        instant = Date()
        environment = DiskPilotEnvironment(
            homeDirectory: home, stateDirectory: url("state"), applicationDirectories: [url("Applications")],
            now: { [unowned self] in self.instant }, processList: StaticProcessListProvider(processes: []),
            openFiles: InventoryOpenFiles(), maxScanRecords: 3
        )
    }

    deinit {
        if let home, home.lastPathComponent.hasPrefix("DiskPilot-inventory-") {
            try? fm.removeItem(at: home)
        }
    }

    private func url(_ path: String) -> URL { home.appendingPathComponent(path, isDirectory: false) }

    @discardableResult
    private func directory(_ path: String) throws -> URL {
        let dir = url(path)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }

    @discardableResult
    private func put(_ path: String, _ content: Data = Data(repeating: 7, count: 8192)) throws -> Int64 {
        let file = url(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file)
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        return Int64(info.st_blocks) * 512
    }

    private func runScan(_ persist: Bool = false) -> ScanReport {
        DiskPilotEngine(environment: environment).scan(persist: persist)
    }

    @Test func testToolsSharedUnknownAndExclusions() throws {
        let codex = try put(".codex/cache/a")
        let temp = try put(".codex/.tmp/b")
        let claude = try put(".claude/cache/c")
        let npm = try put(".npm/_cacache/index/data")
        let uv = try put(".cache/uv/object")
        let mixed = try put(".gemini/tmp/d")
        for path in [".codex/sessions/z", ".claude/plugins/cache/z", ".gemini/antigravity-cli/cache/z",
                     ".omp/agent/blobs/z", "tmp/z", "Library/Caches/Codex/z"] {
            try put(path)
        }
        let report = runScan()
        let first = try #require(report.agent("codex"))
        let second = try #require(report.agent("claude-code"))
        #expect(first.cacheFiles == 1)
        #expect(first.tempFiles == 1)
        #expect(first.cacheBytes == codex)
        #expect(first.tempBytes == temp)
        #expect(second.cacheBytes == claude)
        #expect(second.tempFiles == 0)
        #expect(report.totals.agentBytes == codex + temp + claude)
        #expect(report.totals.sharedBytes == npm + uv)
        #expect(report.totals.unattributedBytes == mixed)
        #expect(report.totals.totalCountedBytes == codex + temp + claude + npm + uv + mixed)
        #expect(report.totalCountedFiles == 6)
        #expect(report.shared.allSatisfy { $0.ownerID == "shared" && $0.bucket == .shared })
        #expect(report.unattributed.allSatisfy { $0.status.availability == .protected })
        #expect(report.allSources.allSatisfy { !$0.attributionBasis.isEmpty && $0.measurementComplete })
        #expect(!report.recordSaved)
        #expect(!fm.fileExists(atPath: url("state").path))
    }

    @Test func testCatalogEvidenceBundleRegistrationAndBots() throws {
        for path in [".gemini/antigravity/cache/item", ".omp/cache/item", ".omp/agent/cache/item",
                     ".grok/marketplace-cache/item", "Library/Caches/com.deepseek.dsh/item",
                     "Library/Caches/com.stablyai.orca/item", "Library/Caches/com.google.antigravity/item",
                     ".orca/bots/rob/.cache/item", ".orca/bots/robert/.cache/item", ".orca/bots/unregistered/.cache/item"] {
            try put(path)
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.deepseek.dsh"],
                                                       format: .binary, options: 0)
        try put("Applications/Example.app/Contents/Info.plist", plist)
        for name in ["rob", "robert", "empty"] {
            let json = try JSONEncoder().encode(["name": name, "id": "id-\(name)", "agent": "grok"])
            try put(".orca/bots/\(name)/bot.json", json)
        }
        try put(".orca/bots/unregistered/bot.json", Data("{}".utf8))
        environment.processList = StaticProcessListProvider(processes: [
            RunningProcess(pid: 200_001, executablePath: "/bin/executor", arguments: "/.orca/bots/robert/run")
        ])
        let report = runScan()
        #expect(report.agent("omp")?.cacheFiles == 2)
        #expect(report.agent("grok")?.cacheFiles == 1)
        #expect(report.agent("antigravity")?.cacheFiles == 1)
        #expect(report.agent("deepseek")?.cacheFiles == 1)
        #expect(report.agent("orca")?.cacheFiles == 0)
        #expect(report.agents.filter(\.isBot).count == 3)
        let bot = try #require(report.agent("orca-bot:rob"))
        #expect(bot.underlyingTool == "Grok")
        #expect(bot.parentToolID == "orca")
        #expect(bot.cacheFiles == 1)
        #expect(!bot.isActive)
        #expect(report.agent("orca-bot:robert")?.sources.first?.status.availability == .busy)
        #expect(report.agent("orca-bot:empty")?.sources.count == 0)
        #expect(report.agent("orca-bot:empty")?.actionDisabledReason != nil)
        #expect(report.agent("orca-bot:unregistered") == nil)
        #expect(!report.warnings.isEmpty)
    }

    @Test func testZeroRepeatDeltaRetentionAndReadOnlyState() throws {
        try directory(".codex/cache")
        let initial = runScan(true)
        #expect(initial.recordSaved)
        #expect(initial.previousScanAt == nil)
        let source = try #require(initial.agent("codex")?.sources.first)
        #expect(source.measuredBytes == 0)
        #expect(source.measuredFiles == 0)
        #expect(source.growthBytes == nil)
        #expect(initial.agent("codex")?.canClean == false)
        instant.addTimeInterval(10)
        let bytes = try put(".codex/cache/private-filename", Data("unique-payload".utf8))
        let added = runScan(true)
        #expect(added.agent("codex")?.growthBytes == bytes)
        let baseline = try #require(added.previousScanAt)
        #expect(abs(baseline.timeIntervalSince(initial.createdAt)) < 0.001)
        #expect(added.agent("codex")?.sources.first?.growthBaseline == added.previousScanAt)
        instant.addTimeInterval(10)
        let repeatScan = runScan(true)
        #expect(repeatScan.agent("codex")?.growthBytes == 0)
        let store = DiskPilotEngine(environment: environment).store
        let saved = try Data(contentsOf: store.scansURL)
        let text = String(decoding: saved, as: UTF8.self)
        for forbidden in ["private-filename", "unique-payload", home.path, "fingerprint"] {
            #expect(!text.contains(forbidden))
        }
        try fm.removeItem(at: url(".codex/cache/private-filename"))
        instant.addTimeInterval(10)
        let preview = runScan()
        #expect(!preview.recordSaved)
        #expect(preview.agent("codex")?.growthBytes == -bytes)
        let after = try Data(contentsOf: store.scansURL)
        #expect(after == saved)
        let removed = runScan(true)
        #expect(removed.agent("codex")?.growthBytes == -bytes)
        #expect(store.loadScanRecords().map(\.id) == [added.id, repeatScan.id, removed.id])
        instant.addTimeInterval(10)
        try put(".codex/.tmp/new")
        let partial = runScan()
        #expect(partial.agentGrowthPartial)
        let partialAgent = try #require(partial.agent("codex"))
        #expect(partialAgent.growthPartial)
    }

    @Test func testInaccessibleAndPartialSourcesAreUnknownAndNeverBecomeBaselines() throws {
        try put(".codex/cache/a")
        try put(".codex/cache/b")
        #expect(runScan(true).recordSaved)
        instant.addTimeInterval(1)
        environment.inventoryLimits = InventoryLimits(entriesPerSource: 1)
        let limited = runScan(true)
        let partial = try #require(limited.unknownSources.first)
        #expect(partial.fileCount == 1)
        #expect(partial.measuredBytes == nil)
        #expect(partial.growthBytes == nil)
        #expect(partial.status.availability == .protected)
        #expect(!limited.warnings.isEmpty)
        environment.inventoryLimits = InventoryLimits()
        instant.addTimeInterval(1)
        #expect(runScan(true).agent("codex")?.growthBytes == nil)
        let root = url(".codex/cache")
        #expect(chmod(root.path, 0) == 0)
        defer { _ = chmod(root.path, 0o700) }
        instant.addTimeInterval(1)
        let denied = runScan(true)
        let agent = try #require(denied.agent("codex"))
        #expect(agent.hasUnknownMeasurements)
        #expect(agent.sources.first?.status.availability == .protected)
        #expect(agent.sources.first?.measuredFiles == nil)
        #expect(agent.growthBytes == nil)
        let records = DiskPilotEngine(environment: environment).store.loadScanRecords()
        #expect(records.last?.sources["codex.home.cache"] == nil)
    }

    @Test func testManifestMatchesCleanerAndActiveOrUnverifiableToolsStayIneligible() throws {
        let size = try put(".claude/cache/sub/item")
        instant.addTimeInterval(96_000)
        let old = runScan()
        let row = try #require(old.agent("claude-code")?.sources.first)
        #expect(row.status.availability == .reclaimable)
        #expect(old.totals.agentReclaimableBytes == size)
        let chain = try FileTreeScanner.openChain(home: environment.homeDirectory, relativePath: ".claude/cache").get()
        #expect(FileTreeScanner.scan(opened: chain).fingerprint == row.fingerprint)
        chain.close()
        environment.openFiles = InventoryOpenFiles(result: .unavailable("fixture"))
        #expect(runScan().agent("claude-code")?.protectedBytes == size)
        environment.openFiles = InventoryOpenFiles(result: .busy(["private-child"]))
        let open = runScan()
        #expect(open.agent("claude-code")?.busyBytes == size)
        #expect(!open.allSources.flatMap(\.status.reasons).joined().contains("private-child"))
        environment.openFiles = InventoryOpenFiles()
        environment.processList = StaticProcessListProvider(processes: [
            RunningProcess(pid: 200_002, executablePath: "/bin/claude", arguments: "")
        ])
        let busy = try #require(runScan().agent("claude-code"))
        #expect(busy.isActive)
        #expect(!busy.canClean)
        #expect(busy.busyBytes == size)
        environment.processList = StaticProcessListProvider(result: .unavailable("fixture"))
        let denied = runScan()
        #expect(denied.totals.agentBusyBytes == 0)
        #expect(denied.totals.agentProtectedBytes == size)
        #expect(!denied.warnings.isEmpty)
    }
}

extension InventoryTests {
    @Test func testOverlappingRootsDeduplicateByComponentAndProtectTheOuterSource() throws {
        let first = try put(".codex/cache/inner/a")
        let second = try put(".codex/cache/inner2/b")
        var catalog = AgentCatalog.discover(environment: environment)
        let index = try #require(catalog.agents.firstIndex { $0.id == "codex" })
        let outer = try #require(catalog.agents[index].sources.first)
        var inner = outer
        inner.id = "nested"
        inner.relativePath += "/inner"
        var identical = outer
        identical.id = "alias"
        catalog.agents[index].sources = [inner, outer, identical]
        environment.catalogOverride = catalog
        instant.addTimeInterval(96_000)
        let scan = runScan(true)
        let sources = try #require(scan.agent("codex")).sources
        #expect(sources.map(\.fileCount) == [0, 2, 0])
        #expect(sources.map(\.status.availability) == [.nested, .protected, .nested])
        #expect(sources[0].nestedParentID == outer.id)
        #expect(sources[2].nestedParentID == outer.id)
        #expect(scan.totals.agentBytes == first + second)
        #expect(!PathRules.isInsideOrEqual(relativePath: ".codex/cache/inner2", of: inner.relativePath))
        #expect(DiskPilotEngine(environment: environment).store.loadScanRecords().last?.sources.count == 1)
    }

    @Test func testHardLinksCountOnceWithinAndAcrossSourcesAndSharedWins() throws {
        let size = try put(".codex/cache/a")
        let shared = try put(".npm/_cacache/shared")
        try directory(".claude/cache")
        for name in [".codex/cache/duplicate", ".claude/cache/linked"] {
            try fm.linkItem(at: url(".codex/cache/a"), to: url(name))
        }
        try fm.linkItem(at: url(".npm/_cacache/shared"), to: url(".claude/cache/shared"))
        instant.addTimeInterval(96_000)
        let report = runScan()
        #expect(report.totalCountedFiles == 2)
        #expect(report.totals.sharedBytes == shared)
        #expect(report.totals.agentBytes == size)
        #expect(report.totals.totalCountedBytes == size + shared)
        #expect(report.agent("codex")?.sources.first?.duplicateFiles == 1)
        #expect(report.agent("claude-code")?.sources.first?.duplicateFiles == 2)
        #expect(report.agent("claude-code")?.sources.first?.duplicateBytes == size + shared)
        #expect(report.allSources.allSatisfy { $0.containsHardlink && $0.status.availability == .protected })
    }

    @Test func testSymlinkedCacheAndRegistrationMetadataStayOutsideInventory() throws {
        try put("outside/value")
        try put(".claude/cache/item")
        try directory(".codex")
        try directory(".orca/bots/linked/.cache")
        try put("outside/registration", Data(#"{"name":"outside","agent":"grok","id":"x"}"#.utf8))
        try fm.createSymbolicLink(at: url(".codex/cache"), withDestinationURL: url("outside"))
        try fm.createSymbolicLink(at: url(".claude/cache/link"), withDestinationURL: url("outside"))
        try fm.createSymbolicLink(at: url(".orca/bots/linked/bot.json"), withDestinationURL: url("outside/registration"))
        try fm.createSymbolicLink(at: url(".omp"), withDestinationURL: url("outside"))
        try directory("Applications")
        try directory("outside/Example.app/Contents")
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.deepseek.dsh"],
                                                      format: .binary, options: 0)
        try put("outside/Example.app/Contents/Info.plist", info)
        try fm.createSymbolicLink(at: url("Applications/Example.app"), withDestinationURL: url("outside/Example.app"))
        let scan = runScan()
        #expect(scan.totalCountedFiles == 1)
        #expect(scan.agent("orca-bot:linked") == nil)
        #expect(scan.agent("deepseek") == nil)
        #expect(scan.agent("omp") == nil)
        let linked = try #require(scan.agent("codex")?.sources.first)
        #expect(linked.containsSymlink)
        #expect(linked.measuredBytes == nil)
        let child = try #require(scan.agent("claude-code")?.sources.first)
        #expect(child.containsSymlink)
        #expect(child.status.availability == .protected)
        #expect(child.fileCount == 1)
        #expect(fm.fileExists(atPath: url("outside/value").path))
    }

    @Test func testStateCannotTraverseSymlinksAndMissingStateIsNotAZeroBaseline() throws {
        try put(".codex/cache/file")
        try directory("outside")
        try fm.createSymbolicLink(at: url("state"), withDestinationURL: url("outside"))
        let scan = runScan(true)
        #expect(!scan.recordSaved)
        #expect(scan.previousScanAt == nil)
        #expect(scan.agent("codex")?.growthBytes == nil)
        #expect(!scan.warnings.isEmpty)
        let outside = try fm.contentsOfDirectory(atPath: url("outside").path)
        #expect(outside.isEmpty)
    }

    @Test func testRecentLockDepthLimitAndProtectedData() throws {
        try put(".codex/cache/sub/deeper/file")
        try put(".claude/cache/fresh.lock")
        #expect(runScan().agent("claude-code")?.sources.first?.status.availability == .busy)
        environment.inventoryLimits = InventoryLimits(depth: 1)
        let limited = try #require(runScan().agent("codex")?.sources.first)
        #expect(!limited.measurementComplete)
        #expect(limited.status.availability == .protected)
        environment.inventoryLimits = InventoryLimits()
        try put(".codex/cache/video.mov")
        instant.addTimeInterval(96_000)
        let protected = try #require(runScan().agent("codex")?.sources.first)
        #expect(protected.measurementComplete)
        #expect(protected.status.availability == .protected)
    }

    @MainActor
    @Test func testAsyncScanRunsOffMainAndReturnsAnHonestEmptyReport() async throws {
        let engine = DiskPilotEngine(environment: environment)
        let report = await engine.scanAsync(persist: false) { progress in
            #expect(!Thread.isMainThread)
            #expect((0.0...1.0).contains(progress.fraction))
        }
        #expect(report.agents.isEmpty)
        #expect(report.allSources.isEmpty)
        #expect(report.totalCountedFiles == 0)
        #expect(report.totals.agentGrowthBytes == nil)
        #expect(report.warnings.isEmpty)
        #expect(!report.recordSaved)
    }
}

extension InventoryTests {
    @Test func testConflictingOwnershipIsCountedOnceWithoutChargingEitherTool() throws {
        let bytes = try put(".codex/cache/inner/data")
        try directory(".claude")
        var catalog = AgentCatalog.discover(environment: environment)
        let index = try #require(catalog.agents.firstIndex { $0.id == "claude-code" })
        var conflicting = try #require(catalog.agent("codex")?.sources.first)
        conflicting.id = "claude-code.conflicting"
        conflicting.ownerID = "claude-code"
        conflicting.relativePath += "/inner"
        catalog.agents[index].ownershipRoots += [conflicting.relativePath]
        catalog.agents[index].sources = [conflicting]
        environment.catalogOverride = catalog
        let scan = runScan()
        #expect(scan.totals.agentBytes == 0)
        #expect(scan.totals.unattributedBytes == bytes)
        #expect(scan.totalCountedFiles == 1)
        #expect(scan.unattributed.first?.status.availability == .protected)
        #expect(scan.agent("codex")?.canClean == false)
        #expect(scan.agent("claude-code")?.canClean == false)
    }

    @Test func testRemovedRootMarksRemainingComparisonPartialAndStateCannotBeInsideCache() throws {
        try put(".codex/cache/retained")
        try put(".codex/.tmp/vanishing")
        #expect(runScan(true).recordSaved)
        try fm.removeItem(at: url(".codex/.tmp"))
        instant.addTimeInterval(5)
        let second = runScan()
        #expect(second.agent("codex")?.growthBytes == 0)
        #expect(second.agent("codex")?.growthPartial == true)
        #expect(second.agentGrowthPartial)
        environment.stateDirectory = url(".codex/cache/state")
        let overlapping = runScan(true)
        #expect(!overlapping.recordSaved)
        #expect(!fm.fileExists(atPath: environment.stateDirectory.path))
    }
}

extension InventoryTests {
    @Test func testRealOpenDescriptorBlocksOnlyItsFixtureUntilClosed() throws {
        try put(".codex/cache/object")
        instant.addTimeInterval(96_000)
        environment.openFiles = LsofOpenFileInspector()
        let handle = try FileHandle(forReadingFrom: url(".codex/cache/object"))
        let held = runScan()
        try handle.close()
        #expect(held.agent("codex")?.sources.first?.status.availability == .busy)
        let released = runScan()
        #expect(released.agent("codex")?.sources.first?.status.availability == .reclaimable)
    }

    @Test func testUVActivityAndGlobalLimitNeverBecomeDedicatedUsage() throws {
        let shared = try put(".cache/uv/object")
        try put(".omp/cache/item")
        environment.processList = StaticProcessListProvider(processes: [
            RunningProcess(pid: 200_003, executablePath: "/usr/local/bin/uvx", arguments: "")
        ])
        let report = runScan()
        #expect(report.shared.first?.status.availability == .busy)
        #expect(report.totals.sharedBytes == shared)
        #expect(report.agent("omp")?.cacheFiles == 1)
        #expect(report.agent("omp")?.isActive == false)
        environment.inventoryLimits = InventoryLimits(totalEntries: 1)
        let limited = runScan()
        #expect(limited.totalCountedFiles == 1)
        #expect(limited.agent("omp")?.hasUnknownMeasurements == true)
        #expect(limited.totals.agentReclaimableBytes == 0)
    }
}

extension InventoryTests {
    @Test func testHomeIdentityCoversEmptyHomesAndSurvivesReportEncodingOnly() throws {
        let empty = runScan(true)
        #expect(empty.allSources.isEmpty)
        let identity = try #require(empty.homeIdentity)
        var info = stat()
        #expect(lstat(environment.homeDirectory.path, &info) == 0)
        #expect(identity.device == UInt64(bitPattern: Int64(info.st_dev)))
        #expect(identity.inode == UInt64(info.st_ino))
        try put(".codex/cache/object")
        let populated = runScan()
        #expect(populated.homeIdentity == identity)
        let data = try JSONEncoder().encode(populated)
        let decoded = try JSONDecoder().decode(ScanReport.self, from: data)
        #expect(decoded.homeIdentity == identity)
        let saved = try String(contentsOf: url("state/scans.json"), encoding: .utf8)
        #expect(!saved.contains("homeIdentity"))
        let otherHome = try directory("other")
        environment.homeDirectory = DiskPilotEnvironment.canonicalDirectory(otherHome)
        let other = runScan()
        #expect(other.homeIdentity != nil)
        #expect(other.homeIdentity != identity)
    }

    @Test func testReplacedOrSymlinkedHomeInvalidatesTheWholeReport() throws {
        let first = try directory("selected")
        try put("selected/.codex/cache/item")
        environment.homeDirectory = DiskPilotEnvironment.canonicalDirectory(first)
        let archived = url("archived")
        let engine = DiskPilotEngine(environment: environment)
        var moved = false
        let report = engine.scan { progress in
            guard !moved, progress.fraction == 1 else { return }
            do {
                try self.fm.moveItem(at: first, to: archived)
                try self.fm.createDirectory(at: first, withIntermediateDirectories: false)
                moved = true
            } catch { Issue.record(error) }
        }
        #expect(moved)
        #expect(report.homeIdentity == nil)
        #expect(report.allSources.isEmpty)
        #expect(!report.warnings.isEmpty)
        #expect(!report.recordSaved)
        #expect(!fm.fileExists(atPath: url("state").path))
        let alias = url("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: archived)
        environment.homeDirectory = URL(fileURLWithPath: InventoryMetadata.physicalPath(alias), isDirectory: true)
        let redirected = runScan(true)
        #expect(redirected.homeIdentity == nil)
        #expect(!redirected.recordSaved)
        #expect(redirected.allSources.isEmpty)
    }
}
