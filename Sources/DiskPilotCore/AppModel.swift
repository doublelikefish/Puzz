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

    public var estimate: CleanupEstimate { CleanupEstimate(report, preferences: settings) }

    public func dismissReceipt(id: UUID? = nil) {
        guard id == nil || receipt?.id == id else { return }
        receipt = nil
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

    deinit { monitorTask?.cancel(); surveyTask?.cancel() }

    public func start() {
        guard !started else { return }
        started = true
        refreshDisk()
        startMonitor()
        if !isCleaning { _ = beginScan() }
    }

    public func stop() {
        started = false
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
            }
        }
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
            guard !isScanning, let report, planIssueKey(for: .general, in: report) == nil else { return "—" }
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

    private func beginScan() -> Task<ScanReport?, Never> {
        if let scanTask { return scanTask }
        let id = UUID()
        scanID = id
        isScanning = true
        scanErrorKey = nil
        scanProgress = ScanProgress(
            phase: "正在查找缓存来源…", completed: 0, total: 0, fraction: 0
        )
        let engine = self.engine
        let task = Task { [weak self] () -> ScanReport? in
            let (snapshot, saved) = await Task.detached(priority: .userInitiated) { [weak self] in
                let snapshot = engine.scan(persist: true) { progress in
                    DispatchQueue.main.async { [weak self] in
                        guard self?.scanID == id else { return }
                        self?.scanProgress = progress
                    }
                }
                return (snapshot, engine.loadHistory())
            }.value
            guard let self else { return snapshot }
            self.scanID = nil
            self.report = snapshot
            self.history = saved
            self.refreshDisk()
            self.scanProgress = nil
            self.scanTask = nil
            self.isScanning = false
            return snapshot
        }
        scanTask = task
        return task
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
        func incomplete(_ source: SourceScan) -> Bool {
            if !settings.includes(source, for: scope) { return false }
            if source.status.availability == .nested { return false }
            return !source.measurementComplete ||
                (source.status.eligibleForGeneralClean && source.fingerprint == nil)
        }

        switch scope {
        case .agent(let id):
            guard let agent = plan.agent(id) else { return "未找到所选 Agent，已停止清理" }
            if agent.sources.contains(where: incomplete) {
                return "此 Agent 的专属来源未完整扫描，请重新扫描"
            }
        case .general:
            if plan.agents.contains(where: { $0.sources.contains(where: incomplete) }) ||
                plan.shared.contains(where: { $0.maintenance == .uvPrune && incomplete($0) }) {
                return "可清理范围内有来源未完整扫描，请重新扫描"
            }
        }
        return nil
    }

    private func clean(_ scope: CleanScope) async -> CleanResult? {
        guard !isWorking, !surveying else { return nil }
        let capturedSettings = settings
        let originalHome = report?.homeIdentity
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
        let plan: ScanReport?
        if let report, current(report), planIssueKey(for: scope, in: report) == nil {
            plan = report
        } else {
            plan = await beginScan().value
        }
        guard !Task.isCancelled, let plan, current(plan) else {
            scanErrorKey = "未能取得有效的近期扫描，已停止清理"
            return nil
        }
        if let originalHome, originalHome != plan.homeIdentity {
            scanErrorKey = "主目录已改变，未执行清理"
            return nil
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
