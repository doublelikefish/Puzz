import Foundation

/// Discovery is the authority. Neither a decoded report nor a fixture override can add
/// a path, an agent or a more permissive set of process checks to the execution plan.
struct SafetyPlan {
    struct Item {
        let agent: AgentDefinition?
        let source: SourceDefinition
        let expected: SourceScan?
    }

    enum Rejection: Error {
        case invalid(String)
        case stale
    }

    let items: [Item]
    let createdAt: Date
    let deadline: Date

    init(scope: CleanScope, catalog: SourceCatalog, report: ScanReport?,
         homeIdentity: FileIdentityKey, environment: DiskPilotEnvironment) throws {
        guard let report else { throw Rejection.stale }
        let age = environment.now().timeIntervalSince(report.createdAt)
        let lifetime = min(90, environment.maxPlanAge)
        guard age.isFinite, age >= 0, age <= lifetime else { throw Rejection.stale }
        guard report.homeIdentity == homeIdentity else { throw Rejection.invalid("扫描与执行的主目录身份不一致") }
        createdAt = report.createdAt
        deadline = createdAt.addingTimeInterval(lifetime)

        let selected: [AgentDefinition]
        let maintenance: [SourceDefinition]
        switch scope {
        case .general:
            selected = catalog.agents
            maintenance = catalog.sharedSources.filter { $0.maintenance != nil }
        case .agent(let id):
            guard let agent = catalog.agent(id), agent.id.utf8.elementsEqual(id.utf8) else {
                throw Rejection.invalid("未找到指定 Agent")
            }
            guard report.agent(id) != nil else { throw Rejection.stale }
            selected = [agent]
            maintenance = []
        }

        let listed = report.allSources
        guard Set(catalog.agents.map(\.id)).count == catalog.agents.count,
              Set(report.agents.map(\.id)).count == report.agents.count,
              Set(listed.map(\.id)).count == listed.count else {
            throw Rejection.invalid("Agent 或来源 ID 重复")
        }
        func matches(_ scan: SourceScan, _ source: SourceDefinition) -> Bool {
            let path = environment.homeDirectory.appendingPathComponent(source.relativePath, isDirectory: true).path
            return scan.id == source.id && scan.ownerID == source.ownerID && scan.bucket == source.bucket &&
                scan.kind == source.kind && scan.maintenance == source.maintenance &&
                scan.displayPath == source.displayPath && scan.path.utf8.elementsEqual(path.utf8)
        }

        let all = catalog.agents.flatMap(\.sources) + catalog.sharedSources + catalog.unattributedSources
        var candidates: [Item] = []
        for agent in selected {
            let snapshot = report.agent(agent.id)
            if let snapshot {
                guard snapshot.isBot == agent.isBot, snapshot.discoveryEvidence == agent.discoveryEvidence else {
                    throw Rejection.invalid("Agent 注册信息与扫描不一致")
                }
                for scan in snapshot.sources {
                    guard let source = agent.sources.first(where: { $0.id == scan.id }), matches(scan, source) else {
                        throw Rejection.invalid("扫描来源与当前专属目录不一致")
                    }
                }
            }
            for source in agent.sources {
                guard Self.owned(source, by: agent) else { throw Rejection.invalid("专属路径或归属校验失败") }
                // Keep absent entries only for a skip reason. They never reach a tree walk.
                let expected = snapshot?.sources.first { $0.id == source.id }
                candidates.append(Item(agent: agent, source: source, expected: expected))
            }
        }
        for source in maintenance {
            guard Self.isUV(source) else { throw Rejection.invalid("无效的共享维护来源") }
            let expected = report.shared.first { matches($0, source) }
            candidates.append(Item(agent: nil, source: source, expected: expected))
        }
        let authority = environment.catalogOverride == nil ? catalog : AgentCatalog.discover(environment: environment)
        for item in candidates {
            guard Self.authorized(item, in: authority), Self.disjoint(item.source, from: all) else {
                throw Rejection.invalid("来源未经注册、重复或与其他范围重叠")
            }
        }
        items = candidates
    }

    private static func owned(_ source: SourceDefinition, by agent: AgentDefinition) -> Bool {
        source.ownerID == agent.id && source.bucket == .agent && source.maintenance == nil &&
        PathRules.components(of: source.relativePath) != nil &&
        agent.ownershipRoots.contains { root in
            PathRules.components(of: root) != nil &&
            PathRules.isInsideOrEqual(relativePath: source.relativePath, of: root)
        }
    }

