import Combine
import Foundation

/// Shared by the status item, popover and detail window. All destructive work
/// goes through the two explicit actions below and the engine's typed scopes.
@MainActor
public final class AppModel: ObservableObject {
    public let environment: DiskPilotEnvironment
    private let engine: DiskPilotEngine
    private let defaults: UserDefaults?
    private static let preferenceKey = "DiskPilot.preferences.v1"
    private static let languageKey = "DiskPilot.language.v1"
    @Published public var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            PilotLanguage.select(language)
            if language == .system { defaults?.removeObject(forKey: Self.languageKey) }
            else { defaults?.set(language.rawValue, forKey: Self.languageKey) }
            if let scanErrorKey { scanError = tr(scanErrorKey) }
        }
    }
    @Published private var settings: PilotPreferences
    @Published public private(set) var receipt: CleanupReceipt?
    @Published public private(set) var survey: SpaceSurvey?
    @Published public private(set) var surveying = false
    private var surveyTask: Task<Void, Never>?
    @Published public private(set) var storageDiscovery: StorageDiscovery?
    @Published public private(set) var discoveringStorage = false
    @Published public private(set) var selectedFolder: SpaceSurvey.Entry?
    @Published public private(set) var folderCheckFailed = false
    private var discoveryTask: Task<Void, Never>?
    private var discoveryEnabled = true

    public var preferences: PilotPreferences {
        get { settings }
        set {
            guard !isCleaning, settings != newValue else { return }
            settings = newValue
            if let data = try? JSONEncoder().encode(newValue) {
                defaults?.set(data, forKey: Self.preferenceKey)
            }
        }
    }

    public var categoryUsage: [CategoryUsage] {
        let sources = report?.allSources ?? []
        return CacheGroup.allCases.map { CategoryUsage(group: $0, sources: sources, preferences: settings) }
    }

    public var cacheReview: CacheReview { CacheReview(report: report, preferences: settings) }

    public var showsHeldUsage: Bool {
        guard !isWorking, !surveying, receipt == nil, verificationIssue == nil,
              !estimate.canRun else { return false }
        return cacheReview.total > 0
    }

    public var estimate: CleanupEstimate { CleanupEstimate(report, preferences: settings) }

    private func incomplete(_ source: SourceScan, for scope: CleanScope) -> Bool {
        guard settings.includes(source, for: scope), source.status.availability != .nested else { return false }
        return CacheDecision.assess(source, preferences: settings, scope: scope) == .incomplete
    }

    public var unverifiedSources: [SourceScan] {
        guard let report, report.homeIdentity != nil else { return [] }
        return report.allSources.filter { incomplete($0, for: .general) }
    }

    public var incompleteGroups: Set<CacheGroup> {
        Set(unverifiedSources.map { CacheGroup.group(of: $0) })
    }

    /// An explicit choice on a partial ticket. Callers cannot supply paths or invent source IDs.
    public struct VerifiedSelection: Equatable, Sendable {
        fileprivate let reportID: UUID
        fileprivate let preferences: PilotPreferences
    }

    public var verifiedSelection: VerifiedSelection? {
        guard !isWorking, !surveying, scanError == nil, receipt == nil,
              let report, !unverifiedSources.isEmpty, estimate.total > 0 else { return nil }
        return VerifiedSelection(reportID: report.id, preferences: settings)
    }

    /// Reserve the one-line menu hint for substantial measurements.
    public var additionalStorageHint: String? {
        guard !isWorking, !surveying, receipt == nil, verificationIssue == nil,
              !estimate.maintenanceAvailable, let result = storageDiscovery,
              result.observedBytes >= 100_000_000 else { return nil }
        let size = ByteText.compact(result.observedBytes)
        return result.incomplete ? tr("至少 %@", size) : size
    }

    public func dismissReceipt(id: UUID? = nil) {
        guard id == nil || receipt?.id == id else { return }
        receipt = nil
    }

    // Independent observations have no place in a ScanReport or a cleanup plan.
    private func cancelDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = nil
        discoveringStorage = false
    }

    private func discoverStorage(after snapshot: ScanReport) {
        guard discoveryEnabled, !isCleaning, snapshot.homeIdentity != nil else { return }
        let home = environment.homeDirectory
        let limits = environment.inventoryLimits
        let locations = environment.discoveryLocations
        discoveringStorage = true
        let worker = Task.detached(priority: .background) {
            StorageDiscovery.inspect(home: home, report: snapshot, locations: locations, limits: limits)
        }
        discoveryTask = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation: { await worker.value },
                                                           onCancel: { worker.cancel() })
            guard !Task.isCancelled, let self, self.report?.id == snapshot.id else { return }
            self.storageDiscovery = result
            self.discoveringStorage = false
            self.discoveryTask = nil
        }
    }

    public func inspectFolder(_ folder: URL) {
        guard !surveying, !isWorking else { return }
        surveying = true
        selectedFolder = nil
        folderCheckFailed = false
        let home = environment.homeDirectory
        let limits = environment.inventoryLimits
        let work = Task.detached(priority: .utility) {
            StorageDiscovery.measureFolder(folder, home: home, limits: limits)
        }
        surveyTask = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation: { await work.value },
                                                           onCancel: { work.cancel() })
            guard let self else { return }
            if !Task.isCancelled {
                self.selectedFolder = result
                self.folderCheckFailed = result == nil
            }
            self.surveyTask = nil
            self.surveying = false
        }
    }

    public func surveyHome() {
        guard !surveying, !isWorking else { return }
        surveying = true
        let home = environment.homeDirectory
        let limits = environment.inventoryLimits
        let work = Task.detached(priority: .utility) {
            SpaceSurvey.measure(home: home, limits: limits)
        }
        surveyTask = Task { [weak self] in
            let result = await withTaskCancellationHandler(operation: { await work.value },
                                                          onCancel: { work.cancel() })
            guard let self else { return }
            if !Task.isCancelled { self.survey = result }
            self.surveyTask = nil
            self.surveying = false
        }
    }

    public func cancelSurvey() { surveyTask?.cancel() }

    @Published public private(set) var disk: DiskSpace
    @Published public private(set) var report: ScanReport?
    @Published public private(set) var isRefreshing = false
    @Published public private(set) var isScanning = false
    @Published public private(set) var scanProgress: ScanProgress?
    @Published public private(set) var isCleaning = false
    @Published public private(set) var cleanProgress: CleanProgress?
    @Published public private(set) var lastResult: CleanResult?
    @Published public private(set) var history: [CleanResult] = []
    @Published public private(set) var scanError: String?
    private var scanErrorKey: String? {
        didSet { scanError = scanErrorKey.map { tr($0) } }
    }
    @Published public private(set) var started = false

    private var scanTask: Task<ScanReport?, Never>?
    private var monitorTask: Task<Void, Never>?
    private var reviewSchedule = ReviewSchedule()
    private var reviewPending = false
    private var panelVisible = false
    private var reviewTask: Task<Void, Never>?
    private var scanID: UUID?
    private var cleanID: UUID?

    public init(environment: DiskPilotEnvironment = .live(), defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let initial = defaults?.string(forKey: Self.languageKey).flatMap(AppLanguage.init(rawValue:)) ?? .system
        language = initial
        PilotLanguage.select(initial)
        if let data = defaults?.data(forKey: Self.preferenceKey) {
            var blocked = PilotPreferences()
            blocked.excludedGroups = Set(CacheGroup.allCases)
            blocked.includeTemporary = false
            settings = (try? JSONDecoder().decode(PilotPreferences.self, from: data)) ?? blocked
        } else {
            settings = PilotPreferences()
        }
        self.environment = environment
        engine = DiskPilotEngine(environment: environment)
        disk = DiskSpaceReader.read(at: environment.homeDirectory)
        history = engine.loadHistory()
        lastResult = history.first
    }

    deinit {
        monitorTask?.cancel()
        reviewTask?.cancel()
        surveyTask?.cancel()
        discoveryTask?.cancel()
    }

    public func start() {
        guard !started else { return }
        started = true
        discoveryEnabled = true
        refreshDisk()
        startMonitor()
        if !isCleaning { _ = beginScan() }
    }

    public func stop() {
        started = false
        panelVisible = false
        reviewPending = false
        reviewTask?.cancel()
        reviewTask = nil
        reviewSchedule = ReviewSchedule()
        discoveryEnabled = false
        cancelDiscovery()
        cancelSurvey()
        monitorTask?.cancel()
        monitorTask = nil
        // A synchronous engine walk cannot be cancelled safely. Keep its slot
        // until it finishes so a restart cannot race the persisted baseline.
    }

    public func startMonitor(intervalNanoseconds: UInt64? = nil) {
        guard monitorTask == nil else { return }
        let interval = max(1_000_000, intervalNanoseconds ?? 15_000_000_000)
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: interval) } catch { return }
                guard !Task.isCancelled, let self else { return }
                self.refreshDisk()
                self.reviewIfNeeded()
            }
        }
    }

    /// Workspace events are hints. Only a new inventory can change eligibility.
    public func applicationActivityChanged(pid: Int32, launchedName: String? = nil) {
        guard started else { return }
        if let launchedName {
            guard reviewSchedule.launchNames.contains(launchedName) else { return }
        } else {
            guard reviewSchedule.owners.contains(where: { $0.contains(pid) }) else { return }
        }
        requestReview()
    }

    public func didWake() {
        guard started else { return }
        refreshDisk()
        requestReview()
    }

    private func requestReview() {
        reviewPending = true
        guard reviewTask == nil else { return }
        reviewTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.reviewTask = nil
            self.reviewIfNeeded()
        }
    }

    public func panelWillOpen() {
        panelVisible = true
        reviewIfNeeded()
    }

    public func panelDidClose() { panelVisible = false }

    func reviewIfNeeded(exited: (Int32) -> Bool = ReviewSchedule.exited) {
        guard started, !isWorking, !surveying, receipt == nil, scanError == nil,
              report != nil else { return }
        if panelVisible, let report, !current(report) { reviewPending = true }
        guard reviewPending || reviewSchedule.isDue(at: environment.now(), exited: exited) else { return }
        _ = beginScan(persist: false)
    }

    public func refreshDisk() {
        disk = DiskSpaceReader.read(at: environment.homeDirectory)
    }

    public var menuBarText: String {
        if isCleaning {
            if isScanning { return tr("检查中") }
            if let percentage = cleanProgress?.percentage {
                return tr("清理 %@", (Double(percentage) / 100).formatted(.percent.precision(.fractionLength(0))))
            }
            return tr("清理中")
        }
        switch settings.reading {
        case .icon: return ""
        case .available: return disk.totalBytes > 0 ? ByteText.compact(disk.freeBytes) : "—"
        case .estimate:
            guard !isScanning, let report, report.homeIdentity != nil, scanError == nil else { return "—" }
            if !unverifiedSources.isEmpty {
                return estimate.total > 0 ? tr("至少 %@", ByteText.compact(estimate.total)) : tr("统计不完整")
            }
            if estimate.total == 0 && estimate.maintenanceAvailable { return tr("可维护") }
            return tr("可清理 ") + ByteText.compact(estimate.total)
        }
    }

    public func agent(_ id: String) -> AgentScan? { report?.agent(id) }

    public var isWorking: Bool { isScanning || isCleaning || isRefreshing }

    public var verificationIssue: String? {
        if let scanError { return scanError }
        guard let report else { return tr("尚未完成检查") }
        return planIssueKey(for: .general, in: report).map { tr($0) }
    }

    public var generalCleanDisabledReason: String? {
        if isCleaning { return tr("正在清理，请稍候") }
        if isScanning { return tr("正在扫描，请稍候") }
        if surveying { return tr("正在统计空间占用") }
        if let reason = verificationIssue { return reason }
        guard estimate.canRun else { return tr("暂无可安全清理的缓存") }
        return nil
    }

    public func agentCleanDisabledReason(_ id: String) -> String? {
        if isCleaning { return tr("正在清理，请稍候") }
        if isScanning { return tr("正在扫描，请稍候") }
        if surveying { return tr("正在统计空间占用") }
        guard let report, let agent = report.agent(id) else { return tr("未找到此 Agent，请重新扫描") }
        if let reason = planIssueKey(for: .agent(id), in: report) { return tr(reason) }
        if let reason = agent.actionDisabledReason { return localizedDetail(reason) }
        return CleanupEstimate(report, preferences: settings, scope: .agent(id)).canRun
            ? nil : tr("当前设置已排除这些临时文件")
    }

    public var historySaveFailed: Bool {
        guard let lastResult, [.completed, .completedWithErrors, .failed].contains(lastResult.outcome) else {
            return false
        }
        return !history.contains { $0.id == lastResult.id }
    }

    @discardableResult
    public func scan() async -> ScanReport? {
        if isCleaning || surveying { return report }
        dismissReceipt()
        return await beginScan().value
    }

    private func beginScan(persist: Bool = true) -> Task<ScanReport?, Never> {
        if let scanTask { return scanTask }
        reviewPending = false
        cancelDiscovery()
        storageDiscovery = nil
        let id = UUID()
        scanID = id
        isScanning = true
        scanErrorKey = nil
        scanProgress = ScanProgress(
            phase: "正在查找缓存来源…", completed: 0, total: 0, fraction: 0
        )
        let engine = self.engine
        let task = Task { [weak self] () -> ScanReport? in
            let (snapshot, saved, schedule) = await Task.detached(priority: .userInitiated) { [weak self] in
                var schedule = ReviewSchedule()
                let snapshot = engine.scan(persist: persist, review: { schedule = $0 }) { progress in
                    DispatchQueue.main.async { [weak self] in
                        guard self?.scanID == id else { return }
                        self?.scanProgress = progress
                    }
                }
                return (snapshot, engine.loadHistory(), schedule)
            }.value
            guard let self else { return snapshot }
            self.scanID = nil
            self.reviewSchedule = schedule
            self.report = snapshot
            self.history = saved
            self.refreshDisk()
            self.scanProgress = nil
            self.scanTask = nil
            self.isScanning = false
            self.discoverStorage(after: snapshot)
            return snapshot
        }
        scanTask = task
        return task
    }

    // Capture the displayed plan before dispatching an asynchronous click.
    public var displayedSelection: VerifiedSelection? {
        report.map { VerifiedSelection(reportID: $0.id, preferences: settings) }
    }

    @discardableResult
    public func runGeneralClean(ifShowing selection: VerifiedSelection) async -> CleanResult? {
        guard selection == displayedSelection, generalCleanDisabledReason == nil else { return nil }
        return await clean(.general)
    }

    @discardableResult
    public func cleanAgent(_ id: String, ifShowing selection: VerifiedSelection) async -> CleanResult? {
        guard selection == displayedSelection, agentCleanDisabledReason(id) == nil else { return nil }
        return await clean(.agent(id))
    }

    @discardableResult
    public func runGeneralClean() async -> CleanResult? {
        await clean(.general)
    }

    @discardableResult
    public func cleanAgent(_ agentID: String) async -> CleanResult? {
        await clean(.agent(agentID))
    }

    private func current(_ plan: ScanReport) -> Bool {
        let age = environment.now().timeIntervalSince(plan.createdAt)
        return age.isFinite && age >= 0 && age <= min(90, environment.maxPlanAge)
    }

    private func planIssueKey(for scope: CleanScope, in plan: ScanReport) -> String? {
        guard plan.homeIdentity != nil else { return "无法核实主目录，请重新检查" }
        let needsCheck = { (source: SourceScan) in self.incomplete(source, for: scope) }
        switch scope {
        case .agent(let id):
            guard let agent = plan.agent(id) else { return "未找到所选 Agent，已停止清理" }
            if agent.sources.contains(where: needsCheck) {
                return "此 Agent 的专属来源未完整扫描，请重新扫描"
            }
        case .general:
            if plan.agents.contains(where: { $0.sources.contains(where: needsCheck) }) ||
                plan.shared.contains(where: { $0.maintenance == .uvPrune && needsCheck($0) }) {
                return "可清理范围内有来源未完整扫描，请重新扫描"
            }
        }
        return nil
    }

    /// Freeze only the dedicated, eligible rows behind the displayed byte count.
    /// A later scan may veto them but cannot authorize another row or a different tree.
    @discardableResult
    public func runGeneralClean(verifiedOnly choice: VerifiedSelection) async -> CleanResult? {
        guard choice == verifiedSelection, let report else { return nil }
        return await clean(.general, ticket: report)
    }

    private func verifiedPlan(_ plan: ScanReport, matching ticket: ScanReport) -> ScanReport? {
        func eligible(_ source: SourceScan) -> Bool {
            CacheDecision.assess(source, preferences: settings, scope: .general) == .clean
        }
        let selected = ticket.agents.flatMap(\.sources).filter(eligible)
        let ids = Set(selected.map(\.id))
        guard !selected.isEmpty, ids.count == selected.count else { return nil }
        var subset = plan
        subset.shared.removeAll()
        subset.unattributed.removeAll()
        for index in subset.agents.indices {
            subset.agents[index].sources.removeAll { !ids.contains($0.id) }
        }
        let refreshed = subset.agents.flatMap(\.sources)
        guard refreshed.count == selected.count, Set(refreshed.map(\.id)) == ids else { return nil }
        for source in selected {
            guard let owner = ticket.agent(source.ownerID), let current = subset.agent(source.ownerID),
                  current.isBot == owner.isBot, current.discoveryEvidence == owner.discoveryEvidence,
                  let entry = current.sources.first(where: { $0.id == source.id }), eligible(entry),
                  entry.ownerID == source.ownerID, entry.kind == source.kind,
                  entry.path.utf8.elementsEqual(source.path.utf8),
                  entry.byteCount == source.byteCount, entry.fileCount == source.fileCount,
                  entry.fingerprint == source.fingerprint else { return nil }
        }
        return subset
    }

    private func clean(_ scope: CleanScope, ticket: ScanReport? = nil) async -> CleanResult? {
        guard !isWorking, !surveying else { return nil }
        cancelDiscovery()
        let capturedSettings = settings
        let displayed = report
        let originalHome = displayed?.homeIdentity
        receipt = nil
        isCleaning = true
        scanErrorKey = nil
        var finished = false
        defer {
            if !finished {
                cleanID = nil
                cleanProgress = nil
                isCleaning = false
            }
        }

        let original: AgentScan?
        switch scope {
        case .general: original = nil
        case .agent(let id): original = agent(id)
        }
        let candidate: ScanReport?
        if let report, current(report), ticket != nil || planIssueKey(for: scope, in: report) == nil {
            candidate = report
        } else {
            candidate = await beginScan().value
        }
        guard !Task.isCancelled, var plan = candidate, current(plan) else {
            scanErrorKey = "未能取得有效的近期扫描，已停止清理"
            return nil
        }
        if let originalHome, originalHome != plan.homeIdentity {
            scanErrorKey = "主目录已改变，未执行清理"
            return nil
        }
        if let ticket {
            guard let subset = verifiedPlan(plan, matching: ticket) else {
                scanErrorKey = "扫描期间内容变化或无法完整复核"
                return nil
            }
            plan = subset
        }
        if let issue = planIssueKey(for: scope, in: plan) {
            scanErrorKey = issue
            return nil
        }
        if let original, let selected = plan.agent(original.id),
           original.isBot != selected.isBot || original.discoveryEvidence != selected.discoveryEvidence {
            scanErrorKey = "所选 Agent 的归属信息已变化，请核实后再清理"
            return nil
        }

        if let displayed, ticket == nil, displayed.id != plan.id {
            guard let narrowed = capturedSettings.intersecting(plan, with: displayed, for: scope) else {
                scanErrorKey = "扫描期间内容变化或无法完整复核"
                return nil
            }
            plan = narrowed
        }
        let filtered = capturedSettings.restricting(plan, for: scope)
        let id = UUID()
        cleanID = id
        cleanProgress = CleanProgress(phase: "正在校验清理范围…", completed: 0, total: 0, fraction: 0)
        let engine = self.engine
        let (result, saved) = await Task.detached(priority: .userInitiated) { [weak self] in
            let result = engine.clean(scope: scope, using: filtered) { progress in
                DispatchQueue.main.async { [weak self] in
                    guard self?.cleanID == id else { return }
                    self?.cleanProgress = progress
                }
            }
            return (result, engine.loadHistory())
        }.value
        cleanID = nil
        history = saved
        lastResult = result
        // Release mutation state before showing Done. The independent scan
        // below still blocks new actions until the fresh report is published.
        cleanProgress = nil
        isCleaning = false
        finished = true
        refreshDisk()
        let strip = CleanupEstimate(plan, preferences: capturedSettings, scope: scope, result: result)
        receipt = CleanupReceipt(result: result, strip: strip, presentedAt: Date())
        if result.outcome != .rejectedInvalidScope {
            isRefreshing = true
            defer { isRefreshing = false }
            _ = await beginScan().value
        }
        return result
    }
}
