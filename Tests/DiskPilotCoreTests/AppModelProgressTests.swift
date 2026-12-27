import Combine
import Foundation
import Testing
@testable import DiskPilotCore

private final class RefreshGate: ProcessListProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var pause = false
    let resume = DispatchSemaphore(value: 0)

    func arm() {
        lock.lock()
        pause = true
        lock.unlock()
    }

    func snapshot() -> ProcessListResult {
        lock.lock()
        let shouldPause = pause
        pause = false
        lock.unlock()
        if shouldPause { _ = resume.wait(timeout: .now() + 10) }
        return .ok([])
    }
}

@Suite(.serialized)
@MainActor
struct AppModelProgressTests {
    @Test func doneDuringRefreshCannotRunAnotherCleanup() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let gate = RefreshGate()
        fixture.environment.processList = gate
        try fixture.write(".codex/cache/one.bin")
        try fixture.write(".claude/cache/kept.bin", old: false)
        let model = AppModel(environment: fixture.environment)
        await model.scan()
        var started = 0
        var percentages = [Int]()
        let startToken = model.$isCleaning.sink { if $0 { started += 1 } }
        let refreshToken = model.$isRefreshing.sink { if $0 { gate.arm() } }
        let progressToken = model.$cleanProgress.sink { if let percent = $0?.percentage { percentages.append(percent) } }
        defer { startToken.cancel(); refreshToken.cancel(); progressToken.cancel(); gate.resume.signal() }
        let request = Task { await model.runGeneralClean() }
        let deadline = Date().addingTimeInterval(75)
        while !model.isRefreshing && Date() < deadline {
            if model.scanError != nil { break }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        let receipt = try #require(model.receipt)
        #expect(!model.isCleaning && model.isRefreshing && model.isScanning)
        #expect(model.cleanProgress == nil)
        #expect(model.menuBarText == ByteText.compact(model.disk.freeBytes))
        model.dismissReceipt(id: UUID())
        #expect(model.receipt?.id == receipt.id)
        model.dismissReceipt(id: receipt.id)
        #expect(model.receipt == nil)
        let duplicate = await model.runGeneralClean()
        #expect(duplicate == nil)
        gate.resume.signal()
        let run = await request.value
        #expect(run?.id == receipt.id && run?.filesRemoved == 1)
        #expect(started == 1 && model.history.count == 1)
        #expect(!model.isWorking && !model.isCleaning && !model.isRefreshing)
        #expect(model.receipt == nil)
        #expect(percentages.first == 0 && percentages == percentages.sorted())
        #expect(fixture.store.loadScanRecords().count == 2)
    }

    @Test func resolvedSourcesIncludeSkipsAndRemainInOrder() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".codex/cache/a.bin")
        try fixture.write(".claude/cache/b.bin", old: false)
        let engine = DiskPilotEngine(environment: fixture.environment)
        let report = engine.scan(persist: false)
        var frames = [CleanProgress]()
        let result = engine.clean(scope: .general, using: report) { frames.append($0) }
        #expect(frames.compactMap(\.percentage) == [0, 50, 100])
        #expect(frames.first?.steps.allSatisfy { $0.outcome == nil } == true)
        for frame in frames {
            #expect(frame.steps.filter { $0.outcome != nil }.count == frame.completed)
            #expect(frame.steps.map(\.id) == result.outcomes.map(\.id))
        }
        let final = try #require(frames.last)
        #expect(final.currentStep == nil)
        #expect(final.steps.compactMap(\.outcome) == result.outcomes.map(\.outcome))
        #expect(final.steps.contains { $0.outcome == .skipped && $0.reason != nil })
        #expect(final.steps.contains { $0.outcome == .cleaned })
        #expect(CleanProgress(phase: "", completed: 0, total: 0, fraction: 0).percentage == nil)
    }

    @Test func allLanguagesHaveMatchingEntriesAndFormatSlots() {
        #expect(PilotLanguage.resolve(["en-US"]) == "en")
        #expect(PilotLanguage.resolve(["zh-Hant-HK"]) == "zh-Hant")
        #expect(PilotLanguage.resolve(["zh-Hans-CN"]) == "zh-Hans")
        for tag in ["ja-JP", "ko-KR", "fr-FR", "ru-RU", "es-MX", "ar-AE"] {
            #expect(PilotLanguage.resolve([tag]) == String(tag.prefix(2)))
        }
        #expect(PilotLanguage.resolve(["fi-FI"]) == "en")
        let base = PilotLanguage.table("zh-Hans")
        #expect(base.count > 350)
        for name in PilotLanguage.supported {
            let table = PilotLanguage.table(name)
            #expect(Set(table.keys) == Set(base.keys))
            for (key, value) in table {
                #expect(!value.isEmpty)
                let arguments = Array(repeating: "1", count: key.filter { $0 == "%" }.count)
                let rendered = PilotLanguage.format(key, arguments, language: name)
                #expect(!rendered.contains("%@") && !rendered.contains("$@") && !rendered.isEmpty)
                #expect(key.filter { $0 == "%" }.count == value.filter { $0 == "%" }.count, "\(name) · \(key)")
            }
        }
        #expect(PilotLanguage.format("共 %@ 项，已处理 %@ 项", ["10", "3"], language: "fr") == "3 sur 10 traités")
        #expect(PilotLanguage.format("共 %@ 项，已处理 %@ 项", ["10", "3"], language: "ja") == "10件中3件処理")
        #expect(PilotLanguage.table("zh-Hant")["设置"] == "設定")
        #expect(PilotLanguage.table("en")["完成"] == "Done")
        if PilotLanguage.current == "en" {
            #expect(localizedDetail("已完成 1 项清理") == "Cleaned: 1")
            #expect(localizedDetail("已完成 2 项清理，跳过 1 项") == "Cleaned: 2 · Skipped: 1")
            #expect(localizedDetail("扫描后缓存内容发生变化") == "Cache changed after the scan")
            #expect(localizedDetail("仅清理 Codex") == "Clean only Codex")
        }
    }
}
