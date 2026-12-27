import Foundation
import Testing
import Darwin
@testable import DiskPilotCore

@Suite(.serialized)
final class SafetyTests {
    private let fm = FileManager.default
    private var home: URL!
    private var environment: DiskPilotEnvironment!
    private let old = Date().addingTimeInterval(-3 * 86_400)
    private let first = ".codex/cache/partition/object.bin"
    private let second = ".claude/cache/blob.bin"
    private let shared = ".npm/_cacache/content.bin"
    private let unknown = ".gemini/tmp/data.bin"
    private let uvFile = ".cache/uv/archive-v0/data.bin"

    init() throws {
        let physical = try #require(realpath(fm.temporaryDirectory.path, nil))
        defer { free(physical) }
        home = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("DiskPilot-Safety-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        environment = DiskPilotEnvironment(homeDirectory: home, stateDirectory: url("state"), applicationDirectories: [],
                                          processList: StaticProcessListProvider(processes: []), diskFreeSettleTimeout: 0)
    }

    deinit {
        if let home, home.lastPathComponent.hasPrefix("DiskPilot-Safety-") {
            try? fm.removeItem(at: home)
        }
    }

    private var engine: DiskPilotEngine { DiskPilotEngine(environment: environment) }
    private func url(_ path: String) -> URL { home.appendingPathComponent(path) }
    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: url(path).path) }

    private func generalFromInventory() -> CleanResult {
        let client = engine
        let plan = client.scan(persist: false)
        return client.clean(scope: .general, using: plan)
    }

    private func identity(_ path: String) throws -> FileIdentityKey {
        var info = stat()
        try #require(lstat(url(path).path, &info) == 0)
        return FileIdentityKey(device: UInt64(bitPattern: Int64(info.st_dev)), inode: info.st_ino)
    }

    private func age(_ path: String) throws {
        var current = url(path)
        while current.path != home.path {
            guard current.path.hasPrefix(home.path + "/") else { throw CocoaError(.fileWriteInvalidFileName) }
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: current.path)
            current.deleteLastPathComponent()
        }
    }

    private func fixture(_ path: String, count: Int = 8192) throws {
        try fm.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: count).write(to: url(path))
        try age(path)
    }

    @MainActor
    @Test func testButtonsAndHistoryAreScopedAndSeparateMeasurements() async throws {
        for path in [first, second, shared, unknown, ".codex/sessions/control", ".codex/.tmp/scratch.bin"] {
            try fixture(path)
        }
        let model = AppModel(environment: environment)
        let initial = await model.scan()
        let codex = try #require(initial?.agent("codex"))
        #expect(codex.reclaimableFiles == 2, "\(codex.sources.map(\.status))")
        #expect(exists(first))
        #expect(model.history.isEmpty)
        let clicked = await model.cleanAgent("codex")
        let result = try #require(clicked)
        #expect(result.outcome == .completed, "\(result.message) \(result.outcomes)")
        #expect(result.filesRemoved == 2)
        #expect(result.bytesRemoved == codex.reclaimableBytes)
        #expect(result.diskTotalBytes > 0)
        #expect(result.diskFreeDelta == result.diskFreeAfter - result.diskFreeBefore)
        #expect(result.outcomes.allSatisfy { $0.ownerID == "codex" })
        #expect(!exists(first))
        #expect(!exists(".codex/.tmp/scratch.bin"))
        #expect(exists(".codex/cache"))
        for path in [second, shared, unknown, ".codex/sessions/control"] { #expect(exists(path)) }
        let general = await model.runGeneralClean()
        #expect(general?.filesRemoved == 1)
        #expect(!exists(second))
        #expect(exists(shared))
        #expect(exists(unknown))
        #expect(engine.loadHistory().map(\.id) == [general?.id, result.id].compactMap { $0 })
        #expect(!(try String(contentsOf: engine.store.historyURL, encoding: .utf8)).contains("object.bin"))
    }

    @MainActor
    @Test func testDoubleClickRunsOnlyOnce() async throws {
        try fixture(first)
        let model = AppModel(environment: environment)
        async let one = model.runGeneralClean()
        async let two = model.runGeneralClean()
        let results = await [one, two].compactMap { $0 }
        #expect(results.count == 1)
        #expect(results.first?.filesRemoved == 1)
        #expect(engine.loadHistory().count == 1)
    }

    @Test func testConcurrentEnginesAndNoOp() throws {
        let empty = generalFromInventory()
        #expect(empty.outcome == .noSafeCandidates)
        #expect(engine.loadHistory().isEmpty)
        try fixture(first)
        var concurrent: CleanResult?
        let competing = engine
        let report = engine.scan(persist: false)
        let result = engine.clean(scope: .general, using: report) { _ in
            if concurrent == nil { concurrent = competing.clean(scope: .general, using: report) }
        }
        #expect(concurrent?.outcome == .rejectedBusy)
        #expect(concurrent?.filesRemoved == 0)
        #expect(result.outcome == .completed)
        #expect(generalFromInventory().outcome == .noSafeCandidates)
        #expect(engine.loadHistory().count == 1)
    }

    @Test func testRejectsInvalidIdentityTamperedPathsAndStalePlans() throws {
        try fixture(first)
        try fixture(second)
        try fixture(shared)
        let report = engine.scan(persist: false)
        #expect(!exists("state"))
        let agent = try #require(report.agents.firstIndex { $0.id == "codex" })
        #expect(engine.clean(scope: .agent("unknown"), using: report).outcome == .rejectedInvalidScope)
        #expect(engine.clean(scope: .agent("codex"), using: nil).outcome == .rejectedStaleScan)
        for offset in [-91.0, 60.0] {
            var stale = report
            stale.createdAt = Date().addingTimeInterval(offset)
            #expect(engine.clean(scope: .agent("codex"), using: stale).outcome == .rejectedStaleScan)
        }
        let edits: [(inout SourceScan) -> Void] = [
            { $0.ownerID = "claude-code" }, { $0.bucket = .shared }, { $0.bucket = .unattributed },
            { $0.maintenance = .uvPrune }, { $0.path = "../escape" }, { $0.path = self.url(self.second).path },
            { $0.id = "shared.npm.cacache" }
        ]
        for edit in edits {
            var tampered = report
            edit(&tampered.agents[agent].sources[0])
            #expect(engine.clean(scope: .agent("codex"), using: tampered).outcome == .rejectedInvalidScope)
            #expect(engine.clean(scope: .general, using: tampered).outcome == .rejectedInvalidScope)
        }
        var mismatched = report
        mismatched.agents[agent].sources[0].fingerprint = "wrong"
        #expect(engine.clean(scope: .agent("codex"), using: mismatched).filesRemoved == 0)
        try fixture(first, count: 16_384)
        try fixture(".codex/.tmp/new.bin")
        let changed = engine.clean(scope: .agent("codex"), using: report)
        #expect(changed.outcome == .noSafeCandidates)
        #expect(changed.skipped.count == 2)
        #expect(exists(".codex/.tmp/new.bin"))
        #expect(exists(first))
        #expect(exists(second))
        #expect(exists(shared))
        #expect(engine.loadHistory().isEmpty)
    }

    @Test func testRejectsBroadenedCatalogBeforeAnyMutation() throws {
        for path in [first, second, shared, unknown, ".codex/sessions/keep"] { try fixture(path) }
        let base = engine.currentCatalog()
        let report = engine.scan(persist: false)
        let index = try #require(base.agents.firstIndex { $0.id == "codex" })
        for path in ["", ".", "..", "/absolute", ".codex/cache/../sessions", ".codex//cache",
                     ".codex/cache\u{0}/escape", ".codex", ".codex/sessions", ".claude/cache", ".npm/_cacache", ".gemini/tmp"] {
            var forged = base
            forged.agents[index].ownershipRoots.append(path)
            forged.agents[index].sources[0].relativePath = path
            environment.catalogOverride = forged
            #expect(engine.clean(scope: .general, using: report).outcome == .rejectedInvalidScope, "\(path)")
        }
        var overlap = base
        overlap.sharedSources[0].relativePath = ".codex/CACHE/partition"
        environment.catalogOverride = overlap
        #expect(engine.clean(scope: .general, using: report).outcome == .rejectedInvalidScope)
        var sharedPrune = base
        sharedPrune.sharedSources[0].maintenance = .uvPrune
        environment.catalogOverride = sharedPrune
        #expect(engine.clean(scope: .general, using: report).outcome == .rejectedInvalidScope)
        var wrong = base
        wrong.agents[index].sources[0].ownerID = "claude-code"
        environment.catalogOverride = wrong
        #expect(engine.clean(scope: .general, using: report).outcome == .rejectedInvalidScope)
        for path in [first, second, shared, unknown, ".codex/sessions/keep"] { #expect(exists(path)) }
    }

    @Test func testOpenFilesAndLocksIncludingAnOpenStaleLock() throws {
        try fixture(first)
        let lock = ".codex/cache/tool.LOCK"
        let snapshot = engine.scan(persist: false)
        let handle = try FileHandle(forReadingFrom: url(first))
        #expect(engine.clean(scope: .agent("codex"), using: snapshot).filesRemoved == 0)
        #expect(engine.scan(persist: false).agent("codex")?.sources.first?.status.availability == .busy)
        try handle.close()
        try fixture(lock)
        let locked = try FileHandle(forReadingFrom: url(lock))
        #expect(flock(locked.fileDescriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(generalFromInventory().filesRemoved == 0)
        try locked.close()
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url(lock).path)
        let fresh = generalFromInventory()
        #expect(fresh.skipped.first?.reason?.contains("锁") == true)
        #expect(exists(first))
        try age(lock)
        let idle = generalFromInventory()
        #expect(idle.filesRemoved == 2, "\(idle.outcomes)")
    }

    @Test func testRecentActiveAndUnverifiableSources() throws {
        try fixture(first)
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url(first).path)
        #expect(generalFromInventory().outcome == .noSafeCandidates)
        try age(first)
        let idle = engine.scan(persist: false)
        let active = RunningProcess(pid: 100_000, executablePath: "/usr/local/bin/codex", arguments: "")
        environment.processList = StaticProcessListProvider(processes: [active])
        #expect(engine.clean(scope: .general, using: idle).filesRemoved == 0)
        environment.processList = StaticProcessListProvider(result: .unavailable("unavailable"))
        #expect(engine.clean(scope: .general, using: idle).filesRemoved == 0)
        environment.processList = StaticProcessListProvider(processes: [])
        environment.openFiles = LsofOpenFileInspector(executablePath: url("missing").path)
        #expect(engine.clean(scope: .general, using: idle).filesRemoved == 0)
        #expect(exists(first))
    }

    @Test func testSymlinkHardLinkSpecialAndPermissionVeto() throws {
        try fixture(first)
        try fixture(second)
        try fixture(".codex/.tmp/a.bin")
        try fixture(".omp/cache/blob.bin")
        try fixture("outside/keep")
        try fm.createSymbolicLink(at: url(".codex/cache/jump"), withDestinationURL: url("outside"))
        try fm.linkItem(at: url("outside/keep"), to: url(".claude/cache/link"))
        #expect(mkfifo(url(".codex/.tmp/pipe").path, 0o600) == 0)
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url(".omp/cache/blob.bin").path)
        for path in [".codex/cache", ".claude/cache", ".codex/.tmp", ".omp/cache"] { try age(path) }
        let result = generalFromInventory()
        #expect(result.filesRemoved == 0)
        #expect(result.skipped.count == 4)
        #expect(exists(first))
        #expect(exists(second))
        #expect(exists("outside/keep"))
    }

    @Test func testSensitiveMarkersBlockWholeTree() throws {
        try fixture(first)
        for name in ["sessions", "memory", "projects", ".git", "secrets.json", "history", "browser-profile",
                     "workspace", "models", "model.gguf", "movie.MOV", "Docker", "snapshots", "swapfile0", "disk.vmdk"] {
            let path = ".codex/cache/" + name
            try fixture(path)
            let result = generalFromInventory()
            #expect(result.outcome == .noSafeCandidates, "\(name)")
            #expect(exists(first))
            #expect(exists(path))
            try fm.removeItem(at: url(path))
        }
    }
}

