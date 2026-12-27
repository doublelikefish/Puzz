import Foundation
import Darwin

public struct ProcessState: Sendable {
    public var activeLabelsByAgent: [String: [String]]
    public var uvProcessLabels: [String]
    public var unavailableReason: String?
    var ownerPIDs = [String: Set<Int32>]()
    var uvPIDs = Set<Int32>()
}

public final class DiskPilotEngine {
    public let environment: DiskPilotEnvironment
    public let store: StateStore
    let cleanLock = NSLock()
    private let scanLock = NSLock()

    public init(environment: DiskPilotEnvironment) {
        self.environment = environment
        self.store = StateStore(
            directory: environment.stateDirectory,
            maxHistory: environment.maxHistory,
            maxScanRecords: environment.maxScanRecords
        )
    }

    public func currentCatalog() -> SourceCatalog {
        if let override = environment.catalogOverride { return override }
        return AgentCatalog.discover(environment: environment)
    }

    public func loadHistory() -> [CleanResult] {
        store.loadHistory()
    }

    func displayPath(_ absolutePath: String) -> String {
        let homePath = environment.homeDirectory.path
        if absolutePath == homePath { return "~" }
        if absolutePath.hasPrefix(homePath + "/") {
            return "~/" + String(absolutePath.dropFirst(homePath.count + 1))
        }
        return absolutePath
    }

