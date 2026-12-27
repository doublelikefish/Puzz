import DiskPilotCore
import Foundation

/// The source catalog owns the IDs. A provider listing cannot add a switch
/// or turn an app with "Bot" in its product name into a registered bot.
enum OwnerSection: String, CaseIterable, Identifiable {
    case provider, bot, application
    var id: Self { self }

    var title: String {
        switch self {
        case .provider: return tr("Provider")
        case .bot: return tr("Bot")
        case .application: return tr("其他应用")
        }
    }

    var label: String {
        switch self {
        case .provider: return tr("工具提供方")
        case .bot: return tr("注册 Bot")
        case .application: return tr("独立应用")
        }
    }

    var symbol: String {
        switch self {
        case .provider: return "cpu"
        case .bot: return "person.crop.circle"
        case .application: return "app"
        }
    }

    static let providers = [
        "codex": "Codex", "claude-code": "Claude Code", "antigravity": "Antigravity",
        "omp": "OMP", "deepseek": "DeepSeek Harness", "grok": "Grok"
    ]

    static let applications = [
        "claude-desktop": "Claude Desktop", "grok-bot": "Grok Bot",
        "openmausbot": "OpenMausBot", "orca": "Orca"
    ]

    static func section(for agent: AgentScan) -> Self {
        if agent.isBot { return .bot }
        return providers[agent.id] == nil ? .application : .provider
    }

    func owners(in agents: [AgentScan]) -> [AgentScan] {
        agents.filter { Self.section(for: $0) == self }
    }
}

enum SourcePresentation {
    static func title(id: String, original: String) -> String {
        if id.hasSuffix(".caches.bundle") { return tr("系统缓存") }
        if id.hasPrefix("orca.bot."), id.hasSuffix(".cache") { return tr("Bot 专属缓存") }
        guard let suffix = id.components(separatedBy: ".app.").last, id.contains(".app.") else {
            return localizedDetail(original)
        }
        switch suffix {
        case "cache": return tr("网页内容")
        case "code-cache": return tr("脚本代码")
        case "cached-data": return tr("运行数据")
        case "cached-extension-vsixs": return tr("扩展安装包")
        case "gpu-cache": return tr("图形缓存")
        case "gpu-persistent-cache": return tr("持久图形缓存")
        case "dawn-graphite-cache": return tr("图形渲染 · Graphite")
        case "dawn-webgpu-cache": return tr("图形渲染 · WebGPU")
        case "graphite-dawn-cache": return tr("图形渲染 · Dawn")
        default: return localizedDetail(original)
        }
    }

    static func files(_ count: Int) -> String {
        count == 1 ? tr("一个文件") : tr("共 %@ 个文件", count)
    }
}

/// Use the saved registration from that run, not a current bot that could
/// have been renamed or replaced. The directory ID is always a safe fallback.
struct OwnerResult: Identifiable {
    let id: String
    let name: String
    let section: OwnerSection?
    let sources: [SourceCleanOutcome]
    let bytes: Int64
    let files: Int

    static func summarize(_ items: [SourceCleanOutcome]) -> [Self] {
        let groups = Dictionary(grouping: items, by: \.ownerID)
        return groups.map { id, items in
            let identity = recordedOwner(id, in: items)
            return Self(id: id, name: identity.0, section: identity.1, sources: items,
                        bytes: items.reduce(0) { $0 + $1.bytesRemoved },
                        files: items.reduce(0) { $0 + $1.filesRemoved })
        }.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }

    private static func recordedOwner(_ id: String, in sources: [SourceCleanOutcome]) -> (String, OwnerSection?) {
        let prefix = "orca-bot:"
        if id.hasPrefix(prefix) {
            let key = String(id.dropFirst(prefix.count))
            let marker = "~/.orca/bots/\(key)/bot.json：name="
            if let basis = sources.first?.attributionBasis, let start = basis.range(of: marker)?.upperBound,
               let end = basis[start...].range(of: ", agent=", options: .backwards)?.lowerBound {
                let name = String(basis[start..<end])
                if !name.isEmpty && name.utf8.count <= 256 && name.rangeOfCharacter(from: .controlCharacters) == nil {
                    return (name, .bot)
                }
            }
            return (key.isEmpty ? tr("未知") : key, .bot)
        }
        if let name = OwnerSection.providers[id] { return (name, .provider) }
        if let name = OwnerSection.applications[id] { return (name, .application) }
        if id == "shared" { return (tr("共享"), nil) }
        if id == "unattributed" { return (tr("未归属"), nil) }
        return (id.isEmpty ? tr("未知") : id, nil)
    }
}