private final class SafetyActivity: ProcessListProviding {
    var active = false
    func snapshot() -> ProcessListResult {
        .ok(active ? [RunningProcess(pid: 100_001, executablePath: "/bin/codex", arguments: "")] : [])
    }
}

private final class SafetyMaintenance: UVPruning {
    var invocations = 0
    var expectedHome: URL
    var fail = false
    init(home: URL) { expectedHome = home }

    func prune(executable: URL, home: URL, cacheRoot: URL, timeout: TimeInterval) -> UVPruneOutcome {
        invocations += 1
        #expect(home.path == expectedHome.path)
        #expect(cacheRoot.path == expectedHome.appendingPathComponent(".cache/uv").path)
        #expect(timeout == 120)
        if !fail, home.path == expectedHome.path, expectedHome.lastPathComponent.hasPrefix("DiskPilot-Safety-") {
            #expect(throws: Never.self) { try FileManager.default.removeItem(at: expectedHome.appendingPathComponent(".cache/uv/archive-v0/data.bin")) }
        }
        return UVPruneOutcome(exitCode: fail ? 7 : 0, output: "private-tool-output", timedOut: false, launchError: nil)
    }
}

extension SafetyTests {
    @Test func testRootSwapFailsWithoutFollowingSymlinkAndIndependentSourceSucceeds() throws {
        try fixture(first)
        try fixture(second)
        try fixture("escape/sentinel")
        environment.beforeQuarantineRename = { [unowned self] root in
            guard root.path == self.url(".codex/cache").path else { return }
            #expect(throws: Never.self) { try self.fm.moveItem(at: root, to: self.url("parked")) }
            #expect(throws: Never.self) { try self.fm.createSymbolicLink(at: root, withDestinationURL: self.url("escape")) }
        }
        let result = generalFromInventory()
        #expect(result.outcome == .completedWithErrors, "\(result.outcomes)")
        #expect(result.errors.count == 1)
        #expect(result.filesRemoved == 1)
        #expect(exists("escape/sentinel"))
        #expect(exists("parked/partition/object.bin"))
        #expect(!exists(second))
        #expect(engine.loadHistory().count == 1)
    }

