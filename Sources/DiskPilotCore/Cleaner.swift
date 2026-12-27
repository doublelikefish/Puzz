import Foundation
import Darwin

extension DiskPilotEngine {
    /// Both scopes require a recent inventory. Discovery can veto a scanned source, never add one.
    public func clean(
        scope: CleanScope,
        using report: ScanReport?,
        progress: ((CleanProgress) -> Void)? = nil
    ) -> CleanResult {
        let wallStart = Date()
        let start = environment.now()
        let home = environment.homeDirectory
        var record = CleanScopeRecord(kind: "general", agentID: nil, label: "一键清理")
        if case .agent(let id) = scope {
            record = CleanScopeRecord(kind: "agent", agentID: id, label: "仅清理此 Agent")
        }
        let before = DiskSpaceReader.read(at: home)
        func rejected(_ kind: CleanOutcome, _ message: String) -> CleanResult {
            CleanResult(scope: record, startedAt: start, finishedAt: environment.now(), outcome: kind,
                        message: message, bytesRemoved: 0, filesRemoved: 0, diskFreeBefore: before.freeBytes,
                        diskFreeAfter: before.freeBytes, diskTotalBytes: before.totalBytes, outcomes: [],
                        duration: Date().timeIntervalSince(wallStart), maintenanceInvoked: false)
        }

        guard cleanLock.try() else { return rejected(.rejectedBusy, "已有清理任务正在执行") }
        defer { cleanLock.unlock() }
        let homeFD = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard homeFD >= 0 else { return rejected(.failed, "无法打开主目录") }
        defer { Darwin.close(homeFD) }
        var anchor = stat(), users = stat(), volume = statfs()
        guard home.isFileURL, home.path != "/", before.totalBytes > 0,
              fstat(homeFD, &anchor) == 0, anchor.st_uid == geteuid(),
              lstat("/Users", &users) == 0, anchor.st_dev == users.st_dev,
              fstatfs(homeFD, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
            return rejected(.failed, "无法验证主目录归属或本机数据卷")
        }
        guard flock(homeFD, LOCK_EX | LOCK_NB) == 0 else {
            return rejected(errno == EWOULDBLOCK ? .rejectedBusy : .failed, "无法取得独占清理锁")
        }
        let catalog = currentCatalog()
        if case .agent(let id) = scope, let agent = catalog.agent(id) {
            record.label = "仅清理 \(agent.displayName)"
        }
        let plan: SafetyPlan
        do {
            let identity = FileIdentityKey(device: UInt64(bitPattern: Int64(anchor.st_dev)), inode: anchor.st_ino)
            plan = try SafetyPlan(scope: scope, catalog: catalog, report: report,
                                  homeIdentity: identity, environment: environment)
        } catch SafetyPlan.Rejection.stale {
            return rejected(.rejectedStaleScan, "缺少有效的近期扫描，请重新扫描")
        } catch SafetyPlan.Rejection.invalid(let reason) {
            return rejected(.rejectedInvalidScope, "范围校验失败：\(reason)")
        } catch {
            return rejected(.failed, "无法验证清理范围")
        }

        var outcomes: [SourceCleanOutcome] = []
        var steps = plan.items.map { item in
            let source = item.source
            return CleanupStep(id: source.id, owner: item.agent?.displayName ?? "uv",
                               name: source.name, group: .classify(id: source.id, bucket: source.bucket,
                                                                  displayPath: source.displayPath))
        }
        func publish(_ phase: String, path: String? = nil) {
            var state = CleanProgress(phase: phase, completed: outcomes.count, total: steps.count,
                                      fraction: Double(outcomes.count) / Double(max(steps.count, 1)),
                                      currentPath: path)
            state.steps = steps
            progress?(state)
        }
        for (index, item) in plan.items.enumerated() {
            publish("正在复核 \(item.source.name)", path: item.source.displayPath)
            let outcome = execute(item, plan: plan, catalog: catalog, anchor: anchor)
            outcomes.append(outcome)
            steps[index].outcome = outcome.outcome
            steps[index].reason = outcome.reason
        }
        publish("正在完成")
        let files = outcomes.reduce(0) { $0 + $1.filesRemoved }
        let bytes = outcomes.reduce(Int64(0)) { $0 + $1.bytesRemoved }
        let cleaned = outcomes.filter { $0.outcome == .cleaned }.count
        let errors = outcomes.filter { $0.outcome == .error }.count
        let skipped = outcomes.count - cleaned - errors
        let invoked = outcomes.contains { $0.command != nil }
        if files != 0 || invoked {
            _ = DiskSpaceReader.settledFreeBytes(at: home, initial: before.freeBytes, timeout: min(0.8, environment.diskFreeSettleTimeout))
        }
        let after = DiskSpaceReader.read(at: home)
        var kind: CleanOutcome
        var message: String
        if errors != 0 {
            kind = cleaned > 0 || files > 0 ? .completedWithErrors : .failed
            message = "已清理 \(cleaned) 项，跳过 \(skipped) 项，\(errors) 项出错"
        } else if cleaned != 0 {
            kind = .completed
            message = "已完成 \(cleaned) 项清理，跳过 \(skipped) 项"
        } else {
            kind = .noSafeCandidates
            message = "未执行清理：" + (outcomes.first?.reason ?? "没有可安全清理的缓存")
        }
        if after.totalBytes == 0 {
            kind = cleaned > 0 ? .completedWithErrors : .failed
            message += "。磁盘读数不可用，未计算可用空间变化"
        }
        let result = CleanResult(
            scope: record, startedAt: start, finishedAt: environment.now(), outcome: kind,
            message: message, bytesRemoved: bytes, filesRemoved: files, diskFreeBefore: before.freeBytes,
            diskFreeAfter: after.totalBytes == 0 ? before.freeBytes : after.freeBytes,
            diskTotalBytes: before.totalBytes, outcomes: outcomes, duration: Date().timeIntervalSince(wallStart),
            maintenanceInvoked: invoked
        )
        if kind != .noSafeCandidates { _ = store.appendHistory(result) }
        return result
    }

