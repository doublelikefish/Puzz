import Foundation
import Testing
@testable import DiskPilotCore
@testable import DiskPilot

@MainActor
@Suite(.serialized)
struct AppModelLanguageTests {
    @Test func changesAreLiveLocalAndIndependentOfCleanup() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let suite = "DiskPilot.language.test." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prior = PilotLanguage.selected
        defer { PilotLanguage.select(prior) }
        let path = try fixture.write(".codex/cache/object.bin")
        let model = AppModel(environment: fixture.environment, defaults: defaults)
        #expect(model.language == .system)
        let system = PilotLanguage.current
        model.preferences.theme = .classic
        model.preferences.excludedAgents = ["other"]
        model.preferences.showParticles = false
        model.preferences.reading = .estimate
        let settings = model.preferences
        await model.scan()
        let original = model.report?.createdAt
        let estimate = model.estimate.total
        let prefs = defaults.data(forKey: "DiskPilot.preferences.v1")
        let languages = Locale.preferredLanguages
        let message = "已完成 2 项清理，跳过 1 项"

        model.language = .simplifiedChinese
        #expect(tr("设置") == "设置")
        #expect(CacheGroup.apps.title == "应用缓存")
        #expect(localizedDetail(message) == message)
        #expect(model.menuBarText.contains("可清理"))
        model.language = .traditionalChinese
        #expect(tr("设置") == "設定")
        #expect(Destination.history.title == "清理記錄")
        #expect(CacheGroup.apps.title == "應用快取")
        #expect(localizedDetail(message) == "已完成 2 項清理，跳過 1 項")
        #expect(AppLanguage.system.title == "跟隨系統")
        let restored = AppModel(environment: fixture.environment, defaults: defaults)
        #expect(restored.language == .traditionalChinese)
        #expect(restored.preferences == settings)

        model.language = .english
        #expect(tr("设置") == "Settings")
        #expect(Destination.history.title == "History")
        #expect(localizedDetail(message) == "Cleaned: 2 · Skipped: 1")
        #expect(model.menuBarText.hasPrefix("Cleanable "))
        #expect(AppLanguage.allCases.map(\.title) == ["System Default", "简体中文", "繁體中文", "English",
                                                          "日本語", "한국어", "Français", "Русский", "Español", "العربية"])
        for locale in AppLanguage.allCases where locale != .system {
            model.language = locale
            #expect(PilotLanguage.current == locale.rawValue)
            #expect(model.language.rightToLeft == (locale == .arabic))
            #expect(tr("设置") == PilotLanguage.table(locale.rawValue)["设置"])
            #expect(AppModel(environment: fixture.environment, defaults: defaults).language == locale)
            #expect(model.preferences == settings)
        }
        model.language = .system
        #expect(PilotLanguage.current == system)
        #expect(Locale.preferredLanguages == languages)
        #expect(defaults.object(forKey: "DiskPilot.language.v1") == nil)
        #expect(defaults.data(forKey: "DiskPilot.preferences.v1") == prefs)
        #expect(model.preferences == settings && model.estimate.total == estimate)
        #expect(model.report?.createdAt == original)
        #expect(fixture.store.loadScanRecords().count == 1 && model.history.isEmpty)
        #expect(FileManager.default.fileExists(atPath: path.path))
    }

    @Test func invalidLanguageFallsBackWithoutLosingPreferences() throws {
        let fx = try AppModelFixture()
        defer { try? fx.dispose() }
        let prior = PilotLanguage.selected
        defer { PilotLanguage.select(prior) }
        let suite = "DiskPilot.language.test." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(environment: fx.environment, defaults: defaults)
        model.preferences.theme = .thermal
        model.preferences.excludedGroups = [.development]
        defaults.set("unsupported", forKey: "DiskPilot.language.v1")
        let restored = AppModel(environment: fx.environment, defaults: defaults)
        #expect(restored.language == .system)
        #expect(restored.preferences == model.preferences)
        #expect(PilotLanguage.current == PilotLanguage.resolve(Locale.preferredLanguages))
    }
}
