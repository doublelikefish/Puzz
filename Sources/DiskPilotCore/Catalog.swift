import Foundation
import Darwin

// MARK: - Discovery helpers

final class DiscoveryContext {
    let environment: DiskPilotEnvironment
    let home: URL
    let installedBundles: [String: URL]
    let now: Date
    var warnings = [String]()

    init(environment: DiskPilotEnvironment) {
        self.environment = environment
        self.home = environment.homeDirectory
        self.now = environment.now()
        var issues = [String]()
        self.installedBundles = AgentCatalog.bundles(in: environment.applicationDirectories) { issues.append($0) }
        self.warnings = issues
    }

    func absoluteURL(_ relativePath: String) -> URL {
        home.appendingPathComponent(relativePath, isDirectory: false)
    }

    /// Only ordinary metadata anchors establish ownership. Missing evidence is
    /// different from a known source whose measurements are unavailable.
    func exists(_ relativePath: String, type: mode_t = S_IFDIR) -> Bool {
        var info = stat()
        guard fstatat(AT_FDCWD, absoluteURL(relativePath).path, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            if errno != ENOENT { warnings.append("无法核实 ~/\(relativePath) 的归属元数据") }
            return false
        }
        return info.st_mode & S_IFMT == type
    }

    func hasSource(_ relativePath: String) -> Bool {
        var info = stat()
        let result = fstatat(AT_FDCWD, absoluteURL(relativePath).path, &info, AT_SYMLINK_NOFOLLOW_ANY)
        // Keep denied, symlinked or malformed sources visible for protected reporting.
        return result == 0 || errno != ENOENT
    }

    func prefsExist(_ bundleID: String) -> Bool {
        exists("Library/Preferences/\(bundleID).plist", type: S_IFREG)
    }

    func executableExists(_ name: String) -> Bool {
        var directories: [String] = []
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directories += path.split(separator: ":").map(String.init)
        }
        directories += [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".bun/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        let live = home.path == DiskPilotEnvironment.canonicalDirectory(FileManager.default.homeDirectoryForCurrentUser).path
        for dir in directories where dir.hasPrefix("/") && (live || dir.hasPrefix(home.path + "/")) {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            var info = stat()
            if fstatat(AT_FDCWD, candidate, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
               info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o111 != 0 { return true }
        }
        return false
    }

    func bundleEvidence(_ bundleID: String) -> String? {
        if let app = installedBundles[bundleID] {
            return "应用包元数据 \(app.path)（CFBundleIdentifier = \(bundleID)）"
        }
        if prefsExist(bundleID) {
            return "偏好元数据 ~/Library/Preferences/\(bundleID).plist"
        }
        return nil
    }
}

// MARK: - Agent catalog discovery

public enum AgentCatalog {
    public static let electronCacheSubdirs: [String] = [
        "Cache",
        "Code Cache",
        "CachedData",
        "CachedExtensionVSIXs",
        "GPUCache",
        "GPUPersistentCache",
        "DawnGraphiteCache",
        "DawnWebGPUCache",
        "GraphiteDawnCache",
    ]

    private static let cefSlugs: [String: String] = [
        "Cache": "cache",
        "Code Cache": "code-cache",
        "CachedData": "cached-data",
        "CachedExtensionVSIXs": "cached-extension-vsixs",
        "GPUCache": "gpu-cache",
        "GPUPersistentCache": "gpu-persistent-cache",
        "DawnGraphiteCache": "dawn-graphite-cache",
        "DawnWebGPUCache": "dawn-webgpu-cache",
        "GraphiteDawnCache": "graphite-dawn-cache",
    ]

    public static func scanInstalledBundles(directories: [URL]) -> [String: URL] {
        bundles(in: directories) { _ in }
    }