    @Test func testAncestorSwapAndInitialSymlinkFailClosed() throws {
        try fixture(first)
        try fixture("outside/cache/sentinel")
        environment.beforeQuarantineRename = { [unowned self] _ in
            #expect(throws: Never.self) { try self.fm.moveItem(at: self.url(".codex"), to: self.url("detached")) }
            #expect(throws: Never.self) { try self.fm.createSymbolicLink(at: self.url(".codex"), withDestinationURL: self.url("outside")) }
        }
        let swapped = generalFromInventory()
        #expect(swapped.filesRemoved == 0)
        #expect(exists("detached/cache/partition/object.bin"))
        #expect(exists("outside/cache/sentinel"))
        environment.beforeQuarantineRename = nil
        #expect(generalFromInventory().filesRemoved == 0)
        #expect(exists("outside/cache/sentinel"))
    }

    @Test func testLateFileAndProcessAreRecheckedAfterQuarantine() throws {
        try fixture(first)
        environment.beforeQuarantineRename = { [unowned self] _ in
            #expect(throws: Never.self) { try self.fixture(".codex/cache/new.bin") }
        }
        let changed = generalFromInventory()
        #expect(changed.filesRemoved == 0)
        #expect(exists(first))
        #expect(exists(".codex/cache/new.bin"))
        let activity = SafetyActivity()
        environment.processList = activity
        environment.beforeQuarantineRename = { _ in activity.active = true }
        let busy = generalFromInventory()
        #expect(activity.active)
        #expect(busy.outcome == .noSafeCandidates, "\(busy.outcomes)")
        #expect(busy.bytesRemoved == 0)
        #expect(exists(first))
        #expect(exists(".codex/cache/new.bin"))
        let contents = try fm.contentsOfDirectory(atPath: url(".codex").path)
        #expect(contents.allSatisfy { !$0.hasPrefix(".diskpilot-") })
    }

