import AppKit
import SwiftUI
import Testing
import DiskPilotCore
@testable import DiskPilot

// Supply active control colors without activating the app or showing a window.
@MainActor
private final class FixtureApplication: NSApplication {
    override var isActive: Bool { true }
}

@MainActor
private final class FixtureWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@Suite(.serialized)
@MainActor
struct AppModelLayoutTests {
    @Test func heldSourcesLookDifferentFromEmptyOrReady() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        fixture.environment.processList = StaticProcessListProvider(processes: [
            RunningProcess(pid: 500_201, executablePath: "/synthetic/Codex", arguments: ""),
            RunningProcess(pid: 500_202, executablePath: "/synthetic/claude", arguments: "")
        ])
        try fixture.write(".codex/cache/old", bytes: 7_000_000)
        try fixture.write(".claude/cache/old", bytes: 4_000_000)
        try fixture.write(".codex/.tmp/old.log")
        try fixture.write("Library/Application Support/Codex/Cache/changed", bytes: 500_000, old: false)
        try fixture.write(".npm/_cacache/content", bytes: 3_000_000)
        _ = FixtureApplication.shared
        let model = AppModel(environment: fixture.environment)
        let original = model.language
        defer { model.language = original }
        let nav = Navigation()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let icon = NSImage(contentsOf: root.appendingPathComponent("Resources/Puzz.svg"))
        let panel = StatusPanel(model: model, icon: icon) { nav.show($0) }
        let detail = DetailView(model: model, navigation: nav)
        await model.scan()
        #expect(model.showsHeldUsage)
        #expect(model.cacheReview.groups.map(\.id) == [.ownerRunning, .recent, .protectedData, .readOnly])
        for language in AppLanguage.allCases where language != .system {
            model.language = language
            let code = language.rawValue
            for theme in PilotPreferences.Theme.allCases {
                model.preferences.theme = theme
                try render(panel, name: "held-" + code + "-" + theme.rawValue)
            }
            try render(detail, name: "held-details-" + code, size: NSSize(width: 630, height: 650))
            try render(detail, name: "held-small-" + code, size: NSSize(width: 530, height: 380), dark: true)
        }
        #expect(model.history.isEmpty && model.estimate.total == 0)
    }

    @Test func discoverStorageWithoutInflatingTheReadyAmount() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".orbit/cache-v2/blob", bytes: 101_000_000)
        try fixture.write("Library/Caches/io.example.Lens/content", bytes: 5_000_000)
        try fixture.write("Library/Application Support/Nimbus/Code Cache/data", bytes: 300_000)
        try fixture.write("Projects/Sample/coverage/report", bytes: 500_000)
        try fixture.write(".codex/cache/allowed", bytes: 7_000_000)
        _ = FixtureApplication.shared
        let model = AppModel(environment: fixture.environment)
        let original = model.language
        defer { model.language = original }
        let navigation = Navigation()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let icon = NSImage(contentsOf: root.appendingPathComponent("Resources/Puzz.svg"))
        let panel = StatusPanel(model: model, icon: icon) { navigation.show($0) }
        let detail = DetailView(model: model, navigation: navigation)
        model.preferences.theme = .thermal
        await model.scan()
        let deadline = Date().addingTimeInterval(20)
        while model.discoveringStorage && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.additionalStorageHint != nil)
        #expect(model.storageDiscovery?.findings.count == 3)
        #expect(model.estimate.total > 0 && model.estimate.total < 8_000_000)
        model.surveyHome()
        while model.surveying && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(model.survey?.buildOutputs.count == 1)
        for language in AppLanguage.allCases where language != .system {
            model.language = language
            let suffix = language.rawValue
            try render(panel, name: "extra-menu-" + suffix)
            try render(detail, name: "extra-storage-" + suffix, size: NSSize(width: 630, height: 675))
            try render(detail, name: "extra-small-" + suffix, size: NSSize(width: 530, height: 380), dark: true)
        }
        #expect(model.history.isEmpty)
    }

    @Test func partialCheckShowsVerifiedBytesAndLinksToTheCause() async throws {
        var fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        fixture.environment.inventoryLimits = InventoryLimits(entriesPerSource: 1)
        try fixture.write(".codex/cache/one")
        try fixture.write(".codex/cache/two")
        try fixture.write("Library/Application Support/Codex/Cache/ready", bytes: 1753088)
        _ = FixtureApplication.shared
        let model = AppModel(environment: fixture.environment)
        let original = model.language
        defer { model.language = original }
        let navigation = Navigation()
        let panel = StatusPanel(model: model) { navigation.show($0) }
        model.language = .simplifiedChinese
        model.preferences.theme = .thermal
        model.start()
        defer { model.stop() }
        try render(panel, name: "checking-sources")
        await model.scan()
        try render(DetailView(model: model, navigation: navigation), name: "partial-causes",
                   size: NSSize(width: 624, height: 530))
        for language in AppLanguage.allCases where language != .system {
            model.language = language
            for theme in PilotPreferences.Theme.allCases {
                model.preferences.theme = theme
                try render(panel, name: "partial-" + language.rawValue + "-" + theme.rawValue)
            }
        }
        #expect(model.verifiedSelection != nil && model.history.isEmpty)
        #expect(fixture.store.loadScanRecords().count == 1)
    }

    @Test func nativePopoverAndResizableWindow() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let model = AppModel(environment: fixture.environment)
        let navigation = Navigation()
        let detail = DetailView(model: model, navigation: navigation)
        _ = FixtureApplication.shared
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let mark = try #require(NSImage(contentsOf: root.appendingPathComponent("Resources/Puzz.svg")))
        let popover = StatusPanel(model: model, icon: mark) { navigation.destination = $0 }
        let small = NSSize(width: 580, height: 400)
        await model.scan()
        try render(detail, name: "empty", size: small)
        try render(popover, name: "popover-empty")
        model.preferences.theme = .classic
        try render(popover, name: "classic-empty")
        model.preferences.theme = .thermal

        try fixture.write(".codex/cache/one.bin", bytes: 1835008)
        try fixture.write("Library/Caches/com.openai.codex/data.bin", bytes: 2621440)
        try fixture.write("Library/Application Support/Codex/CachedExtensionVSIXs/tool.vsix", bytes: 1441792)
        try fixture.write(".codex/.tmp/two.bin", old: false)
        try fixture.write(".claude/cache/three.bin", old: false)
        try fixture.write(".npm/_cacache/four.bin")
        try fixture.write(".gemini/tmp/five.bin")
        await model.scan()
        try render(popover, name: "popover")
        try render(popover, name: "popover-dark", dark: true)
        let estimate = model.estimate
        for theme in PilotPreferences.Theme.allCases {
            model.preferences.theme = theme
            #expect(model.estimate == estimate)
            let sample = ThemePreview(theme: theme, appearance: .system, previewID: nil, motion: false)
            try render(sample.frame(width: 316), name: "preview-" + theme.rawValue)
        }
        model.preferences.theme = .scatter
        try render(popover, name: "scatter")
        try render(popover, name: "scatter-dark", dark: true)
        model.preferences.theme = .thermal
        model.preferences.printerAppearance = .light
        try render(popover, name: "thermal-light", dark: true)
        model.preferences.printerAppearance = .dark
        try render(popover, name: "thermal-dark")
        model.preferences.printerAppearance = .system
        #expect(model.history.isEmpty && model.receipt == nil)
        #expect(fixture.store.loadScanRecords().count == 2)
        model.preferences.theme = .classic
        try render(popover, name: "classic")
        model.preferences.theme = .thermal
        try render(detail, name: "overview", size: NSSize(width: 624, height: 560))
        navigation.destination = .agents
        try render(detail, name: "agents", size: NSSize(width: 624, height: 560))
        try render(PreferencesView(model: model), name: "preferences", size: NSSize(width: 490, height: 490))
        navigation.show(.settings)
        try render(detail, name: "unified-settings", size: NSSize(width: 530, height: 380))
        navigation.returnToStorage()
        try render(PreferencesView(model: model),
                   name: "theme-small", size: NSSize(width: 425, height: 256), dark: true)
        try render(PreferencesView(model: model, page: 1), name: "scope-short", size: NSSize(width: 425, height: 254))
        try render(PreferencesView(model: model, page: 2), name: "advanced", size: NSSize(width: 490, height: 405))
        try render(detail, name: "small", size: small, dark: true)

        // The real result must come from the fixture-only model, never demo values.
        try fixture.write(".codex/cache/late.bin")
        let result = await model.runGeneralClean()
        #expect(result?.filesRemoved == 2)
        #expect((result?.skipped.count ?? 0) > 0)
        #expect(model.receipt?.strip.removed == result?.bytesRemoved)
        let receipt = try #require(model.receipt)
        #expect(receipt.strip.removed > 0 && receipt.strip.removed < receipt.strip.total)
        try render(popover, name: "popover-motion")
        navigation.show(.history)
        try render(detail, name: "history-summary", size: NSSize(width: 620, height: 540))
        model.preferences.showParticles = false
        try render(popover, name: "popover-result", dark: true)
        model.dismissReceipt()
        try render(popover, name: "after-dismiss")
        for _ in 1...2 {
            let run = CleanResult(
                scope: CleanScopeRecord(kind: "agent", agentID: "codex", label: "仅清理 Codex"),
                startedAt: Date(), finishedAt: Date(), outcome: .completed, message: "已完成 1 项清理",
                bytesRemoved: 9999999, filesRemoved: 8, diskFreeBefore: 1024000000, diskFreeAfter: 1023000000,
                diskTotalBytes: 2000000000, outcomes: [], duration: 0.5, maintenanceInvoked: false
            )
            fixture.store.appendHistory(run)
        }
        let reloaded = AppModel(environment: fixture.environment)
        await reloaded.scan()
        #expect(reloaded.receipt == nil)
        try render(StatusPanel(model: reloaded, icon: mark, open: { _ in }), name: "reopen", dark: true)
        let withHistory = DetailView(model: reloaded, navigation: navigation)
        for page in [Destination.shared, .apps, .history, .safety] {
            navigation.destination = page
            try render(withHistory, name: String(describing: page), size: small, dark: true)
        }
    }

    @Test func generalColumnsAndMenuArtwork() throws {
        _ = FixtureApplication.shared
        let mark = PuzzMark.menuImage()
        #expect(mark.isTemplate && mark.size == NSSize(width: 20, height: 18))
        #expect(mark.accessibilityDescription == "Puzz")
        let data = try #require(mark.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: data))
        let ink = (0..<bitmap.pixelsWide).flatMap { x in
            (0..<bitmap.pixelsHigh).map { y in bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 }
        }
        #expect(ink.contains { $0 > 0.85 } && ink.contains { $0 == 0 })
        for width in stride(from: 530, through: 900, by: 1) {
            let available = ControlLayout.contentWidth(for: CGFloat(width))
            let layout = GeneralLayout(size: NSSize(width: available, height: 287))
            #expect(layout.preview >= 200 && layout.fields >= 288)
            #expect(layout.control <= layout.preview)
            #expect(layout.fields + layout.gap + layout.preview == available)
            #expect(available == min(720, CGFloat(width - (width < 610 ? 24 : 40))))
            #expect(ControlLayout.quitTarget < layout.control / 4)
            #expect(layout.row * 5 + 16 < 238)
        }
    }

    @Test func localizedSettingsAndToolbarFitAllThemes() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        _ = FixtureApplication.shared
        let model = AppModel(environment: fixture.environment)
        let original = model.language
        defer { model.language = original }
        let navigation = Navigation()
        let compact = NSSize(width: 530, height: 380)
        let normal = NSSize(width: 636, height: 572)
        let wide = NSSize(width: 800, height: 650)
        let detail = DetailView(model: model, navigation: navigation)
        for language in AppLanguage.allCases where language != .system {
            model.language = language
            #expect(!tr("退出 Puzz").isEmpty)
            for title in [tr("统计主目录"), tr("停止统计"), tr("重新统计"), tr("仅清理此 Agent"), tr("预览")] {
                let width = NSHostingController(rootView: Text(title).fixedSize()).view.fittingSize.width
                #expect(width <= ControlLayout.actionLabel, "\(title) needs \(width) points")
            }
            for title in [Destination.overview.title, Destination.history.title, Destination.settings.title] {
                let width = NSHostingController(rootView: Text(title).fontWeight(.semibold).fixedSize())
                    .view.fittingSize.width
                #expect(width <= ControlLayout.contentWidth(for: compact.width) / 3)
            }
            for theme in PilotPreferences.Theme.allCases {
                model.preferences.theme = theme
                navigation.show(.settings)
                let key = "general-" + language.rawValue + "-" + theme.rawValue
                try render(detail, name: key, size: normal)
                try render(detail, name: key + "-small", size: compact, dark: true)
            }
            try render(detail, name: "settings-wide-" + language.rawValue, size: wide)
            navigation.show(.apps)
            try render(detail, name: "navigation-" + language.rawValue, size: compact)
            navigation.show(.history)
            try render(detail, name: "navigation-wide-" + language.rawValue, size: wide)
        }
        #expect(model.report == nil && model.history.isEmpty)
        #expect(fixture.store.loadScanRecords().isEmpty)
    }

    @Test func themeMigrationDoesNotChangeCleanupSelection() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        let suite = "DiskPilot.theme." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = """
        {"reading":"icon","showParticles":false,"excludedGroups":["apps"],
         "excludedAgents":["codex"],"includeTemporary":false}
        """
        defaults.set(Data(legacy.utf8), forKey: "DiskPilot.preferences.v1")
        let model = AppModel(environment: fixture.environment, defaults: defaults)
        #expect(model.preferences.theme == .thermal)
        #expect(model.preferences.printerAppearance == .system)
        #expect(model.preferences.excludedGroups == [.apps])
        #expect(model.preferences.excludedAgents == ["codex"])
        #expect(!model.preferences.includeTemporary && !model.preferences.showParticles)
        #expect(model.preferences.reading == .icon)
        model.preferences.printerAppearance = .dark
        model.preferences.theme = .classic
        let next = AppModel(environment: fixture.environment, defaults: defaults)
        #expect(next.preferences == model.preferences)
        #expect(next.preferences.theme == .classic)
        #expect(next.preferences.printerAppearance == .dark)
        next.preferences.theme = .scatter
        let last = AppModel(environment: fixture.environment, defaults: defaults)
        #expect(last.preferences.theme == .scatter && last.preferences.printerAppearance == .dark)
        #expect(last.preferences.excludedAgents == ["codex"] && !last.preferences.includeTemporary)
        #expect(next.history.isEmpty && next.report == nil)
    }

    @Test func singleAgentReceiptAndProofStayReadOnly() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".codex/cache/one.bin")
        let model = AppModel(environment: fixture.environment)
        _ = FixtureApplication.shared
        await model.scan()
        let before = model.estimate.total
        #expect(before > 0)
        let proof = ThemePreview(theme: .thermal, appearance: .system, previewID: UUID(), motion: false)
        try render(proof.frame(width: 316), name: "proof")
        #expect(model.printEvent == .idle && model.history.isEmpty && model.estimate.total == before)
        let result = try #require(await model.cleanAgent("codex"))
        #expect(result.scope.agentID == "codex")
        #expect(model.printEvent == .receipt(result.id))
        #expect(model.printerLight == .ready)
        let nav = Navigation()
        nav.destination = .agents
        let detail = DetailView(model: model, navigation: nav)
        try render(detail, name: "agent-ticket", size: NSSize(width: 530, height: 380))
        model.dismissReceipt(id: result.id)
        #expect(model.printEvent == .idle && model.history.count == 1)
    }

    @Test func settingsReturnAndPrintTiming() {
        let navigation = Navigation()
        navigation.destination = .agents
        navigation.show(.settings)
        #expect(navigation.storage == .agents && navigation.destination == .settings)
        navigation.show(.history)
        #expect(navigation.storage == .agents && navigation.destination == .history)
        navigation.returnToStorage()
        #expect(navigation.destination == .agents)
        for event in [PrintEvent.started, .receipt(UUID()), .test(UUID())] {
            let samples = (0...100).map { event.feed(at: event.duration * Double($0) / 100) }
            #expect(samples == samples.sorted())
            #expect(samples.first == 0 && samples.last == 1)
            #expect(event.feed(at: event.duration * 2) == 1)
        }
        #expect(PrintEvent.idle.feed(at: 0) == 1)
        #expect(PrintEvent.line(1).feed(at: 0.12) > 0.95)
    }

    @Test func measuredFeedStopsBetweenLinesAndNeverRunsBackwards() {
        let positions = PrintEvent.stops([-100, 13, 38, 63, 88])
        #expect(positions.count == 6)
        for (actual, expected) in zip(positions, [0, 0.15, 0.40, 0.65, 0.90, 1]) {
            #expect(abs(actual - expected) < 0.0001)
        }
        let event = PrintEvent.test(UUID())
        let samples = (0...360).map { event.feed(at: Double($0) / 100, stops: positions) }
        #expect(samples == samples.sorted())
        #expect(samples.first == 0 && samples.last == 1)
        for stop in positions.dropFirst().dropLast() {
            #expect(samples.filter { abs($0 - stop) < 0.0001 }.count > 9)
        }
        #expect(PrintEvent.line(4).feed(at: 0.2) == 1)
        #expect(PrintEvent.receipt(UUID()).duration > 2)
        #expect(PrintEvent.stops([]).isEmpty)
    }

    @Test func lampAndImpressionAreStableWhenMotionStops() throws {
        let bright = PrinterLight.working.intensity(at: 0, moving: true)
        let dim = PrinterLight.working.intensity(at: 0.32, moving: true)
        #expect(bright > dim + 0.4)
        for light in [PrinterLight.ready, .checking, .working, .warning] {
            #expect(light.intensity(at: 0, moving: false) == light.intensity(at: 0.3, moving: false))
        }
        let id = UUID()
        #expect(PrintEvent.test(id).impression == PrintEvent.receipt(id).impression)
        let texture = try #require(ThermalInk.texture)
        let data = try #require(texture.dataProvider?.data)
        let bytes = data as Data
        #expect(bytes.min() == 27 && (bytes.max() ?? 0) > 220)
        #expect(bytes.filter { $0 < 100 }.count < bytes.count / 12)
        #expect(Destination.categories == CacheGroup.allCases.map(\.destination))
    }

    @Test func printedRowsUseTheRealPlanAndStopAtTheCurrentSource() throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        try fixture.write(".codex/cache/one.bin")
        try fixture.write(".claude/cache/held.bin", old: false)
        let engine = DiskPilotEngine(environment: fixture.environment)
        var frames: [CleanProgress] = []
        let result = engine.clean(scope: .general, using: engine.scan(persist: false)) { frames.append($0) }
        let first = try #require(frames.first)
        #expect(PrintedProgress.visibleRows(first).map(\.id) == [first.steps[0].id])
        let second = try #require(frames.first { $0.completed == 1 })
        let lines = PrintedProgress.visibleRows(second)
        #expect(lines.count == 2 && lines.first?.outcome == nil)
        #expect(lines.last?.outcome == result.outcomes.first?.outcome)
        let final = try #require(frames.last)
        #expect(PrintedProgress.visibleRows(final).compactMap(\.outcome) == result.outcomes.reversed().map(\.outcome))
        #expect(PrinterLight.status(for: result) == .ready)
        var failed = result
        failed.outcome = .completedWithErrors
        #expect(PrinterLight.status(for: failed) == .warning)
    }

    @Test func thermalMeterRepresentsOnlyConfirmedWork() throws {
        #expect(ThermalBar.fraction(completed: 0, total: 0) == nil)
        #expect(ThermalBar.fraction(completed: 1, total: -1) == nil)
        #expect(ThermalBar.fraction(completed: -2, total: 10) == 0)
        #expect(ThermalBar.fraction(completed: 2, total: 5) == 0.4)
        #expect(ThermalBar.fraction(completed: 9, total: 5) == 1)
        _ = FixtureApplication.shared
        let samples = CacheTicket(thermal: true, motion: false) {
            VStack(spacing: 14) {
                ThermalBar(fraction: nil, motion: false)
                ThermalBar(fraction: 0, motion: false)
                ThermalBar(fraction: 1.0 / 3.0, motion: true)
                ThermalBar(fraction: 2.0 / 3.0, motion: true)
                ThermalBar(fraction: 1, motion: false)
            }
        }.frame(width: 316)
        try render(samples, name: "meter-samples")
        try render(samples, name: "meter-contrast", dark: true)
    }

    @Test func trackOnlyExistsForDataOrANonemptySweep() {
        #expect(!CacheStrip.showsTrack(total: 0, removed: 0, sweeping: false))
        #expect(!CacheStrip.showsTrack(total: 0, removed: 0, sweeping: true))
        #expect(CacheStrip.showsTrack(total: 10, removed: 0, sweeping: false))
        #expect(CacheStrip.showsTrack(total: 10, removed: 4, sweeping: false))
        #expect(CacheStrip.showsTrack(total: 10, removed: 10, sweeping: true))
        #expect(!CacheStrip.showsTrack(total: 10, removed: 10, sweeping: false))
    }

    @Test func classicFullRemovalAndReopenLeaveNoEmptyTrack() async throws {
        let fixture = try AppModelFixture()
        defer { try? fixture.dispose() }
        _ = FixtureApplication.shared
        try fixture.write(".codex/cache/only.bin")
        let model = AppModel(environment: fixture.environment)
        model.preferences.theme = .classic
        model.preferences.showParticles = false
        await model.scan()
        let panel = StatusPanel(model: model, open: { _ in })
        let proposed = NSSize(width: 356, height: 520)
        let before = NSHostingController(rootView: panel).sizeThatFits(in: proposed).height
        let run = try #require(await model.runGeneralClean())
        #expect(run.filesRemoved == 1)
        let receipt = try #require(model.receipt)
        #expect(receipt.strip.total > 0 && receipt.strip.removed == receipt.strip.total)
        try render(panel, name: "classic-complete")
        model.dismissReceipt(id: receipt.id)
        #expect(model.estimate.total == 0)
        let reopened = NSHostingController(rootView: panel).sizeThatFits(in: proposed).height
        #expect(before - reopened >= 23)
        try render(panel, name: "classic-reopened")
        #expect(model.history.count == 1)
    }

    @Test func printerFinishAndScatterEvidenceAreIndependent() {
        #expect(PilotPreferences.Theme.allCases == [.scatter, .thermal, .classic])
        typealias Appearance = PilotPreferences.PrinterAppearance
        #expect(Appearance.system.resolved(for: .dark) == .dark)
        #expect(Appearance.system.resolved(for: .light) == .light)
        #expect(Appearance.dark.resolved(for: .light) == .dark)
        #expect(Appearance.light.resolved(for: .dark) == .light)
        let held = Allocation.Part(group: .agents, bytes: 300, removed: 0)
        let mixed = Allocation.Part(group: .apps, bytes: 400, removed: 80)
        let frames = (0...100).map { ScatterSweep.progress(ScatterSweep.duration * Double($0) / 100) }
        #expect(frames == frames.sorted() && frames.first == 0 && frames.last == 1)
        for t in frames {
            #expect(ScatterSweep.erased(held, progress: t, preview: false) == 0)
            #expect(ScatterSweep.erased(mixed, progress: t, preview: false) <= 80)
        }
        #expect(ScatterSweep.erased(mixed, progress: 1, preview: false) == 80)
        #expect(ScatterSweep.erased(mixed, progress: 1, preview: true) == 400)
        #expect(Allocation.sample.total == 3_200_000_000 && Allocation.sample.removed == 0)
    }

    @Test func sweptBytesRespectRetainedRangesAndTiming() {
        #expect(Sweep.fraction(at: -0.1) == 0)
        #expect(Sweep.fraction(at: Sweep.duration) == 1)
        for step in 0...20 {
            let x = Double(step) / 20
            #expect(abs(Sweep.fraction(at: Sweep.birth(at: x)) - x) < 0.000001)
        }
        #expect(Sweep.removedWidth(start: 0, confirmed: 25, front: 30) == 25)
        #expect(Sweep.removedWidth(start: 40, confirmed: 50, front: 30) == 0)
        #expect(Sweep.removedWidth(start: 40, confirmed: 50, front: 65) == 25)
        #expect(Sweep.removedWidth(start: 40, confirmed: 50, front: 100) == 50)
        #expect(Sweep.removedWidth(start: 90, confirmed: 0, front: 100) == 0)
    }

    /// Render only the synthetic SwiftUI tree, without ordering a window onscreen.
    private func render<Content: View>(_ content: Content, name: String, size: NSSize? = nil,
                                       dark: Bool = false) throws {
        let host = NSHostingController(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        host.sizingOptions = []
        let view = host.view
        let window = FixtureWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .accessibilityHighContrastDarkAqua : .aqua)
        window.contentViewController = host
        let fit = host.sizeThatFits(in: size ?? NSSize(width: 364, height: 500))
        let dimensions = size ?? NSSize(width: ceil(fit.width), height: ceil(fit.height))
        try #require(dimensions.width > 0 && dimensions.height > 0)
        if size == nil {
            #expect(dimensions.width <= 380)
            #expect(dimensions.height <= 500)
        }
        window.setContentSize(dimensions)
        window.becomeKey()
        window.becomeMain()
        view.layoutSubtreeIfNeeded()
        #expect(view.bounds.size == dimensions)
        // A scroll view can have a larger ideal (unconstrained) document size.
        let proposed = host.sizeThatFits(in: dimensions)
        #expect(proposed.width <= dimensions.width + 1)
        #expect(proposed.height <= dimensions.height + 1)
        guard let path = ProcessInfo.processInfo.environment["DISKPILOT_UI_EVIDENCE"] else { return }
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"),
                      options: .withoutOverwriting)
    }
}