    fileprivate static func bundles(in directories: [URL], warn: (String) -> Void) -> [String: URL] {
        var result = [String: URL]()
        for directory in directories.prefix(8) {
            let names = InventoryMetadata.children(directory, limit: 2048) {
                warn("无法完整检查已安装应用，部分工具可能未被发现")
            }
            for name in names where name.hasSuffix(".app") {
                if Task.isCancelled { break }
                let entry = directory.appendingPathComponent(name, isDirectory: true)
                let info = entry.appendingPathComponent("Contents/Info.plist", isDirectory: false)
                guard let data = InventoryMetadata.read(info, limit: 1_048_576),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { continue }
                if result[bundleID] == nil { result[bundleID] = entry }
            }
        }
        if directories.count > 8 { warn("应用目录数量超过上限，部分工具可能未被发现") }
        return result
    }

    private static func source(
        _ ctx: DiscoveryContext,
        id: String,
        owner: String,
        name: String,
        kind: SourceKind,
        relative: String,
        basis: String
    ) -> SourceDefinition? {
        guard ctx.hasSource(relative) else { return nil }
        return SourceDefinition(
            id: id,
            ownerID: owner,
            bucket: .agent,
            name: name,
            kind: kind,
            relativePath: relative,
            attributionBasis: basis
        )
    }

    private static func cefSources(
        _ ctx: DiscoveryContext,
        ownerID: String,
        appRelativeDir: String,
        basisPrefix: String
    ) -> [SourceDefinition] {
        var result: [SourceDefinition] = []
        for subdir in electronCacheSubdirs {
            let relative = "\(appRelativeDir)/\(subdir)"
            guard ctx.hasSource(relative) else { continue }
            let slug = cefSlugs[subdir] ?? subdir.lowercased().replacingOccurrences(of: " ", with: "-")
            result.append(SourceDefinition(
                id: "\(ownerID).app.\(slug)",
                ownerID: ownerID,
                bucket: .agent,
                name: "应用缓存 · \(subdir)",
                kind: .cache,
                relativePath: relative,
                attributionBasis: "\(basisPrefix)；仅限固定 CEF 缓存子目录白名单（\(subdir)），不触碰同目录配置/凭据/存储"
            ))
        }
        return result
    }

    private static func cacheBundleSource(
        _ ctx: DiscoveryContext,
        ownerID: String,
        bundleID: String,
        basisPrefix: String
    ) -> SourceDefinition? {
        let relative = "Library/Caches/\(bundleID)"
        guard ctx.hasSource(relative) else { return nil }
        let evidence = ctx.bundleEvidence(bundleID) ?? "已发现的应用数据目录和已知标识符 \(bundleID)"
        return SourceDefinition(
            id: "\(ownerID).caches.bundle",
            ownerID: ownerID,
            bucket: .agent,
            name: "系统缓存目录 · \(bundleID)",
            kind: .cache,
            relativePath: relative,
            attributionBasis: "\(basisPrefix)；macOS 缓存目录名与 \(evidence) 匹配"
        )
    }

    private static func executableEvidence(_ ctx: DiscoveryContext, names: [String]) -> String? {
        for name in names where ctx.executableExists(name) {
            return "检测到可执行文件 \(name)"
        }
        return nil
    }

    // MARK: Tools

    private static func codexAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.openai.codex"
        let homeAnchor = ctx.exists(".codex")
        let appSupport = ctx.exists("Library/Application Support/Codex")
        let bundleInfo = ctx.bundleEvidence(bundleID)
        let execInfo = executableEvidence(ctx, names: ["codex"])
        guard homeAnchor || appSupport || bundleInfo != nil || execInfo != nil else { return nil }
        var evidence: [String] = []
        if homeAnchor { evidence.append("专属主目录 ~/.codex") }
        if appSupport { evidence.append("应用数据目录 ~/Library/Application Support/Codex") }
        if let bundleInfo { evidence.append(bundleInfo) }
        if let execInfo { evidence.append(execInfo) }