    private static func isUV(_ source: SourceDefinition) -> Bool {
        source.bucket == .shared && source.ownerID == "shared" && source.id == "shared.uv.cache" &&
        source.relativePath == ".cache/uv" && source.maintenance == .uvPrune && source.kind == .cache
    }

    private static func disjoint(_ source: SourceDefinition, from all: [SourceDefinition]) -> Bool {
        let path = source.relativePath.lowercased()
        guard all.filter({ $0.id == source.id }).count == 1 else { return false }
        return !all.contains { other in
            guard other.id != source.id else { return false }
            let candidate = other.relativePath.lowercased()
            return PathRules.isInsideOrEqual(relativePath: candidate, of: path) ||
                PathRules.isInsideOrEqual(relativePath: path, of: candidate)
        }
    }

    static func authorized(_ item: Item, in current: SourceCatalog) -> Bool {
        let source = item.source
        let all = current.agents.flatMap(\.sources) + current.sharedSources + current.unattributedSources
        guard disjoint(source, from: all) else { return false }
        guard let agent = item.agent else {
            return isUV(source) && current.sharedSources.contains(source)
        }
        guard let fresh = current.agent(agent.id),
              current.agents.filter({ $0.id == agent.id }).count == 1,
              fresh.ownershipRoots == agent.ownershipRoots,
              fresh.processExecutables == agent.processExecutables,
              fresh.processArgumentMarkers == agent.processArgumentMarkers,
              fresh.isBot == agent.isBot, fresh.discoveryEvidence == agent.discoveryEvidence,
              fresh.sources.contains(source), owned(source, by: fresh) else { return false }
        return true
    }
}

// An unexpected protected marker vetoes the entire cache. This is a second line of
// defense inside the dedicated roots, never a way to classify a general directory.
enum SafetyPolicy {
    private static let protectedNames: Set<String> = [
        "auth", "token", "tokens", "credential", "credentials", "secret", "secrets", "keychain",
        "password", "passwords", "ssh", "gnupg", "env", "cookies", "history", "histories", "logs",
        "session", "sessions", "memory", "memories", "prompt", "prompts", "conversation", "conversations",
        "chat", "chats", "transcript", "transcripts", "workspace", "workspaces", "project", "projects",
        "git", "svn", "hg", "repositories", "repo", "repos", "models", "model", "weights", "checkpoints",
        "profile", "profiles", "default", "bookmarks", "config", "settings", "preferences", "userdata",
        "documents", "downloads", "desktop", "personal", "photos", "pictures", "movies", "videos", "video",
        "docker", "containers", "vm", "vms", "swap", "swapfile", "snapshot", "snapshots", "volumes",
        "tmp", "temp", "backups", "private", "id_rsa", "id_ed25519", "local storage", "login data",
        "soul", "agents", "apikey", "keychains", "gitconfig", "indexeddb", "leveldb",
        "browser", "chrome", "firefox", "safari", "icloud", "mail", "messages", "contacts", "photoslibrary"
    ]
    private static let protectedExtensions: Set<String> = [
        "mov", "mp4", "mkv", "avi", "webm", "m4v", "mxf", "mpg", "mpeg", "mts", "m2ts", "ts",
        "flv", "wmv", "3gp", "vob", "hevc", "r3d", "braw", "fcpbundle", "prproj", "drp",
        "p12", "pfx", "key", "pem", "keychain-db", "gguf", "ggml", "safetensors", "pt", "pth",
        "onnx", "ckpt", "mlmodel", "vmdk", "qcow2", "vdi", "pvm", "vmwarevm", "sparsebundle",
        "dmg", "iso", "code-workspace", "xcodeproj", "xcworkspace", "pages", "numbers", "keynote",
        "md", "jsonl", "sqlite", "sqlite3", "log", "sql", "csv", "pdf", "doc", "docx", "xlsx", "pptx", "rtf", "heic", "raw", "jpg", "jpeg", "png", "wav", "mp3"
    ]

    static func protected(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix(".diskpilot-") || lower.hasPrefix("swapfile") || lower.hasPrefix("id_rsa") ||
            lower.hasPrefix("id_ed25519") || lower.hasPrefix("api_key") ||
            protectedExtensions.contains((lower as NSString).pathExtension) { return true }
        return protectedNames.contains(lower) ||
            lower.split(whereSeparator: { "._- ".contains($0) }).contains { protectedNames.contains(String($0)) }
    }
}