    @Test func testFileOpenedImmediatelyBeforeRenameIsPreserved() throws {
        try fixture(first)
        var held: FileHandle?
        environment.beforeQuarantineRename = { [unowned self] _ in
            held = try? FileHandle(forReadingFrom: self.url(self.first))
        }
        let result = generalFromInventory()
        #expect(held != nil)
        #expect(result.filesRemoved == 0)
        #expect(exists(first))
        try held?.close()
    }

    @Test func testUVIsOnlyGeneralIdleAndMeasuredEvenOnFailure() throws {
        try fixture(uvFile)
        try fixture(first)
        let tool = SafetyMaintenance(home: home)
        environment.uvPruner = tool
        environment.uvExecutableOverride = URL(fileURLWithPath: "/usr/bin/true")
        let report = engine.scan(persist: false)
        let selected = engine.clean(scope: .agent("codex"), using: report)
        #expect(selected.filesRemoved == 1)
        #expect(!selected.maintenanceInvoked)
        #expect(tool.invocations == 0)
        let active = RunningProcess(pid: 100_001, executablePath: "/usr/bin/uvx", arguments: "")
        environment.processList = StaticProcessListProvider(processes: [active])
        #expect(!engine.clean(scope: .general, using: report).maintenanceInvoked)
        environment.processList = StaticProcessListProvider(processes: [])
        let held = try FileHandle(forReadingFrom: url(uvFile))
        #expect(!engine.clean(scope: .general, using: report).maintenanceInvoked)
        try held.close()
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url(uvFile).path)
        #expect(!engine.clean(scope: .general, using: report).maintenanceInvoked)
        try age(uvFile)
        #expect(tool.invocations == 0)
        tool.fail = true
        let error = generalFromInventory()
        #expect(error.outcome == .failed, "\(error.outcomes)")
        #expect(error.maintenanceInvoked)
        #expect(error.bytesRemoved == 0)
        #expect(exists(uvFile))
        tool.fail = false
        let success = generalFromInventory()
        #expect(success.maintenanceInvoked)
        #expect(success.cleaned.first?.command == "uv cache prune")
        #expect(success.filesRemoved == 1)
        #expect(success.bytesRemoved > 0)
        #expect(tool.invocations == 2)
        #expect(!(try String(contentsOf: engine.store.historyURL, encoding: .utf8)).contains("private-tool-output"))
    }

    @Test func testProcessPrunerUsesOnlyFixedArgumentsAndIsolatedEnvironment() throws {
        try fixture(uvFile)
        let executable = url(".local/bin/uv")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        [ "$#" = 2 ] && [ "$1" = cache ] && [ "$2" = prune ] || exit 10
        [ "$HOME" = "\(home.path)" ] && [ "$PWD" = / ] || exit 20
        [ -z "$UV_CACHE_DIR$XDG_CACHE_HOME" ] && [ "$UV_NO_CONFIG" = 1 ] && [ "$UV_OFFLINE" = 1 ] || exit 30
        exit 0
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        environment.uvExecutableOverride = executable
        let result = generalFromInventory()
        #expect(result.outcome == .completed, "\(result.outcomes)")
        #expect(result.maintenanceInvoked)
        #expect(result.bytesRemoved == 0)
        #expect(exists(uvFile))
        environment.uvExecutableOverride = URL(fileURLWithPath: "/bin/sh")
        #expect(!generalFromInventory().maintenanceInvoked)
    }

    @Test func testLsofFailuresAreNotTreatedAsIdle() throws {
        try fixture(first)
        let missing = LsofOpenFileInspector().openPaths(under: url("missing"))
        guard case .unavailable = missing else {
            Issue.record("Missing root was treated as idle")
            return
        }
        let tool = url("broken-probe")
        try "#!/bin/sh\necho incomplete >&2\nexit 1\n".write(to: tool, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        environment.openFiles = LsofOpenFileInspector(executablePath: tool.path)
        #expect(generalFromInventory().filesRemoved == 0)
        #expect(exists(first))
    }
}