        var sources: [SourceDefinition] = []
        if let s = source(ctx, id: "codex.home.cache", owner: "codex", name: "主缓存", kind: .cache, relative: ".codex/cache", basis: "位于 Codex 专属主目录 ~/.codex 的 cache/ 子目录（固定白名单）") { sources.append(s) }
        if let s = source(ctx, id: "codex.home.tmp", owner: "codex", name: "临时/暂存目录", kind: .temp, relative: ".codex/.tmp", basis: "位于 Codex 专属主目录 ~/.codex 的 .tmp/ 暂存子目录（固定白名单）") { sources.append(s) }
        if bundleInfo != nil || appSupport, let s = cacheBundleSource(ctx, ownerID: "codex", bundleID: bundleID, basisPrefix: "Codex 专属系统缓存") {
            sources.append(s)
        }
        if appSupport || ctx.prefsExist(bundleID),
           let s = source(ctx, id: "codex.caches.named", owner: "codex", name: "系统缓存目录 · Codex", kind: .cache, relative: "Library/Caches/Codex", basis: "macOS 缓存目录 ~/Library/Caches/Codex，与 Codex 应用数据目录/偏好元数据并存（仅归属当前专属路径，不推断历史创建者）") {
            sources.append(s)
        }
        sources += cefSources(ctx, ownerID: "codex", appRelativeDir: "Library/Application Support/Codex", basisPrefix: "Codex 应用数据目录（~/Library/Application Support/Codex）")

        return AgentDefinition(
            id: "codex",
            displayName: "Codex",
            symbolName: "chevron.left.forwardslash.chevron.right",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [".codex", "Library/Application Support/Codex", "Library/Caches/Codex", "Library/Caches/\(bundleID)"],
            processExecutables: ["codex", "Codex"],
            exclusionNotes: [
                "未纳入：~/.codex 下的会话、历史、配置、凭据、插件、工作区与数据库。",
                "~/Library/Application Support/Codex 仅限固定 CEF 缓存子目录，不触碰 Cookies、Local Storage、IndexedDB 等。",
            ],
            sources: sources
        )
    }

