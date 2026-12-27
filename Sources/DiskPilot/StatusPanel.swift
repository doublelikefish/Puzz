import AppKit
import DiskPilotCore
import SwiftUI

struct StatusPanel: View {
    @ObservedObject var model: AppModel
    var icon: NSImage? = Bundle.main.url(forResource: "Puzz", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
    var onDone: ((UUID, Bool) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tearingID: UUID?
    let open: (Destination) -> Void

    private var strip: CleanupEstimate {
        if let receipt = model.receipt { return receipt.strip }
        guard !model.isScanning, model.report?.homeIdentity != nil, model.scanError == nil else {
            return CleanupEstimate(nil, preferences: model.preferences)
        }
        return model.estimate
    }

    private var theme: PilotPreferences.Theme { model.preferences.theme }
    private var thermal: Bool { theme == .thermal }
    private var scatter: Bool { theme == .scatter }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: 42, height: 42).padding(.leading, -4)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "terminal.fill").font(.title).foregroundStyle(.blue)
                        .accessibilityHidden(true)
                }
                Text("Puzz").font(.system(size: 16, weight: .semibold))
                Button { show(.overview) } label: {
                    Text(model.disk.totalBytes > 0 ? tr("可用 %@", ByteText.compact(model.disk.freeBytes)) : tr("空间详情"))
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                        .frame(minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(tr("查看空间详情（⌘O）")).keyboardShortcut("o")
                .accessibilityHint(tr("空间详情")).accessibilityIdentifier("menu.storage")
                Spacer(minLength: 4)
                Button { show(.history) } label: {
                    Label(tr("清理记录"), systemImage: "clock.arrow.circlepath")
                        .labelStyle(.iconOnly).font(.title3).frame(width: 26, height: 26)
                }
                .iconAction().help(tr("清理记录")).accessibilityIdentifier("menu.history")
                Button { show(.settings) } label: {
                    Label(tr("设置"), systemImage: "gearshape")
                        .labelStyle(.iconOnly).font(.title3).frame(width: 26, height: 26)
                }
                .iconAction().help(tr("设置（⌘,）")).keyboardShortcut(",")
            }.frame(height: 38)
            if scatter {
                summary.padding(.top, 14)
            } else {
                CacheTicket(thermal: thermal, light: model.printerLight, event: model.printEvent,
                            motion: model.preferences.showParticles,
                            tearing: tearingID != nil && tearingID == model.receipt?.id,
                            appearance: model.preferences.printerAppearance) {
                    summary
                }.padding(.top, 15)
            }
            Group {
                if !model.isWorking, model.receipt == nil, model.scanError == nil, !model.unverifiedSources.isEmpty {
                    Button { show(.overview) } label: {
                        Label(tr("未核实的来源：%@ · 查看原因", model.unverifiedSources.count), systemImage: "info.circle")
                    }
                    .buttonStyle(.link).accessibilityIdentifier("menu.unverified")
                } else if model.showsHeldUsage {
                    Button { show(.overview) } label: {
                        Label(tr("已保留 %@ · 查看原因", ByteText.format(model.cacheReview.total)), systemImage: "info.circle")
                            .foregroundStyle(Color.accentColor)
                    }.buttonStyle(.plain).accessibilityIdentifier("menu.review")
                } else if let size = model.additionalStorageHint {
                    Button { show(.overview) } label: {
                        Label(tr("其他目录占用 %@ · 仅查看", size), systemImage: "folder")
                    }
                    .buttonStyle(.link).accessibilityIdentifier("menu.additionalStorage")
                } else {
                    Text(footnote)
                }
            }
                .foregroundStyle(.secondary).font(.callout)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18).padding(.bottom, 12)
            actions.frame(minHeight: 40)
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 18)
        .frame(width: 356)
        .environment(\.locale, model.language.locale)
        .environment(\.layoutDirection, model.language.rightToLeft ? .rightToLeft : .leftToRight)
        .id(model.language)
        .tint(.blue)
        .disabled(tearingID != nil && tearingID == model.receipt?.id)
        .onChange(of: model.receipt?.id) { _ in tearingID = nil }
    }

    private var summary: some View {
        VStack(spacing: 0) {
            hero.frame(maxWidth: .infinity, minHeight: scatter ? 108 : 90)
            if let receipt = model.receipt {
                if theme == .classic || strip.removed > 0 {
                    allocation
                }
                if theme != .classic {
                    HStack {
                        Text(receipt.result.finishedAt.shortTimestamp).thermalInk(2)
                        Spacer()
                        Text(SourcePresentation.files(receipt.result.filesRemoved))
                    }
                    .font(.system(.callout, design: model.language.rightToLeft ? .default : .monospaced))
                    .frame(height: 24).printRow()
                }
            } else if thermal, let progress = model.cleanProgress, !progress.steps.isEmpty {
                Button { show(.progress) } label: {
                    PrintedWorkBar(model: model).frame(height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).printRow()
                .help(tr("查看逐项进度"))
                .accessibilityLabel(tr("查看逐项进度"))
                .accessibilityValue(tr("共 %@ 项，已处理 %@ 项", progress.total, progress.completed))
                .accessibilityIdentifier("cleanup.printedMeter")
            } else if thermal && model.isWorking {
                PrintedWorkBar(model: model).frame(height: 24).printRow()
            } else if !model.showsHeldUsage && (!scatter || !model.isWorking) {
                allocation
            }
            if !scatter {
                TicketDivider().stroke(Color.black.opacity(0.3), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    .frame(height: 1).padding(.top, thermal ? 9 : 14).accessibilityHidden(true)
            }
            links.frame(minHeight: 38).padding(.vertical, scatter ? 11 : 0)
            if scatter { Divider() }
        }
    }

    private var allocation: some View {
        CacheStrip(estimate: Allocation(strip), receiptDate: model.receipt?.presentedAt,
                   motion: model.preferences.showParticles, theme: theme) { destination in
            show(model.cleanProgress == nil ? destination : .progress)
        }.printRow()
    }

    @ViewBuilder
    private var hero: some View {
        if let run = model.receipt?.result {
            if run.outcome == .noSafeCandidates || run.outcome == .rejectedBusy ||
                run.outcome == .rejectedInvalidScope || run.outcome == .rejectedStaleScan {
                message(tr("本次未清理"), symbol: "info.circle")
            } else if run.outcome == .failed && run.bytesRemoved == 0 {
                message(tr("清理未完成"), symbol: "exclamationmark.circle")
            } else {
                amount(tr("已移除"), bytes: run.bytesRemoved)
            }
        } else if thermal, let progress = model.cleanProgress, progress.percentage != nil {
            PrintedProgress(progress: progress, motion: model.preferences.showParticles)
        } else if let progress = model.cleanProgress, let percent = progress.percentage {
            VStack(spacing: 4) {
                Text(progress.completed == progress.total ? tr("正在核对结果") : tr("清理进度")).font(.callout)
                Text((Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
            }
        } else if model.isScanning {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(model.isRefreshing ? tr("只读更新中…") : tr("正在检查缓存…")).font(.title2.bold())
            }
        } else if model.scanError == nil, !model.unverifiedSources.isEmpty {
            if strip.total > 0 {
                amount(tr("已核实可清理"), bytes: strip.total)
            } else {
                message(tr("统计不完整"), symbol: "info.circle")
            }
        } else if model.verificationIssue != nil {
            message(tr("可清理量待确认"), symbol: "info.circle")
        } else if strip.total > 0 {
            amount(tr("预计可清理的缓存和临时文件"), bytes: strip.total)
        } else if strip.maintenanceAvailable {
            message(tr("可维护开发缓存"), symbol: "shippingbox")
        } else if model.showsHeldUsage {
            let review = model.cacheReview
            let waiting = review.groups.first { $0.id == .ownerRunning }
            VStack(spacing: 6) {
                Image(systemName: waiting == nil ? "info.circle" : "clock")
                    .font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(tr("暂不可清理")).font(.title2.bold())
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
                if let waiting {
                    let owners = waiting.sources.compactMap { source in
                        model.agent(source.ownerID)?.displayName ?? (source.maintenance == .uvPrune ? "uv" : nil)
                    }.uniqued()
                    if let first = owners.first {
                        Text(owners.count == 1 ? tr("%@ 退出后自动复查", first)
                             : tr("%@ 等 %@ 个应用退出后复查", first, owners.count))
                            .lineLimit(2).minimumScaleFactor(0.83).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else if let date = review.groups.flatMap(\.sources).compactMap({ $0.status.reviewAfter }).min() {
                    Text(tr("%@ 后复查", date.shortTimestamp)).font(.callout).foregroundStyle(.secondary)
                }
            }.accessibilityElement(children: .combine).accessibilityIdentifier("menu.held")
        } else if model.storageDiscovery?.observedBytes ?? 0 > 0 {
            message(tr("暂无可安全清理的缓存"), symbol: "folder")
        } else {
            message(tr("暂时无需清理"), symbol: "checkmark.circle")
        }
    }

    private func amount(_ title: String, bytes: Int64) -> some View {
        let value = ByteText.format(bytes)
        let fields = value.split(whereSeparator: { $0.isWhitespace })
        return VStack(spacing: 4) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(scatter ? Color.secondary : Color(white: 0.32))
                .thermalInk(1).printRow()
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(fields.first.map(String.init) ?? value)
                    .font(.system(size: scatter ? 54 : 46, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(fields.dropFirst().joined(separator: " "))
                    .font(.system(size: 22, weight: .medium, design: .rounded))
            }
            // Keep the byte count and its Latin unit in the formatter's original order.
            .environment(\.layoutDirection, .leftToRight)
            .lineLimit(1).minimumScaleFactor(0.55).printRow()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(value)")
    }

    private func message(_ text: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.title2.bold())
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var links: some View {
        if let run = model.receipt?.result {
            Button { show(.history) } label: {
                HStack(spacing: 5) {
                    Text(tr("可用空间变化"))
                    Text(ResultMeasures.diskChange(run)).monospacedDigit()
                    Spacer(minLength: 4)
                    Text(tr("查看记录"))
                    Image(systemName: "chevron.forward")
                }
            }.buttonStyle(.plain).font(.callout).help(tr("查看清理记录和跳过原因"))
        } else if let progress = model.cleanProgress, !progress.steps.isEmpty {
            Button { show(.progress) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "list.bullet")
                    ForEach(CacheGroup.allCases) { group in
                        let groupSteps = progress.steps.filter { $0.group == group }
                        if !groupSteps.isEmpty {
                            let count = groupSteps.filter { $0.outcome != nil }.count
                            let icon = groupSteps.contains { $0.outcome == .error } ? "exclamationmark.circle" :
                                count == groupSteps.count && groupSteps.allSatisfy { $0.outcome == .skipped }
                                    ? "arrow.right.circle" :
                                count == groupSteps.count ? "checkmark.circle.fill" :
                                progress.currentStep?.group == group ? "arrow.triangle.2.circlepath" : "clock"
                            HStack(spacing: 3) {
                                Image(systemName: icon).foregroundStyle(thermal ? Color.primary : group.tint)
                                Text(group.shortTitle)
                                Text("\(count)/\(groupSteps.count)").monospacedDigit()
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }.lineLimit(1).minimumScaleFactor(0.8).font(.caption)
            }.buttonStyle(.plain).help(tr("查看逐项进度")).accessibilityIdentifier("cleanup.items")
        } else if !model.isWorking, model.report?.homeIdentity != nil, model.scanError == nil {
            CategoryUsageTable(rows: model.categoryUsage, excluded: model.preferences.excludedGroups,
                               theme: theme, open: show)
        } else {
            CategorySummary(values: Allocation(strip), theme: theme,
                            unknown: model.isScanning || model.report?.homeIdentity == nil || model.scanError != nil
                                ? Set(CacheGroup.allCases) : model.incompleteGroups,
                            maintenance: strip.maintenanceAvailable && model.incompleteGroups.isEmpty,
                            excluded: model.preferences.excludedGroups, open: show)
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let receipt = model.receipt {
            Button {
                guard tearingID == nil else { return }
                let animate = thermal && !reduceMotion && model.preferences.showParticles
                if animate { tearingID = receipt.id }
                onDone?(receipt.id, animate)
            } label: {
                Label(tr("完成"), systemImage: "checkmark").frame(maxWidth: .infinity)
            }.secondaryAction()
        } else if model.surveying {
            Button { model.cancelSurvey() } label: {
                Text(tr("停止统计")).frame(maxWidth: .infinity, minHeight: 23)
            }.secondaryAction()
        } else if model.isWorking {
            WorkStatus(model: model, showBar: !thermal)
        } else if model.generalCleanDisabledReason == nil || model.verifiedSelection != nil {
            let selection = model.verifiedSelection
            let displayed = model.displayedSelection
            Button {
                Task {
                    if let selection {
                        await model.runGeneralClean(verifiedOnly: selection)
                    } else if let displayed {
                        await model.runGeneralClean(ifShowing: displayed)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    CleanMark()
                    Text(selection == nil ? tr("一键清理") : tr("仅清理已核实项"))
                        .font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, minHeight: 23)
            }
            .primaryAction()
            .accessibilityHint(tr("立即复核并清理符合条件的缓存，无需再次确认"))
            .accessibilityIdentifier(selection == nil ? "clean.general" : "clean.verified")
        } else {
            Button {
                Task { await model.scan() }
            } label: {
                Text(tr("重新检查")).frame(maxWidth: .infinity, minHeight: 23)
            }.secondaryAction().keyboardShortcut("r")
        }
    }

    private var footnote: String {
        if let run = model.receipt?.result {
            if model.historySaveFailed { return tr("本次记录未保存") }
            if run.outcome == .completedWithErrors {
                return tr("跳过 %@ 项 · 错误 %@ 项", run.skipped.count, run.errors.count)
            }
            if run.outcome != .completed { return localizedDetail(run.message) }
            if run.diskFreeDelta <= 0 || abs(run.diskFreeDelta - run.bytesRemoved) > max(1_000_000, run.bytesRemoved / 10) {
                return tr("可用空间还会受其他读写和系统回收影响")
            }
            return run.skipped.isEmpty ? tr("清理完成") : tr("已保留 %@ 项", run.skipped.count)
        }
        if model.isRefreshing { return tr("清理已结束，正在只读更新用量") }
        if model.isCleaning && model.cleanProgress?.percentage != nil { return tr("使用中的项目会自动跳过") }
        if model.surveying { return tr("正在只读统计空间占用") }
        if !model.isWorking, let issue = model.verificationIssue { return issue }
        if strip.maintenanceAvailable { return tr("含 uv 缓存维护，维护释放量未计入估算") }
        return tr("保留项目、对话和模型")
    }

    private func show(_ destination: Destination) {
        open(destination)
    }
}
