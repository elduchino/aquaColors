import AquaEngine
import AquaVideo
import Foundation
import Observation

/// Иконка ленты: Magic Wand или один из 11 инструментов. Порядок ленты — D1.
enum ToolSlot: Hashable, Sendable {
    case magicWand
    case tool(Tool)

    static let ribbon: [ToolSlot] = [.magicWand] + Tool.allCases.map { .tool($0) }

    /// Какой инструмент управляется ползунком: у Magic Wand — Color Correction (ТЗ, разд. 7).
    var sliderTool: Tool {
        switch self {
        case .magicWand: .colorCorrection
        case .tool(let tool): tool
        }
    }
}

/// Правки одного файла: всё, что нужно, чтобы продолжить сессию без повторного анализа.
struct EditState: Codable, Equatable, Sendable {
    /// Текущие значения инструментов.
    var params: Params
    /// Значения Magic Wand для этого кадра (база сброса D9 и «Reset to auto?» D10).
    var autoParams: Params
    var analysis: Analysis
    var isMagicWandOn: Bool
    /// Видео: ссылка на кэш анализа (`VideoTimeline` в `TimelineCache`) — сам таймлайн в сессии не хранится,
    /// `analysis` у видео не используется. У фото `nil`.
    var timelineKey: String?
    /// Применённый пресет S11 (D16): идентификатор (отметка в списке) и его значения — база сброса D9.
    /// `nil` — Original (Default): значения Magic Wand этого файла.
    var presetID: String?
    var presetParams: Params?

    /// Первое открытие: Magic Wand применён сам.
    init(magicWand result: MagicWandResult) {
        self.init(analysis: result.analysis, autoParams: result.params)
    }

    /// Состояние сразу после Magic Wand (у `MagicWandResult` нет публичного инициализатора — так его собирают тесты).
    init(analysis: Analysis, autoParams: Params) {
        params = autoParams
        self.autoParams = autoParams
        self.analysis = analysis
        isMagicWandOn = true
    }

    /// База, от которой считаются ручные правки: значения пресета (D16), Magic Wand или оригинал.
    var baseline: Params { presetParams ?? (isMagicWandOn ? autoParams : Params()) }

    /// Инструменты, изменённые вручную относительно базы.
    var manuallyChangedTools: [Tool] { Tool.allCases.filter { params[$0] != baseline[$0] } }
    var hasManualEdits: Bool { params != baseline }

    /// «Правок» для подтверждения Revert (D11): Magic Wand (если включён) — одна правка,
    /// плюс каждый инструмент, изменённый вручную.
    var changeCount: Int { (isMagicWandOn ? 1 : 0) + (presetID != nil ? 1 : 0) + manuallyChangedTools.count }

    /// D16: пресет поверх анализа файла — все 11 инструментов из пресета, Magic Wand включён (Color Correction
    /// работает по `Analysis`/таймлайну). `nil` — Original (Default): значения Magic Wand.
    mutating func apply(preset: Preset?) {
        isMagicWandOn = true
        presetID = preset?.id
        presetParams = preset?.params
        params = preset?.params ?? autoParams
    }

    mutating func clearPreset() {
        presetID = nil
        presetParams = nil
    }
}

/// Сохранённая сессия правок файла (D12). Кадры и имена файлов не хранятся.
struct EditSession: Codable, Equatable, Sendable {
    var assetID: String
    var state: EditState
    var updatedAt: Date
}

/// Хранилище сессий (SwiftData в приложении, в памяти в тестах).
@MainActor
protocol EditSessionStore: AnyObject {
    func session(for assetID: String) -> EditSession?
    func save(_ session: EditSession)
    func delete(assetID: String)
}

/// Модель редактора S08 (фото) / S09 (видео) + S10 без UIKit: значения, Magic Wand, сравнение, Revert, сессия.
/// Анализ и рендер делает контроллер (`PhotoEditorController`, `VideoEditorController`); модель только принимает
/// результат. У видео Magic Wand — таймлайн по сценам: модель хранит только `Params` ролика и ссылку на кэш анализа.
@MainActor
@Observable
final class EditorModel {
    enum Phase: Equatable {
        /// Загрузка файла.
        case loading
        /// Есть сохранённая сессия: «Continue editing / Start over».
        case awaitingResume
        /// Идёт Magic Wand (индикатор поверх кадра).
        case analyzing
        case ready
        case failed(String)
    }

    /// Подтверждения редактора.
    enum Prompt: Equatable, Identifiable {
        /// D10: повторный тап Magic Wand при ручных правках.
        case resetToAuto
        /// D11: Revert при нескольких правках.
        case revert
        /// D12: выход с несохранёнными правками — Save / Discard / Cancel.
        case leave
        /// Сессия этого файла уже есть — Continue editing / Start over.
        case resume

