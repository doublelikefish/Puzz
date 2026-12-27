import Foundation
import Darwin

// MARK: - Process runner

struct ProcessRunOutput {
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var launchError: String?
}

enum ProcessRunner {
    static func run(
        executable: URL,
        arguments: [String],
        timeout: TimeInterval,
        environment: [String: String]? = nil
    ) -> ProcessRunOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment ?? ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        func failed(_ reason: String) -> ProcessRunOutput {
            ProcessRunOutput(exitCode: -1, stdout: "", stderr: "", timedOut: false, launchError: reason)
        }
        let pipes = [output, errors]
        var descriptors = pipes.map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        for descriptor in descriptors {
            guard fcntl(descriptor.fd, F_SETFL, O_NONBLOCK) == 0 else { return failed("无法准备进程输出") }
        }
        do { try process.run() } catch { return failed("无法启动检查工具") }
        // Drain both pipes on the calling worker. Never block on an inherited writer or
        // read a buffer concurrently with the writer after a timeout.
        let deadline = DispatchTime.now() + max(0.1, min(timeout, 120))
        var buffers = [Data(), Data()]
        var chunk = [UInt8](repeating: 0, count: 32_768)
        var incomplete = false
        defer { for pipe in pipes { try? pipe.fileHandleForReading.close() } }
        while process.isRunning || descriptors.contains(where: { $0.fd >= 0 }) {
            if DispatchTime.now() >= deadline {
                if process.isRunning { process.terminate() }
                return ProcessRunOutput(exitCode: -2, stdout: "", stderr: "", timedOut: true, launchError: nil)
            }
            let ready = poll(&descriptors, 2, 20)
            if ready < 0 && errno != EINTR {
                if process.isRunning { process.terminate() }
                return failed("无法读取进程输出")
            }
            if ready <= 0 { continue }
            for index in descriptors.indices where descriptors[index].revents != 0 {
                let count = Darwin.read(descriptors[index].fd, &chunk, chunk.count)
                if count > 0 {
                    if buffers[index].count + count <= 16 * 1024 * 1024 {
                        buffers[index].append(contentsOf: chunk.prefix(count))
                    } else { incomplete = true }
                } else if count == 0 {
                    descriptors[index].fd = -1
                } else if errno != EAGAIN && errno != EINTR {
                    incomplete = true
                    descriptors[index].fd = -1
                }
            }
        }
        guard !incomplete, process.terminationReason == .exit else { return failed("检查工具异常退出或输出不完整") }
        return ProcessRunOutput(
            exitCode: process.terminationStatus, stdout: String(decoding: buffers[0], as: UTF8.self),
            stderr: String(decoding: buffers[1], as: UTF8.self), timedOut: false, launchError: nil
        )
    }
}

// MARK: - ps + libproc process list

public struct RealProcessListProvider: ProcessListProviding {
    public init() {}

    public func snapshot() -> ProcessListResult {
        let psURL = URL(fileURLWithPath: "/bin/ps")
        let result = ProcessRunner.run(
            executable: psURL,
            arguments: ["-axww", "-o", "pid=,args="],
            timeout: 8.0,
            environment: nil
        )
        if let launchError = result.launchError {
            return .unavailable("无法执行 ps: \(launchError)")
        }
        if result.timedOut {
            return .unavailable("ps 超时")
        }
        if result.exitCode != 0 || !result.stderr.isEmpty || result.stdout.isEmpty {
            return .unavailable("ps 退出码 \(result.exitCode)")
        }

        var processes: [RunningProcess] = []
        for rawLine in result.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            guard let separator = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return .unavailable("进程列表格式不完整") }
            guard let pid = Int32(line[..<separator]) else { return .unavailable("无法读取进程编号") }
            let args = String(line[separator...]).trimmingCharacters(in: .whitespaces)
            guard !args.isEmpty else { return .unavailable("进程信息不完整") }

            var path: String?
            var buffer = [CChar](repeating: 0, count: 4096)
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            if length > 0 {
                path = String(cString: buffer)
            }
            if path == nil, let command = args.split(separator: " ").first {
                path = String(command)
            }
            // Only the bot registry marker is needed beyond the executable identity.
            let prefix = "/.orca/bots/"
            let marker = args.components(separatedBy: prefix).dropFirst().map { tail in
                prefix + tail.prefix(while: { !$0.isWhitespace && $0 != "/" })
            }.joined(separator: " ")
            processes.append(RunningProcess(pid: pid, executablePath: path, arguments: marker))
        }
        return processes.isEmpty ? .unavailable("未获取进程列表") : .ok(processes)
    }
}

// MARK: - lsof open-file inspection

public struct LsofOpenFileInspector: OpenFileInspecting {
    public var timeout: TimeInterval
    public var executablePath: String

    public init(timeout: TimeInterval = 8.0, executablePath: String = "/usr/sbin/lsof") {
        self.timeout = timeout
        self.executablePath = executablePath
    }

    public func openPaths(under root: URL) -> OpenFileCheckResult {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return .unavailable("未找到 lsof")
        }
        let result = ProcessRunner.run(
            executable: URL(fileURLWithPath: executablePath),
            arguments: ["-nP", "-Fpn", "+D", root.path],
            timeout: timeout,
            environment: nil
        )
        if let launchError = result.launchError {
            return .unavailable("lsof 启动失败: \(launchError)")
        }
        if result.timedOut {
            return .unavailable("lsof 超时")
        }
        if !result.stderr.isEmpty { return .unavailable("lsof 报告检查不完整") }
        if result.exitCode != 0 && result.exitCode != 1 {
            return .unavailable("lsof 退出码 \(result.exitCode)")
        }
        var paths: [String] = []
        for rawLine in result.stdout.split(separator: "\n", omittingEmptySubsequences: true) {
            guard rawLine.hasPrefix("n") else { continue }
            let path = String(rawLine.dropFirst())
            if !path.isEmpty {
                paths.append(path)
            }
        }
        if !paths.isEmpty {
            return .busy(paths.uniqued())
        }
        if result.exitCode == 1 && result.stdout.isEmpty {
            return .none
        }
        // Exit 0 without any path lines is ambiguous; fail closed.
        return .unavailable("lsof 输出不可解析")
    }
}

// MARK: - uv cache prune (non-forced)

public struct ProcessUVPruner: UVPruning {
    public init() {}

    public func prune(executable: URL, home: URL, cacheRoot: URL, timeout: TimeInterval) -> UVPruneOutcome {
        guard cacheRoot.path == home.appendingPathComponent(".cache/uv").path,
              SafetyUV.executable(executable, home: home) == executable,
              case .success(let chain) = FileTreeScanner.openChain(home: home, relativePath: ".cache/uv") else {
            return UVPruneOutcome(exitCode: -1, output: "", timedOut: false, launchError: "uv 路径无法验证")
        }
        chain.close()
        let environment = [
            "HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "UV_NO_CONFIG": "1", "UV_OFFLINE": "1", "UV_NO_PROGRESS": "1", "LC_ALL": "C"
        ]
        let result = ProcessRunner.run(
            executable: executable,
            arguments: ["cache", "prune"],
            timeout: timeout,
            environment: environment
        )
        let combined = [result.stdout, result.stderr]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = combined.count > 1200 ? String(combined.suffix(1200)) : combined
        return UVPruneOutcome(
            exitCode: result.exitCode,
            output: trimmed,
            timedOut: result.timedOut,
            launchError: result.launchError
        )
    }
}