private struct SafetyRecreatedRoot: OpenFileInspecting {
    let recreate: () -> Void
    func openPaths(under root: URL) -> OpenFileCheckResult {
        let result = LsofOpenFileInspector().openPaths(under: root)
        if root.lastPathComponent.hasPrefix(".diskpilot-quarantine-") { recreate() }
        return result
    }
}

extension SafetyTests {
    @Test func testRecreatedRootIsNeverOverwrittenOrSwept() throws {
        try fixture(first)
        let original = try identity(first)
        let replacement = Data(repeating: 0x42, count: 8192)
        try replacement.write(to: url("incoming"))
        let incoming = try identity("incoming")
        let report = engine.scan(persist: false)
        environment.openFiles = SafetyRecreatedRoot { [unowned self] in
            // A normal client creates the same full path without knowing the private name.
            #expect(throws: Never.self) {
                let target = self.url(self.first)
                try self.fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try self.fm.moveItem(at: self.url("incoming"), to: target)
            }
        }
        let result = engine.clean(scope: .general, using: report)
        #expect(result.outcome == .failed)
        #expect(result.filesRemoved == 0)
        #expect(result.bytesRemoved == 0)
        #expect(result.errors.first?.notes.isEmpty == false)
        #expect(try identity(first) == incoming)
        #expect(try Data(contentsOf: url(first)) == replacement)
        let children = try fm.contentsOfDirectory(atPath: url(".codex").path)
        let retained = try #require(children.first { $0.hasPrefix(".diskpilot-quarantine-") })
        let retainedPath = ".codex/\(retained)/partition/object.bin"
        #expect(try identity(retainedPath) == original)
        #expect(try Data(contentsOf: url(retainedPath)) == Data(repeating: 0x41, count: 8192))
        #expect(!engine.currentCatalog().agents.flatMap(\.sources).contains { $0.relativePath.contains(retained) })
    }

    @Test func testRewriteWithRestoredSizeAndMtimeAndWrongOwnerFailClosed() throws {
        try fixture(first)
        let original = engine.scan(persist: false)
        let handle = try FileHandle(forWritingTo: url(first))
        try handle.write(contentsOf: Data([0x42]))
        try handle.close()
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url(first).path)
        let result = engine.clean(scope: .agent("codex"), using: original)
        #expect(result.filesRemoved == 0)
        #expect(exists(first))
        let chain = try FileTreeScanner.checkedChain(home: home, path: ".codex/cache")
        defer { chain.close() }
        let tree = try FileTreeScanner.checkedTree(chain, environment: environment)
        let entry = try #require(tree.manifest.first { $0.typeCode == 1 })
        var actual = stat()
        #expect(lstat(url(first).path, &actual) == 0)
        #expect(entry.matches(actual))
        // Model a foreign UID without chown, privileges or access to another user's data.
        actual.st_uid = geteuid() &+ 1
        #expect(!entry.matches(actual))
        #expect(PathRules.components(of: "/\u{301}escape") == nil)
    }

    @Test func testBotActionDoesNotIncludeSiblingOrUnderlyingTool() throws {
        for name in ["demo", "demo2"] {
            try fixture(".orca/bots/\(name)/.cache/item.bin")
            let registration = try JSONEncoder().encode(["name": name, "id": name, "agent": "codex"])
            try registration.write(to: url(".orca/bots/\(name)/bot.json"))
        }
        try fixture(first)
        let report = engine.scan(persist: false)
        let result = engine.clean(scope: .agent("orca-bot:demo"), using: report)
        #expect(result.filesRemoved == 1)
        #expect(!exists(".orca/bots/demo/.cache/item.bin"))
        #expect(exists(".orca/bots/demo/bot.json"))
        #expect(exists(".orca/bots/demo2/.cache/item.bin"))
        #expect(exists(first))
    }
}

