import Foundation

/// A veto inside already approved roots. A filename is never proof of
/// disposability. These checks inspect metadata only and keep the entire tree.
enum ProtectedContent {
    private static let exactNames: Set<String> = [
        ".npmrc", ".pypirc", ".netrc", ".git-credentials", "authorized_keys", "known_hosts",
        "credentials.json", "keychain", "cookies", "web data", "local state", "current session",
        "last session", "current tabs", "last tabs", "secrets", "auth.json", ".env", "wallet",
        "skills", "plugins", ".vscode", ".idea", "node_modules", ".venv", "venv", ".hg", ".svn",
        "package.json", "package-lock.json", "pipfile", "gemfile", "makefile", "dockerfile",
        "go.mod", "go.sum", "cargo.lock", "poetry.lock", "uv.lock", "bun.lock", "yarn.lock",
        "desktop.ini", "vault", "databases", "keyrings", "profiles", "backups", "archives"
    ]

    private static let suffixes: Set<String> = [
        "swift", "m", "mm", "h", "c", "cpp", "hpp", "java", "go", "rs", "py", "rb", "php",
        "js", "jsx", "mjs", "cjs", "tsx", "vue", "svelte", "kt", "dart", "scala", "lua",
        "sh", "bash", "zsh", "fish", "ps1", "ipynb", "xcodeproj", "xcconfig", "pbxproj",
        "json", "json5", "ndjson", "yaml", "yml", "toml", "ini", "conf", "plist", "xml",
        "db", "db3", "sqlite-wal", "sqlite-shm", "db-wal", "db-shm", "realm", "mdb", "rdb",
        "kdbx", "keychain", "jks", "der", "crt", "cer", "p8", "ovpn", "gpg", "asc", "keystore",
        "bak", "backup", "zip", "7z", "rar", "tgz", "tar", "gz", "xz", "zst", "bz2",
        "txt", "tsv", "odt", "ods", "odp", "epub", "xls", "ppt", "eml", "mbox", "ics", "vcf",
        "gif", "webp", "tiff", "tif", "avif", "psd", "svg", "dng", "aac", "aiff", "m4a", "flac",
        "mpg", "m2v", "3g2", "ts", "vob", "mts", "webm", "mxf", "prproj", "imovielibrary",
        "gguf", "tflite", "mlpackage", "mlmodelc", "npz", "npy", "h5", "pkl", "safetensors",
        "ova", "ovf", "vhd", "vhdx", "qcow", "vmx", "utm", "sparseimage", "diskimage",
        "app", "pkg", "framework", "bundle", "dylib", "kext", "mobileprovision"
    ]

    static func matches(_ name: String) -> Bool {
        if SafetyPolicy.protected(name) { return true }
        let key = name.precomposedStringWithCompatibilityMapping.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if key != name && SafetyPolicy.protected(key) { return true }
        if exactNames.contains(key) || key.hasPrefix(".env.") || key.hasPrefix("id_ecdsa") ||
            key.hasPrefix("id_dsa") || key.hasPrefix("id_ed25519") { return true }
        return key.split(separator: ".", omittingEmptySubsequences: false).dropFirst()
            .contains { suffixes.contains(String($0)) }
    }
}
