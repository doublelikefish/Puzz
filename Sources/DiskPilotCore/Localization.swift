import Foundation
import os

public enum AppLanguage: String, CaseIterable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case russian = "ru"
    case spanish = "es"
    case arabic = "ar"

    public var title: String {
        switch self {
        case .system: return tr("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        case .french: return "Français"
        case .russian: return "Русский"
        case .spanish: return "Español"
        case .arabic: return "العربية"
        }
    }

    public var rightToLeft: Bool {
        self == .arabic || (self == .system && PilotLanguage.current == Self.arabic.rawValue)
    }

    public var locale: Locale {
        guard self != .system else { return .autoupdatingCurrent }
        var parts = Locale.Components(identifier: rawValue)
        parts.region = Locale.autoupdatingCurrent.region
        return Locale(components: parts)
    }
}

/// Keep scan evidence and persisted messages independent of the UI language.
enum PilotLanguage {
    static let supported = [AppLanguage.english.rawValue] +
        AppLanguage.allCases.filter { $0 != .english && $0 != .system }.map(\.rawValue)
    static func resolve(_ preferences: [String]) -> String {
        Bundle.preferredLocalizations(from: supported, forPreferences: preferences).first ?? "en"
    }
    // The app has one UI language. Background diagnostics can read it while
    // the settings window switches languages. Keep whole messages consistent.
    private static let selection = OSAllocatedUnfairLock(initialState: AppLanguage.system)
    private static let systemLanguage = resolve(Locale.preferredLanguages)
    static var selected: AppLanguage { selection.withLock { $0 } }
    static var current: String {
        let language = selected
        return language == .system ? systemLanguage : language.rawValue
    }
    static func select(_ language: AppLanguage) {
        selection.withLock { $0 = language }
    }

    static func table(_ language: String) -> [String: String] {
        let resources = Bundle.main.resourceURL?.appendingPathComponent("\(language).lproj/Localizable.strings")
        let url: URL?
        if let resources, FileManager.default.fileExists(atPath: resources.path) {
            url = resources
        } else {
            url = Bundle.module.url(forResource: "Localizable", withExtension: "strings",
                                    subdirectory: nil, localization: language)
        }
        guard let url, let data = try? Data(contentsOf: url),
              let strings = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: String] else { return [:] }
        return strings
    }

    private static let tables = Dictionary(uniqueKeysWithValues: supported.map { ($0, table($0)) })

    static func format(_ key: String, _ arguments: [String], language: String = current) -> String {
        let template = tables[language]?[key] ?? key
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: Locale.autoupdatingCurrent, arguments: arguments)
    }

    // Older records and live catalog messages contain rendered phrases.
    // Match whole messages, retaining interpolated names and paths.
    static let templates: [(String, NSRegularExpression)] = {
        let keys = (tables["zh-Hans"] ?? [:]).keys.filter { $0.contains("%@") }.sorted { $0.count > $1.count }
        return keys.compactMap { key in
            let pattern = key.components(separatedBy: "%@")
                .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "(.+?)")
            guard let expression = try? NSRegularExpression(pattern: "^" + pattern + "$") else { return nil }
            return (key, expression)
        }
    }()

    static func diagnostic(_ text: String, depth: Int = 0, language: String = current) -> String {
        guard language != "zh-Hans", depth < 4 else { return text }
        if let translation = tables[language]?[text] { return translation }
        guard text.unicodeScalars.contains(where: { (0x4e00...0x9fff).contains($0.value) }) else { return text }
        let missing = "。磁盘读数不可用，未计算可用空间变化"
        if text.hasSuffix(missing) {
            return diagnostic(String(text.dropLast(missing.count)), depth: depth + 1, language: language) + format(missing, [], language: language)
        }
        let range = NSRange(text.startIndex..., in: text)
        for (key, regex) in templates {
            guard let match = regex.firstMatch(in: text, range: range) else { continue }
            let values = (1..<match.numberOfRanges).compactMap { index -> String? in
                guard let r = Range(match.range(at: index), in: text) else { return nil }
                let part = String(text[r])
                return part.hasPrefix("~/") || part.hasPrefix("/") ? part : diagnostic(part, depth: depth + 1, language: language)
            }
            if values.count == match.numberOfRanges - 1 { return format(key, values, language: language) }
        }
        if text.contains("；") {
            return text.components(separatedBy: "；").map { diagnostic($0, depth: depth + 1, language: language) }
                .joined(separator: language.hasPrefix("zh") ? "；" : " · ")
        }
        return text
    }
}

public func tr(_ key: String, _ arguments: Any...) -> String {
    PilotLanguage.format(key, arguments.map { value in
        if let count = value as? Int { return count.formatted() }
        return String(describing: value)
    })
}

public func localizedDetail(_ text: String) -> String {
    PilotLanguage.diagnostic(text)
}