extension SafetyTests {
    @Test func testBothScopesRequireFreshInventoryBoundToTheSameHome() throws {
        try fixture(first)
        let report = engine.scan(persist: false)
        #expect(report.homeIdentity != nil)
        #expect(report.agent("codex")?.canClean == true)
        let other = url("another-home")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let otherEnvironment = DiskPilotEnvironment(homeDirectory: other, applicationDirectories: [],
                                                   processList: StaticProcessListProvider(processes: []))
        let foreign = DiskPilotEngine(environment: otherEnvironment).scan(persist: false)
        #expect(foreign.homeIdentity != nil && foreign.homeIdentity != report.homeIdentity)
        #expect(foreign.allSources.isEmpty)
        for scope in [CleanScope.general, .agent("codex")] {
            #expect(engine.clean(scope: scope, using: nil).outcome == .rejectedStaleScan)
            for offset in [-91.0, 30.0] {
                var invalid = report
                invalid.createdAt = Date().addingTimeInterval(offset)
                #expect(engine.clean(scope: scope, using: invalid).outcome == .rejectedStaleScan)
            }
            #expect(engine.clean(scope: scope, using: foreign).outcome == .rejectedInvalidScope)
            for identity in [nil, foreign.homeIdentity] {
                var wrong = report
                wrong.homeIdentity = identity
                #expect(engine.clean(scope: scope, using: wrong).outcome == .rejectedInvalidScope)
            }
        }
        #expect(exists(first))
        #expect(!exists("state"))
    }

    @Test func testGeneralUsesOnlyListedTreesAndRejectsAddedChildren() throws {
        for path in [first, second, shared, unknown] { try fixture(path) }
        let plan = engine.scan(persist: false)
        #expect(plan.totals.agentReclaimableFiles == 2)
        #expect(!plan.recordSaved)
        #expect(!exists("state"))
        try fixture(".codex/cache/partition/new.bin")
        try fixture(".codex/.tmp/after-scan.bin")
        try fixture(".omp/cache/unlisted.bin")
        let result = engine.clean(scope: .general, using: plan)
        #expect(result.outcome == .completed)
        #expect(result.cleaned.map(\.ownerID) == ["claude-code"])
        #expect(result.filesRemoved == 1)
        #expect(result.bytesRemoved == plan.agent("claude-code")?.reclaimableBytes)
        #expect(result.skipped.count == 3)
        #expect(result.skipped.allSatisfy { $0.reason != nil && $0.filesRemoved == 0 })
        #expect(!exists(second))
        for path in [first, shared, unknown, ".codex/cache/partition/new.bin",
                     ".codex/.tmp/after-scan.bin", ".omp/cache/unlisted.bin"] {
            #expect(exists(path))
        }
    }