    /// Locates a `uv` executable: explicit override, then PATH, then common install dirs.
    public static func locateUV(environment: DiskPilotEnvironment) -> URL? {
        if let override = environment.uvExecutableOverride {
            return FileManager.default.isExecutableFile(atPath: override.path) ? override : nil
        }
        var directories: [String] = []
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directories += path.split(separator: ":").map(String.init)
        }
        directories += [
            environment.homeDirectory.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            environment.homeDirectory.appendingPathComponent(".cargo/bin").path,
        ]
        let live = environment.homeDirectory.path == DiskPilotEnvironment.canonicalDirectory(FileManager.default.homeDirectoryForCurrentUser).path
        for directory in directories where directory.hasPrefix("/") && (live || directory.hasPrefix(environment.homeDirectory.path + "/")) {
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent("uv")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    func snapshotProcessState(_ catalog: SourceCatalog) -> ProcessState {
        switch environment.processList.snapshot() {
        case .unavailable(let reason):
            return ProcessState(activeLabelsByAgent: [:], uvProcessLabels: [], unavailableReason: reason)
        case .ok(let processes):
            let selfPID = getpid()
            var labelsByAgent: [String: [String]] = [:]
            var ownerPIDs = [String: Set<Int32>]()
            for agent in catalog.agents {
                var matched: [String] = []
                for process in processes where process.pid != selfPID {
                    let name = process.executableName ?? ""
                    var hit = !name.isEmpty && agent.processExecutables.contains {
                        name == $0 || name.hasPrefix($0 + " Helper")
                    }
                    if !hit && !agent.processArgumentMarkers.isEmpty {
                        hit = agent.processArgumentMarkers.contains { marker in
                            guard !marker.isEmpty else { return false }
                            if !agent.isBot { return process.arguments.contains(marker) }
                            return process.arguments.components(separatedBy: marker).dropFirst().contains {
                                $0.isEmpty || $0.first == "/" || $0.first?.isWhitespace == true
                            }
                        }
                    }
                    if hit {
                        ownerPIDs[agent.id, default: []].insert(process.pid)
                        matched.append(agent.isBot || name.isEmpty ? "pid \(process.pid)" : "\(name)(pid \(process.pid))")
                    }
                }
                if !matched.isEmpty {
                    labelsByAgent[agent.id] = matched.uniqued()
                }
            }
            let uvProcesses = processes.filter { process in
                process.pid != selfPID && ["uv", "uvx"].contains(process.executableName ?? "")
            }
            let uvLabels = uvProcesses.map { "\($0.executableName ?? "uv")(pid \($0.pid))" }
            return ProcessState(
                activeLabelsByAgent: labelsByAgent,
                uvProcessLabels: uvLabels.uniqued(),
                unavailableReason: nil, ownerPIDs: ownerPIDs, uvPIDs: Set(uvProcesses.map(\.pid))
            )
        }
    }

    func ownershipFailure(agent: AgentDefinition, source: SourceDefinition) -> String? {
        guard source.ownerID == agent.id else {
            return "来源 \(source.id) 的 ownerID（\(source.ownerID)）与 Agent（\(agent.id)）不一致"
        }
        guard source.bucket == .agent else {
            return "来源 \(source.id) 不属于 Agent 桶"
        }
        guard PathRules.components(of: source.relativePath) != nil else {
            return "来源 \(source.id) 的路径无效"
        }
        guard agent.ownershipRoots.contains(where: { PathRules.isInsideOrEqual(relativePath: source.relativePath, of: $0) }) else {
            return "来源 \(source.id) 不在 \(agent.displayName) 的专属路径范围内"
        }
        return nil
    }

    func syntheticScan(
        def: SourceDefinition,
        availability: SourceAvailability,
        reason: String,
        nestedParentID: String?
    ) -> SourceScan {
        let path = environment.homeDirectory.appendingPathComponent(def.relativePath, isDirectory: true).path
        return SourceScan(
            id: def.id,
            ownerID: def.ownerID,
            bucket: def.bucket,
            name: def.name,
            kind: def.kind,
            path: path,
            displayPath: def.displayPath,
            attributionBasis: def.attributionBasis,
            status: SourceStatus(availability: availability, reasons: [reason]),
            maintenance: def.maintenance,
            scanError: availability == .nested ? nil : reason,
            nestedParentID: nestedParentID,
            exists: availability == .nested,
            warnings: availability == .nested ? [] : [reason]
        )
    }

    /// A vanished directory has no current measurement or growth baseline.
    func evaluateSource(
        _ def: SourceDefinition,
        agent: AgentDefinition?,
        processState: ProcessState,
        now: Date,
        previous: ScanRecord?,
        claimedInodes: inout Set<FileIdentityKey>,
        budget suppliedBudget: InventoryBudget? = nil,
        overlap: Bool = false
    ) -> SourceScan? {
        let budget = suppliedBudget ?? InventoryBudget(environment.inventoryLimits)
        let home = environment.homeDirectory
        let url = home.appendingPathComponent(def.relativePath, isDirectory: true)
        func unavailable(_ reason: String) -> SourceScan {
            syntheticScan(def: def, availability: .protected, reason: reason, nestedParentID: nil)
        }
        guard !budget.expired else { return unavailable("扫描超时或已取消，用量未知") }
        guard PathRules.components(of: def.relativePath) != nil else { return unavailable("来源路径无效") }
        if let agent, let reason = ownershipFailure(agent: agent, source: def) {
            return unavailable(reason)
        }

        let chain: OpenedDirectoryChain
        switch FileTreeScanner.openChain(home: home, relativePath: def.relativePath) {
        case .failure(.missing): return nil
        case .failure(let error):
            var scan = unavailable(error.reasonText)
            if case .symlinkComponent = error { scan.containsSymlink = true }
            return scan
        case .success(let opened): chain = opened
        }
        defer { chain.close() }
        var root = stat()
        guard fstat(chain.rootFD, &root) == 0 else { return unavailable("无法读取目录状态") }
        var tree = InventoryWalk(root: root, budget: budget)
        // A running app can also have a protected tree. Do not promise
        // that quitting it will make a protected cache removable.
        tree.checkProtectedNames = def.bucket == .agent || def.maintenance == .uvPrune
        tree.measure(fd: chain.rootFD, claimed: &claimedInodes)

        var protected = [String]()
        var busy = [String]()
        var notes = [String]()
        var measurementError = tree.error
        if let error = measurementError { protected.append(error) }
        if tree.containsProtectedName { protected.append("缓存内包含受保护的数据类型") }
        if tree.hasSymlink { protected.append("包含符号链接，未访问链接目标") }
        if tree.hasHardlink { protected.append("包含硬链接，无法确认独立释放量") }
        if tree.hasSpecial { protected.append("包含非常规文件，已拒绝清理") }
        if overlap { protected.append("来源路径与其他来源重叠，已按受保护处理") }
        let maintenance = def.bucket == .shared && def.maintenance == .uvPrune
        var hold: CacheHold?
        var reviewAfter: Date?
        if def.bucket == .unattributed {
            protected.append("缺少可靠归属元数据，不参与清理")
        } else if def.bucket == .shared && !maintenance {
            protected.append("共享缓存不归属任何 Agent，不参与清理")
        } else {
            if processState.unavailableReason != nil {
                protected.append("无法确认进程状态")
            } else if maintenance {
                if !processState.uvProcessLabels.isEmpty { busy.append("uv 正在运行") }
            } else if let agent {
                if processState.activeLabelsByAgent[agent.id]?.isEmpty == false { busy.append("Agent 正在运行") }
            } else {
                protected.append("未归属到已注册 Agent")
            }
            if maintenance {
                if SafetyUV.locate(environment) == nil { protected.append("未找到 uv 可执行文件") }
                notes.append("仅限「一键清理」调用 uv cache prune，可释放空间未知")
            }
            if !protected.isEmpty {
                hold = measurementError != nil || processState.unavailableReason != nil ? .unavailable : .protectedData
            } else if !busy.isEmpty {
                hold = .ownerRunning
            }
            if now.timeIntervalSince(tree.newest) <= max(86_400, environment.minimumAge) {
                if protected.isEmpty && tree.files > 0 {
                    hold = .recent
                    reviewAfter = tree.newest.addingTimeInterval(max(86_400, environment.minimumAge))
                }
                protected.append("最近修改于 \(tree.newest.shortTimestamp)")
            }
            if let lock = tree.newestLock, now.timeIntervalSince(lock) <= max(60, environment.lockFreshness) {
                busy.append("检测到近期锁文件")
                if hold == .recent || protected.isEmpty {
                    hold = .openFile
                    reviewAfter = max(reviewAfter ?? lock, lock.addingTimeInterval(max(60, environment.lockFreshness)))
                }
            }
            if tree.files == 0 && tree.error == nil { protected.append("没有可回收的独立文件") }
        }

        var fingerprint: String?
        if protected.isEmpty && busy.isEmpty {
            // The cleaner owns the manifest format. Only eligible roots need a
            // second, independently verified enumeration and open-file probe.
            if budget.expired {
                protected.append("未完成占用检查")
                hold = .unavailable
            } else {
                let manifest = FileTreeScanner.scan(opened: chain)
                if !manifest.complete || manifest.uniqueFileCount != tree.files ||
                    manifest.uniqueAllocatedBytes != tree.bytes || manifest.directoryCount != tree.directories ||
                    manifest.newestModification != tree.newest || manifest.containsSymlink ||
                    manifest.containsHardlink || manifest.containsSpecialFile {
                    measurementError = "扫描期间内容变化或无法完整复核"
                    protected.append("无法完整复核缓存目录")
                } else if let reason = manifest.blockedReason {
                    protected.append(reason)
                } else {
                    fingerprint = manifest.fingerprint
                }
            }
        }
        // Our own descriptors would otherwise appear in lsof +D.
        chain.close()
        if fingerprint != nil {
            switch budget.expired ? .unavailable("扫描超时") : environment.openFiles.openPaths(under: url) {
            case .none:
                if tree.newestLock != nil { notes.append("锁文件已过期，未检测到占用") }
            case .busy:
                busy.append("文件被进程占用")
                hold = .openFile
            case .unavailable:
                protected.append("无法确认文件占用，已按受保护处理")
                hold = .unavailable
            }
        }

        let availability: SourceAvailability
        if measurementError != nil || overlap { availability = .protected }
        else if !busy.isEmpty { availability = .busy }
        else if !protected.isEmpty { availability = .protected }
        else { availability = maintenance ? .maintenanceOnly : .reclaimable }

        var scan = SourceScan(
            id: def.id, ownerID: def.ownerID, bucket: def.bucket, name: def.name, kind: def.kind,
            path: url.path, displayPath: def.displayPath, attributionBasis: def.attributionBasis,
            fileCount: tree.files, byteCount: tree.bytes, directoryCount: tree.directories,
            duplicateFiles: tree.duplicates, duplicateBytes: tree.duplicateBytes,
            containsSymlink: tree.hasSymlink, containsHardlink: tree.hasHardlink,
            containsSpecialFile: tree.hasSpecial, newestModification: tree.newest,
            status: SourceStatus(availability: availability, reasons: busy + protected, notes: notes),
            fingerprint: fingerprint, maintenance: def.maintenance, scanError: measurementError,
            warnings: measurementError.map { [$0] } ?? []
        )
        if availability == .protected || availability == .busy {
            scan.status.hold = hold ?? (measurementError == nil ? .protectedData : .unavailable)
            scan.status.reviewAfter = reviewAfter
        }
        if scan.measurementComplete, let previous, previous.createdAt <= now,
           let prior = previous.sources[def.id], prior.bytes >= 0, prior.files >= 0 {
            scan.growthBytes = tree.bytes - prior.bytes
            scan.growthBaseline = previous.createdAt
        }
        return scan
    }

    // MARK: Read-only scan

    public func scan(progress: ((ScanProgress) -> Void)? = nil) -> ScanReport {
        scan(persist: true, progress: progress)
    }

    public func scanAsync(persist: Bool = true, progress: (@Sendable (ScanProgress) -> Void)? = nil) async -> ScanReport {
        let task = Task.detached(priority: .utility) { self.scan(persist: persist, progress: progress) }
        return await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }

    /// Pass false for diagnostics that must leave no state on disk.
    public func scan(persist: Bool, progress: ((ScanProgress) -> Void)? = nil) -> ScanReport {
        scan(persist: persist, review: nil, progress: progress)
    }

    func scan(persist: Bool, review: ((ReviewSchedule) -> Void)?, progress: ((ScanProgress) -> Void)?) -> ScanReport {
        scanLock.lock()
        defer { scanLock.unlock() }
        let budget = InventoryBudget(environment.inventoryLimits)
        let startedAt = environment.now()
        let wallStart = ProcessInfo.processInfo.systemUptime
        func unavailableHome() -> ScanReport {
            ScanReport(id: UUID(), createdAt: startedAt,
                       duration: ProcessInfo.processInfo.systemUptime - wallStart,
                       agents: [], shared: [], unattributed: [], unattributedNotes: [],
                       warnings: ["主目录无法验证或已更换，存储用量未知，请重新扫描"],
                       totals: ScanTotals(), recordSaved: false)
        }
        // Keep the original inode pinned, even when discovery finds zero sources.
        let home = environment.homeDirectory
        guard home.isFileURL else { return unavailableHome() }
        let homeFD = open(home.path, InventoryMetadata.directoryFlags)
        guard homeFD >= 0 else { return unavailableHome() }
        defer { Darwin.close(homeFD) }
        var anchor = stat()
        guard fstat(homeFD, &anchor) == 0, anchor.st_mode & S_IFMT == S_IFDIR,
              anchor.st_uid == geteuid() else { return unavailableHome() }
        let identity = FileIdentityKey(device: UInt64(bitPattern: Int64(anchor.st_dev)), inode: UInt64(anchor.st_ino))
        func sameHome() -> Bool {
            var current = stat()
            return fstatat(AT_FDCWD, home.path, &current, AT_SYMLINK_NOFOLLOW_ANY) == 0 &&
                current.st_mode & S_IFMT == S_IFDIR && current.st_dev == anchor.st_dev &&
                current.st_ino == anchor.st_ino && current.st_uid == anchor.st_uid
        }

        let catalog = currentCatalog()
        let processState = snapshotProcessState(catalog)
        let attributes = try? environment.homeDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let caseSensitive = attributes?.volumeSupportsCaseSensitiveNames ?? false

        struct Candidate {
            let def: SourceDefinition
            let agent: AgentDefinition?
            let order: Int
            let components: [String]?

            init(def: SourceDefinition, agent: AgentDefinition?, order: Int) {
                self.def = def
                self.agent = agent
                self.order = order
                components = PathRules.components(of: def.relativePath)
            }

            var priority: Int {
                switch def.bucket {
                case .shared: return 0
                case .unattributed: return 1
                case .agent: return 2
                }
            }
        }
        var candidates: [Candidate] = []
        var order = 0
        for agent in catalog.agents {
            for def in agent.sources {
                candidates.append(Candidate(def: def, agent: agent, order: order))
                order += 1
            }
        }
        for def in catalog.sharedSources {
            candidates.append(Candidate(def: def, agent: nil, order: order))
            order += 1
        }
        for def in catalog.unattributedSources {
            candidates.append(Candidate(def: def, agent: nil, order: order))
            order += 1
        }

        let statePath = InventoryMetadata.physicalPath(store.directory.standardizedFileURL)
        let stateOverlapsSource = candidates.contains { candidate in
            let root = environment.homeDirectory.appendingPathComponent(candidate.def.relativePath, isDirectory: true).path
            return PathRules.isInsideOrEqual(relativePath: caseSensitive ? statePath : statePath.lowercased(),
                                             of: caseSensitive ? root : root.lowercased())
        }
        guard sameHome() else { return unavailableHome() }
        let previous = stateOverlapsSource ? nil : store.loadScanRecords().last

        // Duplicate IDs are invalid: never scan/clean them.
        var countsByID: [String: Int] = [:]
        for candidate in candidates { countsByID[candidate.def.id, default: 0] += 1 }
        var invalidIDs = Set(countsByID.filter { $0.value > 1 }.map { $0.key })

        // The outer source accounts for the tree. Overlap blocks cleanup.
        let sortedForNesting = candidates.sorted { lhs, rhs in
            let dl = lhs.components?.count ?? Int.max
            let dr = rhs.components?.count ?? Int.max
            if dl != dr { return dl < dr }
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.order < rhs.order
        }
        var keptPaths: [String: Candidate] = [:]
        var nestedParent: [String: String] = [:]
        var overlapping = Set<String>()
        var ambiguous = Set<String>()
        for candidate in sortedForNesting {
            let id = candidate.def.id
            if invalidIDs.contains(id) { continue }
            guard let components = candidate.components, components.count <= 64 else {
                invalidIDs.insert(id)
                continue
            }
            var path = ""
            for component in components {
                if !path.isEmpty { path += "/" }
                path += caseSensitive ? component : component.lowercased()
                if let parent = keptPaths[path] {
                    nestedParent[id] = parent.def.id
                    overlapping.insert(parent.def.id)
                    if parent.def.bucket == .agent && (candidate.def.bucket != .agent ||
                        candidate.def.ownerID != parent.def.ownerID) {
                        ambiguous.insert(parent.def.id)
                    }
                    break
                }
            }
            if nestedParent[id] == nil { keptPaths[path] = candidate }
        }

        let total = max(1, candidates.count)
        func report(_ phase: String, _ completed: Int, _ currentPath: String?) {
            let fraction = Double(completed) / Double(total)
            progress?(ScanProgress(phase: phase, completed: completed, total: total, fraction: min(1, fraction), currentPath: currentPath))
        }
        report("正在发现并检查缓存来源…", 0, nil)

        var claimed = Set<FileIdentityKey>()
        var scanned: [String: SourceScan] = [:]
        var warnings = catalog.discoveryWarnings
        var ambiguousSources = [SourceScan]()
        if processState.unavailableReason != nil {
            warnings.append("无法读取进程列表，所有 Agent 来源按受保护处理")
        }

        let candidateByID = Dictionary(candidates.map { ($0.def.id, $0) }, uniquingKeysWith: { first, _ in first })

        // Shared links cannot turn into dedicated agent usage due to catalog order.
        let measurementOrder = sortedForNesting.sorted { $0.priority < $1.priority }
        for (index, candidate) in measurementOrder.enumerated() {
            let def = candidate.def
            let ownerLabel: String
            if let agent = candidate.agent {
                ownerLabel = agent.displayName
            } else if def.bucket == .shared {
                ownerLabel = "共享"
            } else {
                ownerLabel = "未归属"
            }
            report("正在检查 \(ownerLabel) · \(def.name)", index, def.displayPath)
            guard sameHome() else { return unavailableHome() }

            if invalidIDs.contains(def.id) {
                scanned[def.id] = syntheticScan(
                    def: def,
                    availability: .protected,
                    reason: "来源定义无效或 ID 重复，已跳过",
                    nestedParentID: nil
                )
                continue
            }
            if let parentID = nestedParent[def.id] {
                let parentDef = candidateByID[parentID]?.def
                scanned[def.id] = syntheticScan(
                    def: def,
                    availability: .nested,
                    reason: "嵌套于 \(parentDef?.displayPath ?? parentID)（\(parentDef?.name ?? "外层来源")），已合并计数，不单独清理",
                    nestedParentID: parentID
                )
                continue
            }
            guard let scan = evaluateSource(
                def,
                agent: candidate.agent,
                processState: processState,
                now: startedAt,
                previous: previous,
                claimedInodes: &claimed,
                budget: budget,
                overlap: overlapping.contains(def.id)
            ) else {
                continue // directory disappeared after discovery
            }
            if ambiguous.contains(def.id) {
                // Preserve the measured total without naming an owner for a conflicting tree.
                var mixed = scan
                mixed.id = "unattributed.overlap." + def.id
                mixed.ownerID = "unattributed"
                mixed.bucket = .unattributed
                mixed.attributionBasis = "多个归属范围重叠，无法确认独立用量"
                mixed.growthBytes = nil
                mixed.growthBaseline = nil
                ambiguousSources.append(mixed)
                scanned[def.id] = syntheticScan(def: def, availability: .protected,
                    reason: "归属范围重叠，用量合并至未归属", nestedParentID: nil)
            } else {
                scanned[def.id] = scan
            }
        }
        let unknown = scanned.values.filter { $0.scanError != nil }.count
        if unknown > 0 { warnings.append("有 \(unknown) 个来源用量未知或不完整，合计仅包含已读取的条目") }
        report("正在汇总结果…", total, nil)

        let missingIDs = previous?.sources.keys.filter { scanned[$0] == nil } ?? []
        var agentScans: [AgentScan] = []
        for agent in catalog.agents {
            let labels = processState.activeLabelsByAgent[agent.id] ?? []
            let sources = agent.sources.compactMap { scanned[$0.id] }
            // The stable catalog ID namespace avoids storing a second owner map.
            let missing = missingIDs.contains { id in
                if agent.isBot { return id == "orca.bot." + String(agent.id.dropFirst("orca-bot:".count)) + ".cache" }
                return id.hasPrefix(agent.id + ".")
            }
            agentScans.append(AgentScan(
                id: agent.id,
                displayName: agent.displayName,
                symbolName: agent.symbolName,
                isBot: agent.isBot,
                roleLabel: agent.roleLabel,
                parentToolID: agent.parentToolID,
                underlyingTool: agent.underlyingTool,
                providerID: agent.providerID,
                discoveryEvidence: agent.discoveryEvidence,
                exclusionNotes: agent.exclusionNotes,
                isActive: !labels.isEmpty,
                activeProcesses: labels,
                sources: sources,
                priorSourcesMissing: missing ? true : nil
            ))
        }
        let sharedScans = catalog.sharedSources.compactMap { scanned[$0.id] }
        let unattributedScans = catalog.unattributedSources.compactMap { scanned[$0.id] } + ambiguousSources

        var totals = ScanTotals()
        var growthValues: [Int64] = []
        for agent in agentScans {
            totals.agentBytes += agent.totalBytes
            totals.agentReclaimableBytes += agent.reclaimableBytes
            totals.agentReclaimableFiles += agent.reclaimableFiles
            totals.agentBusyBytes += agent.busyBytes
            totals.agentProtectedBytes += agent.protectedBytes
            totals.reclaimableSourceCount += agent.cleanableSourceCount
            if let growth = agent.growthBytes { growthValues.append(growth) }
        }
        for source in sharedScans {
            totals.sharedBytes += source.byteCount
            if source.status.availability == .maintenanceOnly {
                totals.sharedMaintenanceBytes += source.byteCount
                totals.maintenanceSourceCount += 1
            }
        }
        totals.unattributedBytes = unattributedScans.reduce(0) { $0 + $1.byteCount }
        totals.totalCountedBytes = totals.agentBytes + totals.sharedBytes + totals.unattributedBytes
        totals.agentGrowthBytes = growthValues.isEmpty ? nil : growthValues.reduce(0, +)
        totals.generalCleanableBytes = totals.agentReclaimableBytes + totals.sharedMaintenanceBytes

        let reportID = UUID()
        var recordSources: [String: SourceCount] = [:]
        for (id, source) in scanned where source.measurementComplete {
            recordSources[id] = SourceCount(files: source.fileCount, bytes: source.byteCount)
        }
        let record = ScanRecord(id: reportID, createdAt: startedAt, sources: recordSources)
        guard sameHome() else { return unavailableHome() }
        let saved = persist && !stateOverlapsSource && !Task.isCancelled && store.appendScanRecord(record)
        if persist && !saved {
            warnings.append("本次扫描记录未保存，下次将沿用上次已保存的记录")
        }

        review?(ReviewSchedule(processes: processState, catalog: catalog, sources: Array(scanned.values)))
        return ScanReport(
            id: reportID,
            createdAt: startedAt,
            duration: ProcessInfo.processInfo.systemUptime - wallStart,
            agents: agentScans,
            shared: sharedScans,
            unattributed: unattributedScans,
            unattributedNotes: catalog.unattributedNotes,
            warnings: warnings,
            totals: totals,
            recordSaved: saved,
            previousScanAt: previous?.createdAt,
            discoveryNotes: catalog.discoveryNotes,
            homeIdentity: identity
        )
    }
}