        var id: Self { self }
    }

    let assetID: String
    private(set) var phase: Phase = .loading
    private(set) var edit: EditState?
    /// Состояние на момент открытия, последнего Save или автосохранения (D12).
    private(set) var savedEdit: EditState?
    var selected: ToolSlot = .magicWand
    private(set) var compare: CompareMode = .result
    private(set) var splitPosition = 0.5
    var isHolding = false

    /// Фирменное «проявление» (только вид, не правка): доля ширины кадра, где сейчас линия split; `nil` — нет.
    /// Ставится в 1 (кадр — оригинал) вместе с результатом Magic Wand на первом открытии, затем экран ведёт
    /// линию справа налево. Continue и Revert его не запускают.
    var reveal: Double?
    /// Запускать «проявление» на первом открытии (экран выключает при Reduce Motion и в UI-тестах).
    var revealsOnReady = false
    /// Счётчик запусков «проявления» — экран следит за ним.
    private(set) var revealRequest = 0

    /// Что рисовать холсту: во время «проявления» — split на его месте.
    var displayCompare: CompareMode {
        if let reveal, !showsOriginal, compare == .result { return .split(reveal) }
        return compare
    }
    var prompt: Prompt?
    /// Редактор закрыт (кнопка сетки): экран уходит назад к галерее.
    private(set) var isClosed = false

    @ObservationIgnored private let store: EditSessionStore
    @ObservationIgnored private let now: () -> Date
    /// Сохранённая сессия, найденная при открытии (до выбора Continue / Start over).
    @ObservationIgnored private var pendingSession: EditSession?

    init(assetID: String, store: EditSessionStore, now: @escaping () -> Date = Date.init) {
        self.assetID = assetID
        self.store = store
        self.now = now
    }

    // MARK: Открытие файла и сессия

    /// Файл загружен. Возвращает `true`, если нужен анализ Magic Wand сейчас
    /// (`false` — сначала выбор Continue / Start over).
    func fileLoaded() -> Bool {
        if let session = store.session(for: assetID) {
            pendingSession = session
            phase = .awaitingResume
            prompt = .resume
            return false
        }
        phase = .analyzing
        return true
    }

    /// Continue editing: правки и анализ из сессии, без повторного Magic Wand.
    func continueSession() {
        guard let session = pendingSession else { return }
        pendingSession = nil
        edit = session.state
        savedEdit = session.state
        phase = .ready
    }

    /// Continue editing, но анализа для сессии нет (видео: кэш таймлайна удалён или ролик изменён) —
    /// сначала анализ, потом `continueSession()`. Правки сессии сохраняются.
    func analyzeBeforeContinuing() {
        guard pendingSession != nil else { return }
        phase = .analyzing
    }

    /// Сохранённое состояние, найденное при открытии (до выбора Continue / Start over).
    var pendingState: EditState? { pendingSession?.state }

    /// Start over: старая сессия удаляется, Magic Wand заново. Возвращает `true` — запустить анализ.
    func startOver() -> Bool {
        pendingSession = nil
        store.delete(assetID: assetID)
        phase = .analyzing
        return true
    }

    /// Результат Magic Wand на первом открытии (или после Start over): применяется сам.
    func magicWandFinished(_ result: MagicWandResult) {
        magicWandFinished(analysis: result.analysis, params: result.params)
    }

    func magicWandFinished(analysis: Analysis, params: Params, timelineKey: String? = nil) {
        var state = EditState(analysis: analysis, autoParams: params)
        state.timelineKey = timelineKey
        edit = state
        savedEdit = state
        selected = .magicWand
        if revealsOnReady {
            reveal = 1
            revealRequest += 1
        }
        phase = .ready
    }

    func loadingFailed(_ message: String) {
        phase = .failed(message)
    }

    // MARK: Значения инструментов

    var params: Params { edit?.params ?? Params() }

    /// Что рисовать: при удержании и в режиме «Оригинал» — оригинал без правок.
    var showsOriginal: Bool { isHolding || compare == .original }

    var isMagicWandOn: Bool { edit?.isMagicWandOn ?? false }

    var sliderTool: Tool { selected.sliderTool }

    func value(_ tool: Tool) -> Double { params[tool] }

    /// Ползунок: значение ограничивается диапазоном и округляется до 0.01 (`Params`).
    func setValue(_ value: Double, for tool: Tool) {
        guard var edit else { return }
        edit.params[tool] = value
        self.edit = edit
    }

    /// D9: двойной тап по значению — к значению пресета (D16), Magic Wand, если он включён, иначе к нейтральному.
    func resetValue(_ tool: Tool) {
        guard let edit else { return }
        setValue(edit.baseline[tool], for: tool)
    }