    @Test func testGeneralCannotPromoteUnlistedOrProtectedSources() throws {
        try fixture(first)
        let plan = engine.scan(persist: false)
        let index = try #require(plan.agents.firstIndex { $0.id == "codex" })
        var absent = plan
        absent.agents[index].sources.removeAll()
        var protected = plan
        protected.agents[index].sources[0].status.availability = .protected
        var incomplete = plan
        incomplete.agents[index].sources[0].fingerprint = nil
        for restricted in [absent, protected, incomplete] {
            let result = engine.clean(scope: .general, using: restricted)
            #expect(result.outcome == .noSafeCandidates)
            #expect(result.skipped.first?.reason != nil)
            #expect(result.filesRemoved == 0)
            #expect(exists(first))
        }
    }

    @Test func testSameNameReplacementBeforeClickAndBeforeIsolationIsUnchanged() throws {
        try fixture(first)
        let replacement = Data(repeating: 0x55, count: 8192)
        for atIsolation in [false, true] {
            let report = engine.scan(persist: false)
            #expect(report.agent("codex")?.canClean == true)
            let incoming = url("unrelated")
            try replacement.write(to: incoming)
            try age("unrelated")
            let replacementID = try identity("unrelated")
            let originalID = try identity(first)
            let target = url(first)
            let parked = url(atIsolation ? "parked-late" : "parked-early")
            var published = false
            let publish: (URL) -> Void = { _ in
                published = true
                #expect(renameatx_np(AT_FDCWD, target.path, AT_FDCWD, parked.path, UInt32(RENAME_EXCL)) == 0)
                #expect(renameatx_np(AT_FDCWD, incoming.path, AT_FDCWD, target.path, UInt32(RENAME_EXCL)) == 0)
            }
            if atIsolation {
                // Changing mtime after scanning also changes ctime. The engine
                // would then reject the original before reaching this hook.
                environment.beforeQuarantineRename = publish
            } else {
                publish(target)
                try age(first)
            }
            let result = engine.clean(scope: .general, using: report)
            try #require(published, "The intended replacement must run before checking its identity")
            #expect(!exists("unrelated"))
            #expect(result.filesRemoved == 0)
            #expect(result.bytesRemoved == 0)
            #expect(try identity(first) == replacementID)
            #expect(try identity(parked.lastPathComponent) == originalID)
            #expect(try Data(contentsOf: target) == replacement)
        }
    }

    @Test func testUVRequiresAnUnchangedEligibleMaintenanceEntryInGeneralPlan() throws {
        let tool = SafetyMaintenance(home: home)
        environment.uvPruner = tool
        environment.uvExecutableOverride = URL(fileURLWithPath: "/usr/bin/true")
        let before = engine.scan(persist: false)
        try fixture(uvFile)
        let plan = engine.scan(persist: false)
        let index = try #require(plan.shared.firstIndex { $0.maintenance == .uvPrune })
        #expect(plan.shared[index].status.availability == .maintenanceOnly)
        var noMode = plan
        noMode.shared[index].maintenance = nil
        var protected = plan
        protected.shared[index].status.availability = .protected
        var wrongPath = plan
        wrongPath.shared[index].path = url(".cache/pip").path
        var wrongOwner = plan
        wrongOwner.shared[index].ownerID = "codex"
        for restricted in [before, noMode, protected, wrongPath, wrongOwner] {
            let result = engine.clean(scope: .general, using: restricted)
            #expect(result.outcome == .noSafeCandidates)
            #expect(!result.maintenanceInvoked)
            #expect(result.skipped.first?.reason != nil)
        }
        try fixture(".cache/uv/archive-v0/new.bin")
        let changed = engine.clean(scope: .general, using: plan)
        #expect(!changed.maintenanceInvoked)
        #expect(changed.skipped.first?.reason != nil)
        #expect(tool.invocations == 0)
        #expect(exists(uvFile))
    }
}