    private func execute(
        _ item: SafetyPlan.Item, plan: SafetyPlan, catalog: SourceCatalog, anchor: stat
    ) -> SourceCleanOutcome {
        let source = item.source
        let home = environment.homeDirectory
        let url = home.appendingPathComponent(source.relativePath)
        var outcome = SourceCleanOutcome(
            id: source.id, ownerID: source.ownerID, name: source.name, displayPath: source.displayPath,
            kind: source.kind, outcome: .skipped, attributionBasis: source.attributionBasis
        )
        func checkScope() throws {
            guard !Task.isCancelled else { throw SafetyStop("操作已取消") }
            let now = environment.now()
            guard plan.createdAt <= now, now <= plan.deadline else { throw SafetyStop("扫描结果已过期") }
            var current = stat()
            guard lstat(home.path, &current) == 0, current.st_dev == anchor.st_dev, current.st_ino == anchor.st_ino,
                  current.st_uid == anchor.st_uid else { throw SafetyStop("主目录已变化", error: true) }
        }
        func checkUse(_ root: URL) throws {
            try checkScope()
            switch environment.openFiles.openPaths(under: root) {
            case .busy: throw SafetyStop("文件或锁正被进程占用")
            case .unavailable: throw SafetyStop("无法确认文件占用，已跳过")
            case .none: break
            }
            let live = AgentCatalog.discover(environment: environment)
            if root.path == url.path {
                guard SafetyPlan.authorized(item, in: live) else { throw SafetyStop("来源或归属已变化") }
            } else if let agent = item.agent {
                guard let fresh = live.agent(agent.id), fresh.discoveryEvidence == agent.discoveryEvidence,
                      fresh.processExecutables == agent.processExecutables,
                      fresh.processArgumentMarkers == agent.processArgumentMarkers else {
                    throw SafetyStop("Agent 注册信息已改变")
                }
            }
            try checkIdle()
        }
        func checkIdle() throws {
            let state = snapshotProcessState(catalog)
            guard state.unavailableReason == nil else { throw SafetyStop("无法确认进程状态，已跳过") }
            if let agent = item.agent {
                if !(state.activeLabelsByAgent[agent.id] ?? []).isEmpty { throw SafetyStop("Agent 正在运行") }
            } else if !state.uvProcessLabels.isEmpty { throw SafetyStop("uv 正在运行") }
            try checkScope()
        }
        do {
            try checkScope()
            guard let expected = item.expected else {
                throw SafetyStop(item.agent == nil ? "扫描中没有匹配的 uv 维护来源" : "来源未列入本次扫描，已跳过")
            }
            let required: SourceAvailability = item.agent == nil ? .maintenanceOnly : .reclaimable
            guard expected.status.availability == required else {
                switch expected.status.availability {
                case .busy: throw SafetyStop("扫描时进程、文件或锁正被占用")
                case .nested: throw SafetyStop("嵌套来源不单独清理")
                default: throw SafetyStop(item.agent == nil ? "扫描时 uv 不可维护" : "扫描时该来源受保护")
                }
            }
            guard expected.exists, expected.scanError == nil, expected.nestedParentID == nil,
                  !expected.containsSymlink, !expected.containsHardlink, !expected.containsSpecialFile,
                  expected.duplicateFiles == 0, expected.fileCount > 0, let fingerprint = expected.fingerprint else {
                throw SafetyStop("扫描结果不完整或包含受保护的条目")
            }
            let chain = try FileTreeScanner.checkedChain(home: home, path: source.relativePath)
            defer { chain.close() }
            let tree = try FileTreeScanner.checkedTree(chain, environment: environment)
            chain.closeRootOnly()
            guard tree.rootDevice == UInt64(bitPattern: Int64(anchor.st_dev)) else { throw SafetyStop("来源不在主目录所在卷") }
            guard fingerprint == tree.fingerprint, expected.fileCount == tree.uniqueFileCount,
                  expected.byteCount == tree.uniqueAllocatedBytes, expected.directoryCount == tree.directoryCount else {
                throw SafetyStop("扫描后缓存内容发生变化")
            }
            if !tree.lockFiles.isEmpty { outcome.notes.append("已检查陈旧锁文件及其占用状态") }

            if item.agent != nil {
                var transaction = SafetyTransaction(environment: environment, path: source.relativePath,
                                                    expected: tree, parent: chain.parentFD, rootName: chain.rootName)
                defer {
                    outcome.bytesRemoved = transaction.result.bytesFreed
                    outcome.filesRemoved = transaction.result.filesDeleted
                    outcome.notes += transaction.notes
                }
                try transaction.run(checkUse: checkUse, checkIdle: checkIdle)
            } else {
                guard let uv = SafetyUV.locate(environment) else { throw SafetyStop("无法验证 uv 可执行文件") }
                try checkUse(url)
                let reopened = try FileTreeScanner.checkedChain(home: home, path: source.relativePath)
                let fresh = try FileTreeScanner.checkedTree(reopened, environment: environment)
                reopened.close()
                guard fresh.fingerprint == tree.fingerprint, uv == SafetyUV.locate(environment) else {
                    throw SafetyStop("uv 缓存或工具路径已变化")
                }
                try checkIdle()
                outcome.command = "uv cache prune"
                let prune = environment.uvPruner.prune(executable: uv, home: home, cacheRoot: url, timeout: 120)
                outcome.toolOutput = prune.timedOut ? "执行超时" : "退出码 \(prune.exitCode)"
                guard case .success(let after) = FileTreeScanner.openChain(home: home, relativePath: source.relativePath) else {
                    throw SafetyStop("无法复核 uv 维护结果", error: true)
                }
                defer { after.close() }
                let measured = FileTreeScanner.scan(opened: after)
                guard measured.complete, measured.blockedReason == nil, measured.rootDevice == tree.rootDevice, measured.rootInode == tree.rootInode,
                      !measured.containsSymlink, !measured.containsHardlink, !measured.containsSpecialFile else {
                    throw SafetyStop("uv 目录身份已变化或测量不完整", error: true)
                }
                outcome.bytesRemoved = max(0, tree.uniqueAllocatedBytes - measured.uniqueAllocatedBytes)
                outcome.filesRemoved = max(0, tree.uniqueFileCount - measured.uniqueFileCount)
                guard prune.succeeded else { throw SafetyStop("uv 维护未成功（\(outcome.toolOutput ?? "")）", error: true) }
            }
            outcome.outcome = .cleaned
        } catch let stop as SafetyStop {
            outcome.outcome = stop.error || outcome.filesRemoved > 0 ? .error : .skipped
            outcome.reason = stop.reason
        } catch {
            outcome.outcome = .error
            outcome.reason = "清理过程中出现异常"
        }
        return outcome
    }
}
