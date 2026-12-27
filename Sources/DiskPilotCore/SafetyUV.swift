import Foundation
import Darwin

enum SafetyUV {
    /// Do not launch a project-local PATH shim, a script in a cache or a writable
    /// system executable. Homebrew symlinks must resolve into the uv formula.
    static func executable(_ candidate: URL, home: URL) -> URL? {
        guard let resolved = realpath(candidate.path, nil) else { return nil }
        defer { free(resolved) }
        let url = URL(fileURLWithPath: String(cString: resolved), isDirectory: false)
        let path = url.path
        let user = [".local/bin/uv", ".cargo/bin/uv"].map { home.appendingPathComponent($0).path }
        let installed = ["/usr/local", "/opt/homebrew"].contains { prefix in
            if path == prefix + "/bin/uv" { return true }
            let cellar = prefix + "/Cellar/uv/"
            guard path.hasPrefix(cellar), path.hasSuffix("/bin/uv") else { return false }
            return path.dropFirst(cellar.count).split(separator: "/").count == 3
        }
        guard installed || user.contains(path) else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid() || info.st_uid == 0,
              info.st_mode & 0o6022 == 0, access(path, X_OK) == 0 else { return nil }
        return url
    }

    static func locate(_ environment: DiskPilotEnvironment) -> URL? {
        guard let candidate = DiskPilotEngine.locateUV(environment: environment) else { return nil }
        if environment.uvExecutableOverride != nil, !(environment.uvPruner is ProcessUVPruner) {
            return candidate
        }
        return executable(candidate, home: environment.homeDirectory)
    }
}
