import AppKit
import DiskPilotCore
import SwiftUI

struct DetailView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var navigation: Navigation
    @State private var visited: Set<Destination> = []

    @State private var providers: OrcaProviders?
    @State private var loadingProviders = false

    var body: some View {
        GeometryReader { proxy in
            content
                .frame(width: ControlLayout.contentWidth(for: proxy.size.width), height: proxy.size.height)
                .frame(maxWidth: .infinity)
        }
        .environment(\.locale, model.language.locale)
        .environment(\.layoutDirection, model.language.rightToLeft ? .rightToLeft : .leftToRight)
        .id(model.language)
        .task(id: navigation.destination == .agents ? model.report?.createdAt : nil) {
            guard navigation.destination == .agents, model.report != nil,
                  navigation.canReadOrca else { return }
            loadingProviders = true
            let query = Task.detached(priority: .utility) { OrcaProviders.local() }
            let result = await withTaskCancellationHandler(operation: { await query.value },
                                                           onCancel: { query.cancel() })
            guard !Task.isCancelled else { return }
            providers = result
            loadingProviders = false
        }
        .frame(minWidth: 530, minHeight: 380)
    }

    private var content: some View {
        VStack(spacing: 0) {
            sectionLinks
            if navigation.destination.isCategory {
                Picker(tr("缓存分类"), selection: $navigation.destination) {
                    ForEach(Destination.categories) { category in
                        Text(category.title).tag(category)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("details.tabs")
                .sectionPickerLayout()
            }

            if navigation.destination.isCategory || navigation.destination == .safety {
                HStack {
                    Button { navigation.show(.overview) } label: {
                        Label(tr("返回空间占用"), systemImage: "chevron.backward")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("details.back")
                    Spacer()
                    if navigation.destination.isCategory { refresh }
                }
                .padding(.bottom, 10)
            }

            if navigation.destination == .settings || navigation.destination == .history {
                EmptyView()
            } else if navigation.destination == .agents && model.preferences.theme == .thermal &&
                (model.isCleaning || model.receipt?.result.scope.agentID != nil) {
                agentTicket
            } else if model.isWorking && !model.isRefreshing {
                HStack {
                    WorkStatus(model: model)
                    if let percent = model.cleanProgress?.percentage {
                        Button {
                            navigation.destination = .progress
                        } label: {
                            Label((Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))),
                                  systemImage: "list.bullet")
                        }.help(tr("查看逐项进度"))
                    }
                }.padding(.bottom, 12)
            } else if let error = model.scanError {
                Label(error, systemImage: "info.circle").padding(.bottom, 12)
            } else if let receipt = model.receipt, navigation.destination != .history && navigation.destination != .progress {
                Button {
                    navigation.destination = .history
                } label: {
                    Label(tr("%@ · 已移除 %@ · 查看结果", receipt.result.statusLabel, ByteText.format(receipt.result.bytesRemoved)),
                          systemImage: "clock.arrow.circlepath")
                }.buttonStyle(.link).padding(.bottom, 12)
            }
            if navigation.destination != .settings { Divider() }
            ZStack {
                ForEach(Destination.allCases) { target in
                    let selected = navigation.destination == target
                    if selected || visited.contains(target) {
                        Group {
                            if target == .settings {
                                PreferencesView(model: model)
                            } else { page(target) }
                        }
                        .opacity(selected ? 1 : 0)
                        .allowsHitTesting(selected)
                        .disabled(!selected)
                        .accessibilityHidden(!selected)
                        .onAppear { visited.insert(target) }
                    }
                }
            }
        }
    }

    private var refresh: some View {
        Button { Task { await model.scan() } } label: {
            Label(tr("重新检查"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
        }
        .disabled(model.isWorking || model.surveying)
        .help(tr("重新检查（⌘R）"))
        .accessibilityIdentifier("details.refresh")
    }

    private var selectedSection: Destination {
        switch navigation.destination {
        case .history, .progress: return .history
        case .settings: return .settings
        default: return .overview
        }
    }

    private var sectionLinks: some View {
        HStack(spacing: 0) {
            sectionButton(.overview, symbol: "internaldrive", id: "settings.details")
            sectionButton(.history, symbol: "clock.arrow.circlepath", id: "details.history")
            sectionButton(.settings, symbol: "gearshape", id: "details.settings")
                .keyboardShortcut(",")
        }
        .frame(height: 58)
    }

    private func sectionButton(_ target: Destination, symbol: String, id: String) -> some View {
        let selected = selectedSection == target
        return Button {
            if target == .overview {
                if selected { navigation.show(.overview) }
                else { navigation.returnToStorage() }
            } else { navigation.show(target) }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .font(.system(size: 17, weight: .medium))
                    .frame(height: 20)
                Text(target.title).font(.callout).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(target.title)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.accentColor : Color.primary)
        .fontWeight(selected ? .semibold : .regular)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(target == .settings ? tr("设置（⌘,）") : target.title)
    }

    private func page(_ destination: Destination) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                switch destination {
                case .overview: overview
                case .agents, .apps, .shared:
                    if let report = model.report {
                        Inventory(model: model, report: report, destination: destination,
                                  providers: providers, loadingProviders: loadingProviders)
                    } else {
                        Text(model.isScanning ? tr("正在检查缓存…") : tr("请先重新检查")).foregroundStyle(.secondary)
                    }
                case .progress:
                    if let progress = model.cleanProgress {
                        LiveProgress(progress: progress)
                    } else { History(model: model) }
                case .history: History(model: model)
                case .safety:
                    Text(Destination.safety.title).font(.title2.bold())
                    SafetyNotes()
                case .settings: EmptyView()
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14)
        }
    }

    private var agentTicket: some View {
        Button {
            navigation.destination = model.isCleaning ? .progress : .history
        } label: {
            CacheTicket(thermal: true, light: model.printerLight, event: model.printEvent,
                        motion: model.preferences.showParticles,
                        appearance: model.preferences.printerAppearance) {
                if let receipt = model.receipt {
                    VStack(spacing: 6) {
                        if receipt.strip.removed > 0 {
                            CacheStrip(estimate: Allocation(receipt.strip), receiptDate: receipt.presentedAt,
                                       motion: model.preferences.showParticles, theme: .thermal).printRow()
                        }
                        Text(localizedDetail(receipt.result.scope.label)).fontWeight(.semibold)
                            .thermalInk(1).printRow()
                        Label(tr("%@ · 已移除 %@ · 查看结果", receipt.result.statusLabel,
                                 ByteText.format(receipt.result.bytesRemoved)), systemImage: "chevron.forward.circle")
                            .printRow()
                    }
                    .font(.callout).frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 8) {
                        if let progress = model.cleanProgress, progress.percentage != nil {
                            PrintedProgress(progress: progress, motion: model.preferences.showParticles)
                        } else {
                            Text(tr("正在检查缓存…")).frame(maxWidth: .infinity)
                        }
                        PrintedWorkBar(model: model).printRow()
                    }
                }
            }
        }
        .buttonStyle(.plain).frame(maxWidth: 340).padding(.bottom, 14)
        .disabled(model.isCleaning && model.cleanProgress?.percentage == nil)
        .accessibilityHint(model.isCleaning ? tr("查看逐项进度") : tr("查看清理记录和跳过原因"))
    }

    private var overview: some View {
        Group {
            HStack(alignment: .firstTextBaseline) {
                if model.disk.totalBytes > 0 {
                    Text(tr("可用 %@", ByteText.format(model.disk.freeBytes))).font(.title2.bold())
                    Spacer()
                    Text(tr("共 %@", ByteText.format(model.disk.totalBytes))).foregroundStyle(.secondary)
                } else {
                    Text(tr("可用空间暂时未知")).foregroundStyle(.secondary)
                    Spacer()
                }
                refresh
            }
            if model.disk.totalBytes > 0 {
                ProgressView(value: model.disk.usedFraction)
                    .accessibilityLabel(tr("已用空间"))
                    .accessibilityValue(ByteText.format(model.disk.usedBytes))
            }
            ForEach(CacheGroup.allCases) { group in
                let size = model.estimate.segments.first { $0.group == group }?.bytes ?? 0
                route(group.destination, color: group.tint,
                      value: estimatedLabel(group, bytes: size), symbol: group.symbol)
            }
            if !model.isWorking, !model.unverifiedSources.isEmpty {
                unverifiedDetails
            }
            if !model.isWorking, model.report?.homeIdentity != nil, model.cacheReview.total > 0 {
                Divider()
                CacheReviewList(model: model)
            }
            Divider()
            AdditionalStorageView(model: model)
            SurveyView(model: model)
            Divider()
            route(.safety, value: "", symbol: "checkmark.shield")
            if let report = model.report {
                Text(tr("上次检查 %@", report.createdAt.shortTimestamp)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var unverifiedDetails: some View {
        let sources = model.unverifiedSources
        return VStack(alignment: .leading, spacing: 10) {
            Label(tr("未核实的来源（%@）", sources.count), systemImage: "info.circle").font(.headline)
            ForEach(sources) { source in
                let owner = model.agent(source.ownerID)?.displayName ?? CacheGroup.group(of: source).title
                let title = SourcePresentation.title(id: source.id, original: source.name)
                DisclosureGroup {
                    Text(source.displayPath).font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(owner + " · " + title).fontWeight(.medium)
                        Text(localizedDetail(source.scanError ?? "扫描期间内容变化或无法完整复核"))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }.padding(.vertical, 8).accessibilityIdentifier("details.unverified")
    }

    private func estimatedLabel(_ group: CacheGroup, bytes: Int64) -> String {
        if model.preferences.excludedGroups.contains(group) { return tr("已排除") }
        if model.isScanning || model.scanError != nil || model.report?.homeIdentity == nil { return tr("待确认") }
        if model.incompleteGroups.contains(group) {
            return bytes > 0 ? tr("至少 %@", ByteText.format(bytes)) : tr("统计不完整")
        }
        if bytes == 0, let reason = model.cacheReview.primaryHold(for: group) {
            return reason.title
        }
        if group == .development && bytes == 0 { return model.estimate.maintenanceAvailable ? tr("可维护 uv") : tr("仅统计") }
        guard bytes > 0 else { return tr("暂无可清理项") }
        let size = ByteText.format(bytes)
        return tr("可清理 ") + (model.language.rightToLeft ? "\u{2068}\(size)\u{2069}" : size)
    }

    private func route(_ destination: Destination, color: Color? = nil, value: String, symbol: String = "") -> some View {
        Button { navigation.destination = destination } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 19)
                    .foregroundStyle(color ?? .secondary)
                Text(destination.title)
                Spacer()
                Text(value).foregroundStyle(.secondary)
                Image(systemName: "chevron.forward").font(.callout).foregroundStyle(.secondary)
            }
            .padding(.vertical, 5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct AdditionalStorageView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.discoveringStorage {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(tr("正在查找其他缓存…")).foregroundStyle(.secondary)
            }
        } else if let result = model.storageDiscovery, !result.findings.isEmpty || result.incomplete {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(tr("其他缓存目录"), systemImage: "folder").font(.headline)
                    Spacer()
                    Text(tr("仅统计")).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(result.findings.prefix(3)) { finding in
                    StorageFindingRow(finding: finding)
                }
                if result.findings.count > 3 {
                    DisclosureGroup(tr("更多目录（%@）", result.findings.count - 3)) {
                        ForEach(result.findings.dropFirst(3)) { finding in
                            StorageFindingRow(finding: finding)
                        }
                    }
                }
                if result.incomplete {
                    Text(tr("部分目录未读完，已读到的大小仅供参考。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.accessibilityIdentifier("storage.discovery")
            Divider()
        }
    }
}

private struct StorageFindingRow: View {
    let finding: StorageDiscovery.Finding

    private var basis: String {
        switch finding.origin {
        case .cacheFolder: return tr("缓存目录")
        case .toolFolder: return tr("工具子目录")
        case .configured(let variable): return tr("自定义位置 · %@", variable)
        }
    }

    var body: some View {
        DisclosureGroup {
            Text(finding.id).font(.system(.callout, design: .monospaced))
                .environment(\.layoutDirection, .leftToRight).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(basis + " · " + SourcePresentation.files(finding.files))
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            HStack {
                Text(finding.title).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(Storage.size(finding.bytes, partial: finding.partial)).monospacedDigit().fixedSize()
            }.padding(.vertical, 3)
        }.help(finding.id)
    }
}

private struct SurveyView: View {
    @ObservedObject var model: AppModel

    private var controls: some View {
        HStack(spacing: 8) {
            if model.surveying {
                ProgressView().controlSize(.small)
                Button { model.cancelSurvey() } label: { Text(tr("停止统计")).utilityLabel() }
            } else {
                Button { chooseFolder() } label: {
                    Text(tr("选择文件夹…")).utilityLabel()
                }
                .disabled(model.isWorking).accessibilityIdentifier("storage.choose")
                Button { model.surveyHome() } label: {
                    Text(model.survey == nil ? tr("统计主目录") : tr("重新统计")).utilityLabel()
                }.disabled(model.isWorking)
            }
        }
    }

    var body: some View {
        let title = Text(tr("哪些目录占用最多？")).font(.headline)
        ViewThatFits(in: .horizontal) {
            HStack { title.fixedSize(); Spacer(); controls }
            VStack(alignment: .leading, spacing: 10) { title; controls }
        }
        Text(tr("只统计本机主目录的文件占用，不读取文件内容。结果不会加入清理清单。"))
            .font(.callout).foregroundStyle(.secondary)
        if let entry = model.selectedFolder {
            storageRow(entry)
        } else if model.folderCheckFailed {
            Label(tr("请选择主目录内可读取的本地文件夹。"), systemImage: "info.circle")
                .font(.callout).foregroundStyle(.secondary)
        }
        if let survey = model.survey {
            if !survey.buildOutputs.isEmpty {
                DisclosureGroup(tr("构建和测试产物（%@）", survey.buildOutputs.count)) {
                    Text(tr("已计入上级目录，仅供查看。")).font(.callout).foregroundStyle(.secondary)
                    ForEach(survey.buildOutputs) { item in storageRow(item) }
                }.accessibilityIdentifier("storage.outputs")
            }
            Text(tr("统计于 %@ · 最多显示 30 项", survey.measuredAt.shortTimestamp))
                .font(.callout).foregroundStyle(.secondary)
            if survey.incomplete {
                Label(tr("部分目录未读完，已读到的大小仅供参考。"), systemImage: "info.circle")
            } else if survey.entries.isEmpty {
                Text(tr("未发现有占用的目录")).foregroundStyle(.secondary)
            }
            ForEach(survey.entries) { entry in storageRow(entry) }
            Text(tr("克隆文件可能共享存储块，目录大小不代表能释放的空间。"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func storageRow(_ entry: SpaceSurvey.Entry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(entry.displayName).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            Spacer()
            Text(Storage.size(entry.bytes, partial: entry.partial))
                .monospacedDigit().fixedSize()
        }.help(entry.displayName)
    }

    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.showsHiddenFiles = true
        panel.directoryURL = model.environment.homeDirectory
        panel.prompt = tr("查看占用")
        panel.message = tr("只统计本机主目录的文件占用，不读取文件内容。结果不会加入清理清单。")
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { model.inspectFolder(url) }
        }
    }
}

struct EmptyMessage: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
}

private struct SafetyNotes: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            note(tr("启动与扫描只读"), "eye",
                 tr("每 15 秒读取一次磁盘容量。仅在启动、手动扫描和清理前后检查缓存。扫描统计和清理记录保存在本机，不会自动清理。"))
            note(tr("清理范围"), "checkmark.shield",
                 tr("仅处理白名单中的专属缓存和临时文件。「仅清理此 Agent」不会处理其他 Agent 或共享目录。共享 uv 缓存仅可由「一键清理」调用 uv cache prune 维护。"))
            note(tr("先检查，再清理"), "lock",
                 tr("运行中、文件被占用、24 小时内有修改、存在链接、权限不足或无法验证时跳过。不强制退出应用，不请求管理员权限。"))
            note(tr("始终保留"), "folder.badge.minus",
                 tr("个人文件、账号、凭据、会话、记忆、历史、模型、项目、工作区、浏览器配置、视频、虚拟机、Docker 数据、外置磁盘、交换文件和快照。通用临时目录不扫描、不清理。"))
            note(tr("归属与统计"), "info.circle",
                 tr("归属表示当前专属目录/注册元数据，不推断历史创建者。共享缓存只计一次。增长对比上一次保存的扫描，缺少可比数据时显示「—」。"))
        }
    }

    private func note(_ title: String, _ symbol: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.headline)
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
