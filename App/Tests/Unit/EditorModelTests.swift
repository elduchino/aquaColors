import AquaEngine
import AquaVideo
import Foundation
import Photos
import SwiftData
import Testing
@testable import DiveColorCorrector

@MainActor
struct EditorModelTests {
    /// Результат Magic Wand как у реального кадра: CC, Black Point, Sharpness, Shadows.
    struct WandResult {
        var analysis: Analysis
        var params: Params
    }

    static func wandResult() -> WandResult {
        var params = Params()
        params[.colorCorrection] = 0.85
        params[.blackPoint] = 0.12
        params[.sharpness] = 0.35
        params[.shadows] = 0.2
        var analysis = Analysis.identity
        analysis.gains = SIMD3(2.1, 1.1, 0.9)
        analysis.localContrast = 0.3
        return WandResult(analysis: analysis, params: params)
    }

    /// Открытый файл после Magic Wand.
    static func openedModel(store: EditSessionStore = InMemorySessionStore(), id: String = "asset-1") -> EditorModel {
        let model = EditorModel(assetID: id, store: store)
        #expect(model.fileLoaded())
        let wand = wandResult()
        model.magicWandFinished(analysis: wand.analysis, params: wand.params)
        return model
    }

    @Test func ribbonOrderIsD1() {
        #expect(ToolSlot.ribbon == [
            .magicWand, .tool(.colorCorrection), .tool(.saturation), .tool(.hue), .tool(.brightness),
            .tool(.sharpness), .tool(.contrast), .tool(.exposure), .tool(.highlights), .tool(.shadows),
            .tool(.blackPoint), .tool(.vignette),
        ])
    }

    @Test func firstOpenAppliesMagicWand() {
        let model = Self.openedModel()
        #expect(model.phase == .ready)
        #expect(model.isMagicWandOn)
        #expect(model.selected == .magicWand)
        #expect(model.sliderTool == .colorCorrection)
        #expect(model.value(.colorCorrection) == 0.85)
        #expect(!model.hasUnsavedChanges)
    }

    @Test func sliderValuesAreClampedAndRounded() {
        let model = Self.openedModel()
        model.setValue(1.234, for: .saturation)
        #expect(model.value(.saturation) == 1.23)
        model.setValue(9, for: .exposure)
        #expect(model.value(.exposure) == 2)
    }

    // MARK: D9

    @Test func doubleTapResetsToMagicWandValueWhenOn() {
        let model = Self.openedModel()
        model.setValue(0.3, for: .colorCorrection)
        model.setValue(1.6, for: .saturation)
        model.resetValue(.colorCorrection)
        model.resetValue(.saturation)
        #expect(model.value(.colorCorrection) == 0.85)
        #expect(model.value(.saturation) == 1)
    }

    @Test func doubleTapResetsToNeutralWhenOff() {
        let model = Self.openedModel()
        model.tapMagicWand() // выключить (ручных правок нет)
        #expect(!model.isMagicWandOn)
        model.setValue(0.5, for: .colorCorrection)
        model.resetValue(.colorCorrection)
        #expect(model.value(.colorCorrection) == 0)
    }

    @Test func exposureKeyboardInputUsesTenthSteps() {
        let model = Self.openedModel()
        #expect(model.setExposure(text: "0,74"))
        #expect(model.value(.exposure) == 0.7)
        #expect(model.setExposure(text: "-5"))
        #expect(model.value(.exposure) == -2)
        #expect(!model.setExposure(text: "abc"))
        #expect(model.value(.exposure) == -2)
    }

    // MARK: D10

    @Test func magicWandFirstTapSelectsThenToggles() {
        let model = Self.openedModel()
        model.selected = .tool(.hue)
        model.tapMagicWand()
        #expect(model.selected == .magicWand)
        #expect(model.isMagicWandOn)
        model.tapMagicWand()
        #expect(!model.isMagicWandOn)
        #expect(model.params == Params())
        // Analysis сохраняется — включение возвращает значения без повторного анализа.
        #expect(model.edit?.analysis == Self.wandResult().analysis)
        model.tapMagicWand()
        #expect(model.isMagicWandOn)
        #expect(model.params == Self.wandResult().params)
    }

    @Test func magicWandTapWithManualEditsAsksResetToAuto() {
        let model = Self.openedModel()
        model.setValue(0.4, for: .vignette)
        model.tapMagicWand()
        #expect(model.prompt == .resetToAuto)
        #expect(model.value(.vignette) == 0.4)
        model.confirmResetToAuto()
        #expect(model.prompt == nil)
        #expect(model.isMagicWandOn)
        #expect(model.params == Self.wandResult().params)
    }

    // MARK: D11

    @Test func compareCyclesResultSplitOriginal() {
        let model = Self.openedModel()
        #expect(model.compare == .result)
        model.cycleCompare()
        #expect(model.compare == .split(0.5))
        model.cycleCompare()
        #expect(model.compare == .original)
        #expect(model.showsOriginal)
        model.cycleCompare()
        #expect(model.compare == .result)
    }

    @Test func splitIsClampedToTenNinetyPercent() {
        let model = Self.openedModel()
        model.cycleCompare()
        model.setSplit(0.02)
        #expect(model.compare == .split(0.1))
        model.setSplit(1.5)
        #expect(model.compare == .split(0.9))
        model.setSplit(0.3)
        #expect(model.compare == .split(0.3))
        // Позиция запоминается в течение сессии редактора.
        model.cycleCompare()
        model.cycleCompare()
        model.cycleCompare()
        #expect(model.compare == .split(0.3))
    }

    @Test func compareStateIsPerEditorSession() {
        let store = InMemorySessionStore()
        let first = Self.openedModel(store: store, id: "a")
        first.cycleCompare()
        first.setSplit(0.2)
        let next = Self.openedModel(store: store, id: "b")
        #expect(next.compare == .result)
        #expect(next.splitPosition == 0.5)
    }

    @Test func holdingShowsOriginal() {
        let model = Self.openedModel()
        model.isHolding = true
        #expect(model.showsOriginal)
        model.isHolding = false
        #expect(!model.showsOriginal)
    }

    @Test func revertWithOnlyMagicWandIsImmediate() {
        let model = Self.openedModel()
        model.revertTapped()
        #expect(model.prompt == nil)
        #expect(model.params == Params())
        #expect(!model.isMagicWandOn)
    }

    @Test func revertWithSeveralEditsAsksConfirmation() {
        let model = Self.openedModel()
        model.setValue(0.5, for: .vignette)
        #expect(model.edit?.changeCount == 2)
        model.revertTapped()
        #expect(model.prompt == .revert)
        #expect(model.value(.vignette) == 0.5)
        model.revert()
        #expect(model.params == Params())
        #expect(!model.isMagicWandOn)
        model.returnToEditing()
        #expect(model.compare == .result)
    }

    // MARK: D12 и сессии

    @Test func unsavedFlagTracksChangesSinceSave() {
        let store = InMemorySessionStore()
        let model = Self.openedModel(store: store)
        #expect(!model.hasUnsavedChanges)
        model.setValue(1.2, for: .contrast)
        #expect(model.hasUnsavedChanges)
        model.autosave()
        #expect(!model.hasUnsavedChanges)
        #expect(store.session(for: "asset-1")?.state.params[.contrast] == 1.2)
        model.setValue(1, for: .contrast)
        #expect(model.hasUnsavedChanges)
    }

    @Test func leavingWithoutChangesClosesImmediately() {
        let store = InMemorySessionStore()
        let model = Self.openedModel(store: store)
        model.leaveTapped()
        #expect(model.prompt == nil)
        #expect(model.isClosed)
        #expect(store.sessions.isEmpty)
    }

    @Test func leaveSaveDiscardCancel() {
        let store = InMemorySessionStore()
        let model = Self.openedModel(store: store)
        model.setValue(0.3, for: .vignette)
        model.leaveTapped()
        #expect(model.prompt == .leave)
        #expect(!model.isClosed)
        model.prompt = nil // Cancel
        #expect(!model.isClosed)
        model.leaveTapped()
        model.saveAndLeave()
        #expect(model.isClosed)
        #expect(store.session(for: "asset-1")?.state.params[.vignette] == 0.3)

        let again = EditorModel(assetID: "asset-1", store: store)
        #expect(!again.fileLoaded())
        again.continueSession()
        again.setValue(0.6, for: .vignette)
        again.leaveTapped()
        again.discardAndLeave()
        #expect(store.session(for: "asset-1") == nil)
        // После Discard автосохранение не возвращает сессию.
        again.autosave()
        #expect(store.session(for: "asset-1") == nil)
    }

    @Test func reopenOffersContinueAndRestoresEdits() {
        let store = InMemorySessionStore()
        let model = Self.openedModel(store: store)
        model.tapMagicWand() // выкл
        model.setValue(15, for: .hue)
        model.autosave()

        let reopened = EditorModel(assetID: "asset-1", store: store)
        #expect(!reopened.fileLoaded())
        #expect(reopened.phase == .awaitingResume)
        #expect(reopened.prompt == .resume)
        reopened.prompt = nil
        reopened.continueSession()
        #expect(reopened.phase == .ready)
        #expect(reopened.value(.hue) == 15)
        #expect(!reopened.isMagicWandOn)
        #expect(reopened.edit?.analysis == Self.wandResult().analysis)
        #expect(!reopened.hasUnsavedChanges)
    }

    @Test func startOverRunsMagicWandAgain() {
        let store = InMemorySessionStore()
        let model = Self.openedModel(store: store)
        model.setValue(0.9, for: .vignette)
        model.autosave()

        let reopened = EditorModel(assetID: "asset-1", store: store)
        #expect(!reopened.fileLoaded())
        #expect(reopened.startOver())
        #expect(reopened.phase == .analyzing)
        #expect(store.session(for: "asset-1") == nil)
        reopened.magicWandFinished(analysis: Self.wandResult().analysis, params: Self.wandResult().params)
        #expect(reopened.value(.vignette) == 0)
        #expect(reopened.params == Self.wandResult().params)
    }

    @Test func swiftDataStoreRoundTrip() throws {
        let container = try ModelContainer(for: EditSessionRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = SwiftDataSessionStore(context: ModelContext(container))
        let model = Self.openedModel(store: store, id: "swiftdata")
        model.setValue(-0.4, for: .highlights)
        model.autosave()
        let session = try #require(store.session(for: "swiftdata"))
        #expect(session.state.params[.highlights] == -0.4)
        #expect(session.state.autoParams == Self.wandResult().params)
        #expect(session.state.isMagicWandOn)
        // Повторное сохранение обновляет ту же запись.
        model.setValue(-0.5, for: .highlights)
        model.autosave()
        #expect(store.session(for: "swiftdata")?.state.params[.highlights] == -0.5)
        store.delete(assetID: "swiftdata")
        #expect(store.session(for: "swiftdata") == nil)
    }

    // MARK: Загрузка RAW

    @Test func rawRepresentationChoice() {
        let jpeg = "public.jpeg", dng = "com.adobe.raw-image"
        #expect(PhotoRepresentation.choose(resources: [(.photo, jpeg)], preference: .jpeg) == .primary(isRAW: false))
        #expect(PhotoRepresentation.choose(resources: [(.photo, dng)], preference: .jpeg) == .primary(isRAW: true))
        #expect(PhotoRepresentation.choose(resources: [(.photo, jpeg), (.alternatePhoto, dng)], preference: .jpeg) == .primary(isRAW: false))
        #expect(PhotoRepresentation.choose(resources: [(.photo, jpeg), (.alternatePhoto, dng)], preference: .raw) == .alternateRAW)
    }

    @Test func valueFormatting() {
        #expect(ToolValueFormat.display(12.4, for: .hue) == "+12°")
        #expect(ToolValueFormat.display(-30, for: .hue) == "-30°")
        #expect(ToolValueFormat.display(0.5, for: .exposure) == "+0.50 EV")
        #expect(ToolValueFormat.display(0.85, for: .colorCorrection) == "0.85")
        #expect(ToolValueFormat.display(-0.2, for: .shadows) == "-0.20")
        #expect(ToolValueFormat.display(0, for: .shadows) == "0.00")
    }
}
