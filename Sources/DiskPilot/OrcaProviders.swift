import AppKit
import SwiftUI
import Darwin
import DiskPilotCore
import Foundation

/// An available launcher is neither a cache owner nor proof of past use.
struct OrcaProviders: Equatable, Sendable {
    struct Entry: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let name: String
    }

    private struct Response: Decodable {
        struct Result: Decodable { let agents: [Entry] }
        let ok: Bool
        let result: Result
    }

    static let byteLimit = 128 * 1024
    let entries: [Entry]

    init?(data: Data) {
        guard data.count <= Self.byteLimit,
              let response = try? JSONDecoder().decode(Response.self, from: data),
              response.ok, response.result.agents.count <= 256 else { return nil }
        var ids = Set<String>()
        for item in response.result.agents {
            guard !item.id.isEmpty, item.id.utf8.count <= 128,
                  item.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.:".contains($0)) }),
                  !item.name.trimmingCharacters(in: .whitespaces).isEmpty, item.name.utf8.count <= 256,
                  item.name.rangeOfCharacter(from: .controlCharacters) == nil,
                  ids.insert(item.id.lowercased()).inserted else { return nil }
        }
        entries = response.result.agents.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func provider(for bot: AgentScan) -> Entry? {
        guard bot.isBot, let id = bot.providerID?.lowercased() else { return nil }
        if let exact = entries.first(where: { $0.id.lowercased() == id }) { return exact }
        let aliases = ["claude-code": "claude", "agy": "antigravity", "deepseek": "dsh"]
        return entries.first { $0.id.lowercased() == aliases[id] }
    }

    static func local() -> Self? {
        let bundle = "/Applications/Orca.app"
        let path = bundle + "/Contents/Resources/bin/orca"
        guard ProcessInfo.processInfo.environment["DISKPILOT_HOME"] == nil,
              NSRunningApplication.runningApplications(withBundleIdentifier: "com.stablyai.orca")
                .contains(where: { $0.bundleURL?.path == bundle && !$0.isTerminated }),
              URL(fileURLWithPath: path).resolvingSymlinksInPath().path == path,
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["agent", "installed", "--environment", "local", "--json"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["HOME": NSHomeDirectory(), "USER": NSUserName(),
                               "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(),
                               "LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let reader = pipe.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        do { try process.run() } catch { return nil }
        defer {
            try? reader.close()
            if process.isRunning { process.terminate() }
        }
        let limit = ProcessInfo.processInfo.systemUptime + 5
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < limit {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n > 0 {
                guard bytes.count + n <= byteLimit else { return nil }
                bytes.append(contentsOf: buffer.prefix(n))
            } else if n == 0 && !process.isRunning {
                guard process.terminationStatus == 0 else { return nil }
                return Self(data: bytes)
            } else {
                if n < 0 && errno != EAGAIN && errno != EINTR { return nil }
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
        return nil
    }
}

struct ProviderList: View {
    let providers: OrcaProviders?
    let loading: Bool
    let bots: [AgentScan]

    var body: some View {
        GroupBox {
            DisclosureGroup {
                if let providers {
                    Text(tr("仅列出 Orca 可启动的工具。缓存按实际来源单独统计。"))
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                    ForEach(providers.entries) { entry in
                        let linked = bots.filter { providers.provider(for: $0) == entry }
                        HStack {
                            Text(entry.name)
                            Spacer()
                            if !linked.isEmpty {
                                Text(linked.map(\.displayName).joined(separator: " · "))
                                    .foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            }
                        }.padding(.vertical, 4)
                    }
                } else if !loading {
                    Text(tr("未取得本机 Orca 列表，Bot 的工具名称来自注册信息。"))
                        .foregroundStyle(.secondary).padding(.vertical, 6)
                }
            } label: {
                HStack {
                    Label(tr("可用 Provider"), systemImage: "cpu").fontWeight(.medium)
                    Spacer()
                    if let providers { Text(providers.entries.count.formatted()).monospacedDigit() }
                    else { Text(loading ? tr("检查中") : tr("可用性未知")).foregroundStyle(.secondary) }
                }
            }.padding(8)
        }.accessibilityIdentifier("agents.providers")
    }
}