    /// Ввод Exposure с клавиатуры (долгий тап по значению): шаг 0.1, диапазон ±2 EV.
    /// Возвращает `false`, если текст не число.
    @discardableResult
    func setExposure(text: String) -> Bool {
        let normalized = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let number = Double(normalized), number.isFinite else { return false }
        setValue((number * 10).rounded() / 10, for: .exposure)
        return true
    }

    // MARK: Magic Wand (D10)

    /// Тап по иконке Magic Wand: первый тап выбирает её (ползунок — Color Correction), повторный
    /// включает или выключает. Если есть ручные правки — сначала «Reset to auto?».
    func tapMagicWand() {
        guard selected == .magicWand else {
            selected = .magicWand
            return
        }
        guard let edit else { return }
        if edit.hasManualEdits || edit.presetID != nil {
            // Пресет (D16) — тоже правка: «Reset to auto?» возвращает значения Magic Wand.
            prompt = .resetToAuto
        } else {
            setMagicWand(on: !edit.isMagicWandOn)
        }
    }

    /// «Reset to auto?» → Reset: значения Magic Wand, Magic Wand включён.
    func confirmResetToAuto() {
        prompt = nil
        setMagicWand(on: true)
    }

    /// Вкл — значения Magic Wand; выкл — все инструменты нейтральные (оригинал), `Analysis` сохраняется.
    private func setMagicWand(on: Bool) {
        guard var edit else { return }
        edit.isMagicWandOn = on
        edit.clearPreset()
        edit.params = on ? edit.autoParams : Params()
        self.edit = edit
    }

    // MARK: Пресеты (S11, D16)

    /// Выбранный пресет (отметка в списке S11); `nil` — Original (Default).
    var presetID: String? { edit?.presetID }

    /// Тап по пресету в S11: применяется сразу. Это правка (D12 при выходе), сброс D9 — к значениям пресета.
    func applyPreset(_ preset: Preset?) {
        guard var edit else { return }
        edit.apply(preset: preset)
        self.edit = edit
    }

    // MARK: Сравнение (S10) и Revert (D11)

    /// Иконка split: Результат → Split → Оригинал → Результат.
    func cycleCompare() {
        switch compare {
        case .result: compare = .split(splitPosition)
        case .split: compare = .original
        case .original: compare = .result
        }
    }

    /// Линия split: доля ширины кадра, 10–90 %.
    func setSplit(_ x: Double) {
        splitPosition = CompareMode.clampedSplit(x)
        if case .split = compare { compare = .split(splitPosition) }
    }

    /// Карандаш в режиме «Оригинал»: назад к редактированию (результат).
    func returnToEditing() {
        compare = .result
    }

    /// Revert: сброс всех правок к оригиналу (Magic Wand выкл.). Больше одной правки — подтверждение.
    func revertTapped() {
        guard let edit, edit.changeCount > 0 else { return }
        if edit.changeCount > 1 {
            prompt = .revert
        } else {
            revert()
        }
    }

    func revert() {
        prompt = nil
        guard var edit else { return }
        edit.isMagicWandOn = false
        edit.clearPreset()
        edit.params = Params()
        self.edit = edit
    }

    // MARK: Выход и сохранение (D12)

    /// Есть правки после открытия, последнего Save или автосохранения.
    var hasUnsavedChanges: Bool { edit != nil && edit != savedEdit }

    /// Иконка сетки (назад): без несохранённых правок — сразу в галерею, иначе Save / Discard / Cancel.
    func leaveTapped() {
        if hasUnsavedChanges {
            prompt = .leave
        } else {
            isClosed = true
        }
    }

    /// Save: сессия файла сохраняется (при следующем открытии — Continue editing).
    func saveAndLeave() {
        save()
        prompt = nil
        isClosed = true
    }

    /// Discard: сессия файла удаляется.
    func discardAndLeave() {
        store.delete(assetID: assetID)
        prompt = nil
        isClosed = true
    }

    /// Экспорт сохранён в «Фото»: сессия файла записана, выход без вопроса D12.
    func exportSaved() {
        save()
    }

    /// Edit Existing (D19): правки записаны в оригинал. Сессия удаляется — следующее открытие начнётся
    /// с Magic Wand по новой версии (иначе коррекция легла бы второй раз); выход без вопроса D12.
    func originalReplaced() {
        store.delete(assetID: assetID)
        savedEdit = edit
    }

    /// Уход в фон или закрытие приложения: несохранённые правки сохраняются.
    func autosave() {
        if hasUnsavedChanges, !isClosed { save() }
    }

    private func save() {
        guard let edit else { return }
        store.save(EditSession(assetID: assetID, state: edit, updatedAt: now()))
        savedEdit = edit
    }
}