    private static func claudeCodeAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let homeAnchor = ctx.exists(".claude")
        let execInfo = executableEvidence(ctx, names: ["claude"])
        guard homeAnchor || execInfo != nil else { return nil }
        var evidence: [String] = []
        if homeAnchor { evidence.append("专属主目录 ~/.claude") }
        if let execInfo { evidence.append(execInfo) }
        var sources: [SourceDefinition] = []
        if let s = source(ctx, id: "claude-code.home.cache", owner: "claude-code", name: "主缓存", kind: .cache, relative: ".claude/cache", basis: "位于 Claude Code 专属主目录 ~/.claude 的 cache/ 子目录（固定白名单）") { sources.append(s) }
        return AgentDefinition(
            id: "claude-code",
            displayName: "Claude Code",
            symbolName: "terminal",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [".claude"],
            processExecutables: ["claude"],
            exclusionNotes: [
                "未纳入：~/.claude 下的 sessions、projects、file-history、plugins（含 plugins/cache，可能为已安装插件加载路径）、settings、skills、agents、debug、shell-snapshots 与历史文件。",
            ],
            sources: sources
        )
    }

    private static func claudeDesktopAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.anthropic.claudefordesktop"
        let appDir = "Library/Application Support/Claude"
        let appSupport = ctx.exists(appDir)
        let bundleInfo = ctx.bundleEvidence(bundleID)
        guard appSupport || bundleInfo != nil else { return nil }
        var evidence: [String] = []
        if let bundleInfo { evidence.append(bundleInfo) }
        if appSupport { evidence.append("应用数据目录 ~/\(appDir)") }
        var sources = cefSources(ctx, ownerID: "claude-desktop", appRelativeDir: appDir, basisPrefix: "Claude Desktop 应用数据目录（~/\(appDir)）")
        if let s = cacheBundleSource(ctx, ownerID: "claude-desktop", bundleID: bundleID, basisPrefix: "Claude Desktop 专属系统缓存") { sources.append(s) }
        return AgentDefinition(
            id: "claude-desktop",
            displayName: "Claude Desktop",
            symbolName: "bubble.left.and.bubble.right",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [appDir, "Library/Caches/\(bundleID)"],
            processExecutables: ["Claude"],
            exclusionNotes: [
                "未纳入：~/Library/Application Support/Claude 下的 Cookies、Local Storage、IndexedDB、Session Storage、扩展、配置与账户数据。",
            ],
            sources: sources
        )
    }

    private static func antigravityAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.google.antigravity"
        let appDir = "Library/Application Support/Antigravity"
        let appSupport = ctx.exists(appDir)
        let bundleInfo = ctx.bundleEvidence(bundleID)
        let anchors: [(String, String)] = [
            (".antigravity", "~/.antigravity"),
            (".gemini/antigravity", "~/.gemini/antigravity"),
            (".gemini/antigravity-cli", "~/.gemini/antigravity-cli"),
        ]
        let presentAnchors = anchors.filter { ctx.exists($0.0) }
        let execInfo = executableEvidence(ctx, names: ["agy", "antigravity"])
        guard appSupport || bundleInfo != nil || !presentAnchors.isEmpty || execInfo != nil else { return nil }
        var evidence: [String] = []
        if let bundleInfo { evidence.append(bundleInfo) }
        if appSupport { evidence.append("应用数据目录 ~/\(appDir)") }
        for (_, label) in presentAnchors { evidence.append("数据目录 \(label)") }
        if let execInfo { evidence.append(execInfo) }

        var sources: [SourceDefinition] = []
        if let s = source(
            ctx,
            id: "antigravity.data.cache",
            owner: "antigravity",
            name: "数据缓存",
            kind: .cache,
            relative: ".gemini/antigravity/cache",
            basis: "位于 Antigravity 数据目录 ~/.gemini/antigravity 的 cache/ 子目录（固定白名单）"
        ) { sources.append(s) }
        sources += cefSources(ctx, ownerID: "antigravity", appRelativeDir: appDir, basisPrefix: "Antigravity 应用数据目录（~/\(appDir)）")
        if appSupport || bundleInfo != nil, let s = cacheBundleSource(ctx, ownerID: "antigravity", bundleID: bundleID, basisPrefix: "Antigravity 专属系统缓存") { sources.append(s) }

        return AgentDefinition(
            id: "antigravity",
            displayName: "Antigravity",
            symbolName: "a.circle",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [".gemini/antigravity", appDir, "Library/Caches/\(bundleID)"],
            processExecutables: ["Antigravity", "antigravity", "agy"],
            exclusionNotes: [
                "未纳入：~/.gemini/antigravity-cli/cache（内容为会话/项目元数据，不是缓存）、~/.antigravity/extensions（已安装扩展）、brain、conversations、history、设置与凭据。",
                "~/.gemini/tmp 为混合临时区，无可靠单 Agent 归属，计入「未归属」且不清理。",
            ],
            sources: sources
        )
    }

    private static func ompAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let homeAnchor = ctx.exists(".omp")
        let execInfo = executableEvidence(ctx, names: ["omp"])
        guard homeAnchor || execInfo != nil else { return nil }
        var evidence: [String] = []
        if homeAnchor { evidence.append("专属主目录 ~/.omp") }
        if let execInfo { evidence.append(execInfo) }
        var sources: [SourceDefinition] = []
        if let s = source(ctx, id: "omp.home.cache", owner: "omp", name: "主缓存", kind: .cache, relative: ".omp/cache", basis: "位于 OMP 专属主目录 ~/.omp 的 cache/ 子目录（固定白名单）") { sources.append(s) }
        if let s = source(ctx, id: "omp.agent.cache", owner: "omp", name: "Agent 缓存", kind: .cache, relative: ".omp/agent/cache", basis: "位于 OMP 专属主目录 ~/.omp/agent 的 cache/ 子目录（固定白名单）") { sources.append(s) }
        return AgentDefinition(
            id: "omp",
            displayName: "OMP",
            symbolName: "waveform.path.ecg",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [".omp"],
            processExecutables: ["omp", "omp-worker"],
            exclusionNotes: [
                "未纳入：~/.omp/agent/blobs、sessions、profiles、run、logs、~/.omp/puppeteer 与 natives（运行时/浏览器）、配置与凭据。",
            ],
            sources: sources
        )
    }

    private static func deepSeekAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.deepseek.dsh"
        let appDir = "Library/Application Support/@deepseek-ai/dsh-desktop"
        let appSupport = ctx.exists(appDir)
        let bundleInfo = ctx.bundleEvidence(bundleID)
        guard appSupport || bundleInfo != nil else { return nil }
        var evidence: [String] = []
        if let bundleInfo { evidence.append(bundleInfo) }
        if appSupport { evidence.append("应用数据目录 ~/\(appDir)") }
        var sources = cefSources(ctx, ownerID: "deepseek", appRelativeDir: appDir, basisPrefix: "DeepSeek Harness 应用数据目录（~/\(appDir)）")
        if let s = cacheBundleSource(ctx, ownerID: "deepseek", bundleID: bundleID, basisPrefix: "DeepSeek Harness 专属系统缓存") { sources.append(s) }
        return AgentDefinition(
            id: "deepseek",
            displayName: "DeepSeek Harness",
            symbolName: "sparkle",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [appDir, "Library/Caches/\(bundleID)"],
            processExecutables: ["DeepSeek Harness"],
            exclusionNotes: [
                "未纳入：同一数据目录下的 Cookies、Local Storage、Session Storage、IndexedDB、blob_storage、配置、插件数据与账户信息。",
            ],
            sources: sources
        )
    }

    private static func grokAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let homeAnchor = ctx.exists(".grok")
        let execInfo = executableEvidence(ctx, names: ["grok"])
        guard homeAnchor || execInfo != nil else { return nil }
        var evidence: [String] = []
        if homeAnchor { evidence.append("专属主目录 ~/.grok") }
        if let execInfo { evidence.append(execInfo) }
        var sources: [SourceDefinition] = []
        if let s = source(ctx, id: "grok.home.marketplace-cache", owner: "grok", name: "Marketplace 缓存", kind: .cache, relative: ".grok/marketplace-cache", basis: "位于 Grok CLI 专属主目录 ~/.grok 的 marketplace-cache/ 子目录（固定白名单）") { sources.append(s) }
        return AgentDefinition(
            id: "grok",
            displayName: "Grok",
            symbolName: "bolt.circle",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [".grok"],
            processExecutables: ["grok"],
            exclusionNotes: [
                "未纳入：~/.grok/downloads（安装包）、bundled/bin（运行时）、sessions、memory-v2、logs、hooks、skills、auth/config。",
            ],
            sources: sources
        )
    }

    private static func grokBotAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.anysphere.sand"
        let appDir = "Library/Application Support/Grok Bot"
        let appSupport = ctx.exists(appDir)
        let bundleInfo = ctx.bundleEvidence(bundleID)
        guard appSupport || bundleInfo != nil else { return nil }
        var evidence: [String] = []
        if let bundleInfo { evidence.append(bundleInfo) }
        if appSupport { evidence.append("应用数据目录 ~/\(appDir)") }
        var sources = cefSources(ctx, ownerID: "grok-bot", appRelativeDir: appDir, basisPrefix: "Grok Bot 应用数据目录（~/\(appDir)）")
        if let s = cacheBundleSource(ctx, ownerID: "grok-bot", bundleID: bundleID, basisPrefix: "Grok Bot 专属系统缓存") { sources.append(s) }
        return AgentDefinition(
            id: "grok-bot",
            displayName: "Grok Bot",
            symbolName: "bubble.left.and.text.bubble.right",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [appDir, "Library/Caches/\(bundleID)"],
            processExecutables: ["Grok Bot"],
            exclusionNotes: [
                "未纳入：~/Library/Application Support/Grok Bot 下的 Cookies、Local Storage、Session Storage、Partitions、配置与凭据；~/.grokbot 整个目录不纳入。",
            ],
            sources: sources
        )
    }

    private static func openMausBotAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.openmausbot.app"
        let appDir = "Library/Application Support/openmausbot"
        let appSupport = ctx.exists(appDir)
        let bundleInfo = ctx.bundleEvidence(bundleID)
        guard appSupport || bundleInfo != nil else { return nil }
        var evidence: [String] = []
        if let bundleInfo { evidence.append(bundleInfo) }
        if appSupport { evidence.append("应用数据目录 ~/\(appDir)") }
        var sources = cefSources(ctx, ownerID: "openmausbot", appRelativeDir: appDir, basisPrefix: "OpenMausBot 应用数据目录（~/\(appDir)）")
        if let s = cacheBundleSource(ctx, ownerID: "openmausbot", bundleID: bundleID, basisPrefix: "OpenMausBot 专属系统缓存") { sources.append(s) }
        return AgentDefinition(
            id: "openmausbot",
            displayName: "OpenMausBot",
            symbolName: "paperplane.circle",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [appDir, "Library/Caches/\(bundleID)"],
            processExecutables: ["OpenMausBot"],
            exclusionNotes: [
                "未纳入：~/.openmausbot（bot 定义、SOUL/history、会话、task-workspaces、agent-browser-profiles、provider 与凭据）；应用数据目录下的配置/Cookies/凭据不纳入。",
            ],
            sources: sources
        )
    }

    private static func orcaAgent(_ ctx: DiscoveryContext) -> AgentDefinition? {
        let bundleID = "com.stablyai.orca"
        let appDir = "Library/Application Support/Orca"
        let appSupport = ctx.exists(appDir)
        let bundleInfo = ctx.bundleEvidence(bundleID)
        let homeAnchor = ctx.exists(".orca")
        let execInfo = executableEvidence(ctx, names: ["orca"])
        guard appSupport || bundleInfo != nil || homeAnchor || execInfo != nil else { return nil }
        var evidence: [String] = []
        if let bundleInfo { evidence.append(bundleInfo) }
        if appSupport { evidence.append("应用数据目录 ~/\(appDir)") }
        if homeAnchor { evidence.append("数据目录 ~/.orca") }
        if let execInfo { evidence.append(execInfo) }
        var sources = cefSources(ctx, ownerID: "orca", appRelativeDir: appDir, basisPrefix: "Orca 应用数据目录（~/\(appDir)）")
        if appSupport || bundleInfo != nil, let s = cacheBundleSource(ctx, ownerID: "orca", bundleID: bundleID, basisPrefix: "Orca 专属系统缓存") { sources.append(s) }
        return AgentDefinition(
            id: "orca",
            displayName: "Orca",
            symbolName: "water.waves",
            discoveryEvidence: evidence.joined(separator: "；"),
            ownershipRoots: [appDir, "Library/Caches/\(bundleID)"],
            processExecutables: ["Orca", "orca-provider-exec", "orca-terminal-helper", "orcad"],
            exclusionNotes: [
                "未纳入：Application Support/Orca 下的 Partitions、会话数据库、chat-scratch、terminal-history、profiles、plugins-data、签名凭据；~/.orca 下的 bot 定义、hook、脚本与密钥；orca-updater 更新包。",
                "Orca 的各 Bot 单独列在「Orca Bots」，仅归属各自 .cache，不并入本工具。",
            ],
            sources: sources
        )
    }

    // MARK: Orca bots

    private static func mapUnderlyingTool(_ raw: String) -> String {
        switch raw.lowercased() {
        case "antigravity", "agy": return "Antigravity"
        case "grok": return "Grok"
        case "claude", "claude-code": return "Claude Code"
        case "codex": return "Codex"
        case "omp": return "OMP"
        case "deepseek", "dsh": return "DeepSeek Harness"
        case "claude-agent-teams": return "Claude Agent Teams"
        case "opencode": return "OpenCode"
        case "opencode2": return "OpenCode 2"
        case "gemini": return "Gemini"
        case "cursor": return "Cursor"
        case "hermes": return "Hermes"
        case "aider": return "Aider"
        case "kiro": return "Kiro"
        case "copilot": return "Copilot"
        default: return raw
        }
    }

    private static func orcaBots(_ ctx: DiscoveryContext) -> [AgentDefinition] {
        let botsRelative = ".orca/bots"
        let botsDir = ctx.home.appendingPathComponent(botsRelative)
        let entries = InventoryMetadata.children(botsDir, limit: 256) {
            ctx.warnings.append("无法完整检查 Orca Bot 注册目录，部分 Bot 用量未知")
        }
        var bots: [AgentDefinition] = []
        for dirname in entries {
            if dirname.hasPrefix(".") { continue }
            let botRelative = "\(botsRelative)/\(dirname)"
            guard ctx.exists(botRelative) else { continue }
            guard let meta = readBotMetadata(ctx: ctx, botRelative: botRelative) else {
                ctx.warnings.append("部分 Orca Bot 注册信息无法核实，未归属相应缓存")
                continue
            }
            let cacheRelative = "\(botRelative)/.cache"
            var sources: [SourceDefinition] = []
            if ctx.hasSource(cacheRelative) {
                sources.append(SourceDefinition(
                    id: "orca.bot.\(dirname).cache",
                    ownerID: "orca-bot:\(dirname)",
                    bucket: .agent,
                    name: "Bot 缓存（.cache）",
                    kind: .cache,
                    relativePath: cacheRelative,
                    attributionBasis: "Orca 已注册 bot 目录（~/.orca/bots/\(dirname)/bot.json：name=\(meta.name), agent=\(meta.agent)）内的 .cache/；仅归属该 Bot，不并入底层工具 \(mapUnderlyingTool(meta.agent))"
                ))
            }
            let markerFull = ctx.home.appendingPathComponent(botRelative).path
            bots.append(AgentDefinition(
                id: "orca-bot:\(dirname)",
                displayName: meta.name,
                symbolName: "person.crop.circle.fill",
                isBot: true,
                roleLabel: "Orca Bot",
                parentToolID: "orca",
                underlyingTool: mapUnderlyingTool(meta.agent),
                providerID: meta.agent,
                discoveryEvidence: "Orca bot 注册元数据 ~/.orca/bots/\(dirname)/bot.json（name=\(meta.name), agent=\(meta.agent)）",
                ownershipRoots: [cacheRelative],
                processExecutables: [],
                processArgumentMarkers: [markerFull, "/.orca/bots/\(dirname)"],
                exclusionNotes: [
                    "仅纳入该 Bot 目录下的 .cache/；memory、SOUL/AGENTS/CLAUDE、prompts、sessions、skills、avatar 与工作区不纳入。",
                ],
                sources: sources
            ))
        }
        return bots
    }

    private struct Registration: Decodable {
        let name: String
        let agent: String
        let id: String
    }

    private static func readBotMetadata(ctx: DiscoveryContext, botRelative: String) -> Registration? {
        let url = ctx.home.appendingPathComponent("\(botRelative)/bot.json", isDirectory: false)
        guard let data = InventoryMetadata.read(url, limit: 262_144),
              let registration = try? JSONDecoder().decode(Registration.self, from: data),
              [registration.id, registration.name, registration.agent].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 256 &&
                      $0.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { return nil }
        return registration
    }

    // MARK: Shared and unattributed

    private static func sharedSources(_ ctx: DiscoveryContext) -> [SourceDefinition] {
        var result: [SourceDefinition] = []
        let specs: [(id: String, name: String, relative: String, kind: SourceKind, basis: String)] = [
            ("shared.npm.cacache", "npm 全局缓存", ".npm/_cacache", .cache,
             "共享缓存：npm 全局 _cacache，不归属任何 Agent，仅计入「共享」一次；不在自动清理白名单内"),
            ("shared.bun.cache", "Bun 全局缓存", ".bun/install/cache", .cache,
             "共享缓存：Bun 全局缓存，不归属任何 Agent，仅计入「共享」一次；不在自动清理白名单内"),
            ("shared.pip.cache", "pip 共享缓存", ".cache/pip", .cache,
             "共享缓存：pip 缓存，不归属任何 Agent，仅计入「共享」一次；不在自动清理白名单内"),
            ("shared.homebrew.cache", "Homebrew 共享缓存", "Library/Caches/Homebrew", .cache,
             "共享缓存：Homebrew 缓存目录，不归属任何 Agent，仅计入「共享」一次；不在自动清理白名单内"),
            ("shared.chrome.cache", "Chrome 浏览器缓存", "Library/Caches/Google/Chrome/Default/Cache", .cache,
             "共享浏览器缓存：不归属任何 Agent，仅计入「共享」一次；不自动清理"),
            ("shared.chrome.code-cache", "Chrome 浏览器代码缓存", "Library/Caches/Google/Chrome/Default/Code Cache", .cache,
             "共享浏览器缓存：不归属任何 Agent，仅计入「共享」一次；不自动清理"),
        ]
        for spec in specs {
            guard ctx.hasSource(spec.relative) else { continue }
            result.append(SourceDefinition(
                id: spec.id,
                ownerID: "shared",
                bucket: .shared,
                name: spec.name,
                kind: spec.kind,
                relativePath: spec.relative,
                attributionBasis: spec.basis
            ))
        }
        let uvRelative = ".cache/uv"
        if ctx.hasSource(uvRelative) {
            result.append(SourceDefinition(
                id: "shared.uv.cache",
                ownerID: "shared",
                bucket: .shared,
                name: "uv 共享缓存",
                kind: .cache,
                relativePath: uvRelative,
                attributionBasis: "共享缓存：uv 缓存目录，不归属任何 Agent，仅计入「共享」一次；仅由「一键清理」在空闲且超过 24 小时未使用时调用非强制 uv cache prune",
                maintenance: .uvPrune
            ))
        }
        return result
    }

    private static func unattributedSources(_ ctx: DiscoveryContext) -> [SourceDefinition] {
        var result: [SourceDefinition] = []
        let relative = ".gemini/tmp"
        if ctx.hasSource(relative) {
            result.append(SourceDefinition(
                id: "unattributed.gemini.tmp",
                ownerID: "unattributed",
                bucket: .unattributed,
                name: "共享 .gemini 临时区",
                kind: .temp,
                relativePath: relative,
                attributionBasis: "无可靠单 Agent 归属元数据：位于共享 ~/.gemini 主目录的 tmp/，内容混合；计入「未归属」，不推断所有者、不清理"
            ))
        }
        return result
    }

    // MARK: Public discovery

    public static func discover(environment: DiskPilotEnvironment) -> SourceCatalog {
        let ctx = DiscoveryContext(environment: environment)
        var agents: [AgentDefinition] = []
        for builder in [codexAgent, claudeCodeAgent, claudeDesktopAgent, antigravityAgent, ompAgent, deepSeekAgent, grokAgent, grokBotAgent, openMausBotAgent, orcaAgent] {
            if let agent = builder(ctx) { agents.append(agent) }
        }
        agents.append(contentsOf: orcaBots(ctx))
        let shared = sharedSources(ctx)
        let unattributed = unattributedSources(ctx)
        return SourceCatalog(
            agents: agents,
            sharedSources: shared,
            unattributedSources: unattributed,
            unattributedNotes: [
                "系统通用临时目录（$TMPDIR）与其它通用 tmp 不纳入扫描：不归属任何 Agent，也不参与清理。",
                "未归属路径仅计数展示，永不参与自动清理。",
            ],
            discoveryNotes: [
                "归属依据为当前专属目录、应用 bundle 元数据、偏好元数据与 Orca bot.json；不根据缓存位置或时间戳推断历史创建者。",
                "共享 npm、uv、浏览器缓存与通用临时文件不归属任何 Agent。",
            ],
            discoveredAt: ctx.now,
            discoveryWarnings: ctx.warnings.uniqued()
        )
    }
}
