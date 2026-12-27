import AquaEngine
import Foundation
import SwiftData
import Testing
@testable import DiveColorCorrector

/// Пресеты S11 (D16) и матрица Free / Pro.
@MainActor
struct PresetTests {
    static func library(pro: Bool = false, store: PresetStore = InMemoryPresetStore()) -> PresetLibrary {
        PresetLibrary(store: store, pro: ProAccess(isPro: pro))
    }

    static func params(cc: Double, saturation: Double) -> Params {
        var params = Params()
        params[.colorCorrection] = cc
        params[.saturation] = saturation
        return params
    }

    @Test func resetArgumentRemovesOnlyCustomPresets() throws {
        let store = InMemoryPresetStore()
        try Self.library(pro: true, store: store).add(name: "Left over", params: Params())
        let suite = "PresetTests.reset"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        _ = PresetLibrary(store: store, pro: ProAccess(isPro: false), defaults: defaults)
        #expect(store.load().count == 1)

        defaults.set(true, forKey: "AQUA_RESET_PRESETS")
        let library = PresetLibrary(store: store, pro: ProAccess(isPro: false), defaults: defaults)
        #expect(library.custom.isEmpty)
        #expect(store.load().isEmpty)
        #expect(library.all.count == StarterPresets.all.count)
    }

