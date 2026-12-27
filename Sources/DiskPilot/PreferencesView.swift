import AppKit
import DiskPilotCore
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var model: AppModel
    @State var page = 0
    @State var previewID: UUID?
    @State var ownerSection = OwnerSection.provider
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Picker(tr("设置页面"), selection: $page) {
                Text(tr("通用")).tag(0)
                Text(tr("清理范围")).tag(1)
                Text(tr("高级")).tag(2)
            }
            .pickerStyle(.segmented).labelsHidden()
            .accessibilityIdentifier("settings.tabs")
            .sectionPickerLayout()
            Divider()
            if page == 0 {
                GeometryReader { geometry in
                    let layout = GeneralLayout(size: geometry.size)
                    VStack(spacing: 0) {
                        HStack(alignment: .top, spacing: layout.gap) {
                            fields(layout)
                                .frame(width: layout.fields)
                            sample(layout)
                                .frame(width: layout.preview)
                        }
                        .padding(.top, min(26, max(6, (geometry.size.height - 273) / 2)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        footer
                    }
                }
                .toggleStyle(.switch)
                .disabled(model.isCleaning)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        if page == 1 { scope } else { advanced }
                    }
                    .toggleStyle(.switch)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .fixedSize(horizontal: false, vertical: true)
                    .disabled(model.isCleaning)
                }
                .scrollIndicators(.visible)
                .id(page)
            }
        }
    }

    private func setting(_ title: String, symbol: String, isOn: Binding<Bool>,
                         layout: GeneralLayout? = nil) -> some View {
        FormRow(title: title, layout: layout) {
            Image(systemName: symbol).foregroundStyle(.secondary)
        } control: {
            Toggle(title, isOn: isOn).labelsHidden()
        }
    }

    private func fields(_ layout: GeneralLayout) -> some View {
        PreferenceGroup {
            PreferenceMenu(title: tr("语言"), symbol: "globe", identifier: "settings.language",
                           layout: layout, selection: $model.language) {
                ForEach(AppLanguage.allCases, id: \.self) { choice in
                    Text(verbatim: choice.title).tag(choice)
                }
            }
            Divider()
            PreferenceMenu(title: tr("菜单栏"), symbol: "menubar.rectangle", identifier: "settings.reading",
                           layout: layout, selection: $model.preferences.reading) {
                Text(tr("磁盘可用空间")).tag(PilotPreferences.Reading.available)
                Text(tr("预计可清理量")).tag(PilotPreferences.Reading.estimate)
                Text(tr("仅图标")).tag(PilotPreferences.Reading.icon)
            }
            Divider()
            setting(tr("清理动画"), symbol: "sparkles", isOn: $model.preferences.showParticles, layout: layout)
            Divider()
            PreferenceMenu(title: tr("主题"), symbol: "paintpalette", identifier: "settings.theme",
                           layout: layout, selection: $model.preferences.theme) {
                ForEach(PilotPreferences.Theme.allCases, id: \.self) { theme in
                    Text(theme.title).tag(theme)
                }
            }
            if model.preferences.theme == .thermal {
                Divider()
                PreferenceMenu(title: tr("打印机外观"), symbol: "printer", identifier: "settings.printerAppearance",
                               layout: layout, selection: $model.preferences.printerAppearance) {
                    ForEach(PilotPreferences.PrinterAppearance.allCases, id: \.self) { finish in
                        Text(finish.title).tag(finish)
                    }
                }
            }
        }
    }

    private func sample(_ layout: GeneralLayout) -> some View {
        VStack(spacing: 10) {
            ThemePreview(theme: model.preferences.theme, appearance: model.preferences.printerAppearance,
                         previewID: previewID, motion: model.preferences.showParticles && !reduceMotion,
                         compact: layout.preview < 276)
                .id(model.preferences.theme)
                .frame(height: 190)
            Button { previewID = UUID() } label: {
                Label(tr("预览"), systemImage: "play.fill")
                    .lineLimit(1).frame(width: layout.control - 16, height: ControlLayout.actionHeight)
            }
            .help(tr("预览主题动画，不会扫描或清理文件"))
            .accessibilityIdentifier("settings.preview")
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(tr("每 15 秒只读更新磁盘容量。仅在你点击清理时处理缓存。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { NSApp.terminate(nil) } label: {
                    Image(systemName: "power")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: ControlLayout.quitTarget, height: ControlLayout.quitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(tr("退出 Puzz"))
                .help(tr("退出 Puzz") + " (⌘Q)")
                .keyboardShortcut("q")
                .accessibilityIdentifier("settings.quit")
                .disabled(model.isCleaning)
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder private var scope: some View {
        HStack {
            Text(tr("参与一键清理的类别")).font(.headline)
            Spacer()
            if !model.isScanning, model.verificationIssue == nil || model.verifiedSelection != nil {
                let amount = ByteText.format(model.estimate.total)
                Text(model.incompleteGroups.isEmpty ? tr("预计可清理 %@", amount) : tr("至少 %@", amount))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
        }
        PreferenceGroup {
            ForEach(CacheGroup.allCases) { group in
                if group != .apps { Divider() }
                FormRow(title: group.title) {
                    CategoryMark(group: group, printed: false)
                } control: {
                    Toggle(group.title, isOn: inclusion(\.excludedGroups, key: group)).labelsHidden()
                        .accessibilityIdentifier("scope.group." + group.rawValue)
                }
            }
        }
        Text(tr("开发缓存包含已支持应用的扩展安装包缓存及 uv 维护。其他共享仓库仅统计。"))
            .font(.callout).foregroundStyle(.secondary)
        if let agents = model.report?.agents, !agents.isEmpty {
            Picker(tr("清理对象"), selection: $ownerSection) {
                ForEach(OwnerSection.allCases) { section in
                    Text(tr("%@（%@）", section.title, section.owners(in: agents).count)).tag(section)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("scope.ownerSections")
            .onAppear {
                if ownerSection.owners(in: agents).isEmpty, let first = agents.first {
                    ownerSection = OwnerSection.section(for: first)
                }
            }
            let owners = ownerSection.owners(in: agents)
            if owners.isEmpty {
                Text(tr("此分类暂无可设置的来源")).foregroundStyle(.secondary)
            } else {
                SourceGroup(items: owners) { agent in
                    ownerToggle(agent)
                }
            }
            Text(tr("每个开关只控制该对象的一键清理。Provider 和 Bot 可独立选择。"))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func ownerToggle(_ owner: AgentScan) -> some View {
        HStack(spacing: ControlLayout.gap) {
            Image(systemName: owner.symbolName).frame(width: ControlLayout.icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(owner.displayName).fontWeight(.medium).textSelection(.enabled)
                if owner.isBot {
                    Text(tr("绑定的 Provider：%@", owner.underlyingTool ?? tr("未知")))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            let size = Storage.size(owner.totalBytes, partial: owner.hasUnknownMeasurements)
            let label = owner.sources.isEmpty ? tr("无专属缓存") : tr("占用 %@", size)
            Text(label).font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            Toggle(owner.displayName, isOn: inclusion(\.excludedAgents, key: owner.id))
                .labelsHidden()
                .accessibilityLabel(owner.displayName)
                .accessibilityHint(label)
                .accessibilityIdentifier("scope.owner." + owner.id)
        }
    }

    private func inclusion<T: Hashable>(_ path: WritableKeyPath<PilotPreferences, Set<T>>,
                                         key: T) -> Binding<Bool> {
        Binding(get: { !model.preferences[keyPath: path].contains(key) }, set: { enabled in
            var value = model.preferences
            if enabled { value[keyPath: path].remove(key) }
            else { value[keyPath: path].insert(key) }
            model.preferences = value
        })
    }

    @ViewBuilder private var advanced: some View {
        PreferenceGroup {
            setting(tr("包含 Agent 专属临时文件"), symbol: "clock", isOn: $model.preferences.includeTemporary)
        }
        Text(tr("同时适用于一键清理和单独清理。通用临时目录始终保留。"))
            .font(.callout).foregroundStyle(.secondary)
        Text(tr("始终保留")).font(.headline).padding(.top, 4)
        PreferenceGroup {
            protectedItem(tr("项目、会话、记忆、账号和模型"), symbol: "lock")
            Divider()
            protectedItem(tr("使用中、24 小时内有修改或无法验证的内容"), symbol: "checkmark.shield")
            Divider()
            protectedItem(tr("Docker、虚拟机、视频、系统快照和交换空间"), symbol: "internaldrive")
        }
    }

    private func protectedItem(_ title: String, symbol: String) -> some View {
        FormRow(title: title) {
            Image(systemName: symbol).foregroundStyle(.secondary)
        } control: { EmptyView() }
    }
}