    @Test func startersComeFirstAndCannotBeDeletedOrRenamed() throws {
        let library = Self.library()
        #expect(library.all.map(\.id) == [StarterPresets.shallowTropicalID, StarterPresets.deepBlueID,
                                          StarterPresets.greenWaterID])
        #expect(library.all.allSatisfy { $0.isBuiltIn })
        #expect(throws: PresetError.builtIn) { try library.delete(id: StarterPresets.deepBlueID) }
        #expect(throws: PresetError.builtIn) { try library.rename(id: StarterPresets.deepBlueID, to: "X") }
        #expect(throws: PresetError.notFound) { try library.delete(id: "missing") }
    }

    @Test func starterValuesAreWithinToolRanges() {
        for preset in StarterPresets.all {
            for tool in Tool.allCases {
                #expect(tool.range.contains(preset.params[tool]), "\(preset.name) \(tool)")
            }
            #expect(preset.params[.colorCorrection] >= 0.7)
        }
    }

    @Test func nameIsTrimmedAndLimitedTo40() throws {
        #expect(PresetLibrary.validatedName("  Red Sea  ") == "Red Sea")
        #expect(PresetLibrary.validatedName("   ") == nil)
        #expect(PresetLibrary.validatedName(String(repeating: "a", count: 40)) != nil)
        #expect(PresetLibrary.validatedName(String(repeating: "a", count: 41)) == nil)
        let library = Self.library()
        #expect(throws: PresetError.invalidName) { try library.add(name: " ", params: Params()) }
        #expect(library.custom.isEmpty)
    }

    @Test func addRenameDuplicateDeletePersist() throws {
        let store = InMemoryPresetStore()
        let library = Self.library(pro: true, store: store)
        let added = try library.add(name: "Red Sea", params: Self.params(cc: 0.8, saturation: 1.2))
        try library.rename(id: added.id, to: "Red Sea 2")
        let copy = try library.duplicate(id: added.id)
        #expect(copy.name == "Red Sea 2 copy")
        #expect(copy.params == added.params)
        #expect(!copy.isBuiltIn)
        let starterCopy = try library.duplicate(id: StarterPresets.greenWaterID)
        #expect(starterCopy.params == StarterPresets.greenWater)
        try library.delete(id: added.id)
        // Новая библиотека из того же хранилища — тот же список и порядок.
        let reloaded = Self.library(pro: true, store: store)
        #expect(reloaded.custom.map(\.name) == ["Red Sea 2 copy", "Green Water copy"])
    }

    @Test func swiftDataStoreRoundTrips() throws {
        let container = try ModelContainer(for: PresetRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = SwiftDataPresetStore(context: container.mainContext)
        let library = Self.library(pro: true, store: store)
        let preset = try library.add(name: "Night", params: Self.params(cc: 0.6, saturation: 1.4))
        let reloaded = Self.library(pro: true, store: SwiftDataPresetStore(context: container.mainContext))
        #expect(reloaded.custom == [preset])
    }

    @Test func freeKeepsThreeCustomPresets() throws {
        let library = Self.library()
        for index in 0..<3 { try library.add(name: "P\(index)", params: Params()) }
        #expect(library.addDecision == .paywall(.presetLimit))
        #expect(throws: PresetError.paywall) { try library.add(name: "P4", params: Params()) }
        #expect(throws: PresetError.paywall) { try library.duplicate(id: StarterPresets.deepBlueID) }
        #expect(library.custom.count == 3)
        let pro = Self.library(pro: true)
        for index in 0..<5 { try pro.add(name: "P\(index)", params: Params()) }
        #expect(pro.custom.count == 5)
    }

    // MARK: D16

    @Test func presetAppliesOverFileAnalysis() {
        let model = EditorModelTests.openedModel()
        let analysis = model.edit?.analysis
        let deepBlue = Self.library().preset(id: StarterPresets.deepBlueID)!
        model.tapMagicWand() // выключить: пресет включает Magic Wand обратно
        model.applyPreset(deepBlue)
        #expect(model.isMagicWandOn)
        #expect(model.presetID == StarterPresets.deepBlueID)
        #expect(model.edit?.params == StarterPresets.deepBlue)
        // Анализ файла не меняется: пресет — только значения инструментов.
        #expect(model.edit?.analysis == analysis)
        #expect(model.hasUnsavedChanges)
    }

    @Test func doubleTapResetsToPresetValue() {
        let model = EditorModelTests.openedModel()
        model.applyPreset(Self.library().preset(id: StarterPresets.greenWaterID))
        model.setValue(0.2, for: .colorCorrection)
        model.setValue(30, for: .hue)
        model.resetValue(.colorCorrection)
        model.resetValue(.hue)
        #expect(model.value(.colorCorrection) == StarterPresets.greenWater[.colorCorrection])
        #expect(model.value(.hue) == StarterPresets.greenWater[.hue])
    }

    @Test func originalPresetReturnsMagicWandValues() {
        let model = EditorModelTests.openedModel()
        model.applyPreset(Self.library().preset(id: StarterPresets.deepBlueID))
        model.applyPreset(nil)
        #expect(model.presetID == nil)
        #expect(model.value(.colorCorrection) == 0.85)
    }

    @Test func magicWandTapAfterPresetAsksResetToAuto() {
        let model = EditorModelTests.openedModel()
        model.applyPreset(Self.library().preset(id: StarterPresets.deepBlueID))
        model.tapMagicWand()
        #expect(model.prompt == .resetToAuto)
        model.confirmResetToAuto()
        #expect(model.presetID == nil)
        #expect(model.value(.colorCorrection) == 0.85)
    }

    @Test func revertClearsPresetAndCountsItAsEdit() {
        let model = EditorModelTests.openedModel()
        model.applyPreset(Self.library().preset(id: StarterPresets.deepBlueID))
        #expect(model.edit?.changeCount == 2) // Magic Wand + пресет
        model.revertTapped()
        #expect(model.prompt == .revert)
        model.revert()
        #expect(model.presetID == nil)
        #expect(model.edit?.params == Params())
    }

    @Test func presetSurvivesSession() {
        let store = InMemorySessionStore()
        let model = EditorModelTests.openedModel(store: store)
        model.applyPreset(Self.library().preset(id: StarterPresets.shallowTropicalID))
        model.exportSaved()
        #expect(!model.hasUnsavedChanges)
        let state = store.session(for: "asset-1")?.state
        #expect(state?.presetID == StarterPresets.shallowTropicalID)
        #expect(state?.presetParams == StarterPresets.shallowTropical)
        // JSON сессии читается обратно с пресетом.
        let data = try! JSONEncoder().encode(state)
        #expect(try! JSONDecoder().decode(EditState.self, from: data) == state)
    }

    // MARK: Free / Pro

    @Test func freeProMatrix() {
        let free = ProAccess(isPro: false), pro = ProAccess(isPro: true)
        #expect(free.check(.exportPhoto) == .allowed)
        #expect(free.check(.exportVideo) == .paywall(.videoExport))
        #expect(free.check(.addPreset(existing: 2)) == .allowed)
        #expect(free.check(.addPreset(existing: 3)) == .paywall(.presetLimit))
        #expect(free.watermark != nil)
        #expect(pro.watermark == nil)
        for action in [ProAction.exportVideo, .addPreset(existing: 99), .batch(photos: 30, videos: 3)] {
            #expect(pro.check(action) == .allowed)
        }
    }

    /// D2: пачка у Free — до 5 фото, без видео.
    @Test func batchLimitsD2() {
        let free = ProAccess(isPro: false)
        #expect(free.check(.batch(photos: 5, videos: 0)) == .allowed)
        #expect(free.check(.batch(photos: 6, videos: 0)) == .paywall(.batchSize))
        #expect(free.check(.batch(photos: 1, videos: 1)) == .paywall(.batchVideo))
    }

    @Test func debugOverrideReadsEnvironmentAndArguments() throws {
        let defaults = try #require(UserDefaults(suiteName: "PresetTests.debugOverride"))
        defaults.removePersistentDomain(forName: "PresetTests.debugOverride")
        #expect(!ProAccess.debugOverride(environment: [:], defaults: defaults))
        #expect(ProAccess.debugOverride(environment: ["AQUA_PRO": "1"], defaults: defaults))
        defaults.set(true, forKey: "AQUA_PRO")
        #expect(ProAccess.debugOverride(environment: [:], defaults: defaults))
    }
}
