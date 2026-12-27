import AquaEngine
import Foundation
import Observation
import SwiftData

/// Пресет S11: имя и значения всех 11 инструментов (`Params`). `Analysis` не хранится: пресет применяется поверх
/// анализа файла (`Analysis` фото, `VideoTimeline` видео) — анализ даёт модель кадра, пресет — силу и ручные инструменты.
struct Preset: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var params: Params
    /// Стартовый (вшит в приложение): не удаляется и не переименовывается, только Duplicate.
    var isBuiltIn: Bool
    var createdAt: Date
    var order: Int
}

/// Стартовые пресеты (значения и обоснование — `docs/plan.md`, раздел 4.6). Подобраны на кадрах владельца
/// и синтетике `engine-bench --set …`; Magic Wand не меняется.
enum StarterPresets {
    static let shallowTropicalID = "starter.shallowTropical"
    static let deepBlueID = "starter.deepBlue"
    static let greenWaterID = "starter.greenWater"

    static func params(_ values: [Tool: Double]) -> Params {
        var params = Params()
        for (tool, value) in values { params[tool] = value }
        return params
    }

    /// 0–10 м, синяя прозрачная вода: умеренная коррекция, светлый песок не пересвечивается и не перекрашивается.
    static let shallowTropical = params([
        .colorCorrection: 0.70, .saturation: 1.00, .sharpness: 0.25, .contrast: 1.05, .highlights: -0.15,
    ])
    /// 10–30 м, сильный синий каст: полная коррекция, поднятая точка чёрного, резкость, подъём теней.
    static let deepBlue = params([
        .colorCorrection: 1.00, .saturation: 1.10, .brightness: 0.05, .sharpness: 0.40, .contrast: 1.10,
        .shadows: 0.20, .blackPoint: 0.15,
    ])
    /// Зелёная / мутная вода: Hue от зелёного (−8° — к тёплому на кадрах владельца), контраст и точка чёрного
    /// против мути, резкость.
    static let greenWater = params([
        .colorCorrection: 1.00, .hue: -8, .sharpness: 0.35, .contrast: 1.15, .highlights: -0.10,
        .shadows: 0.10, .blackPoint: 0.20,
    ])

    static var all: [Preset] {
        [
            Preset(id: shallowTropicalID, name: String(localized: "preset.shallowTropical"), params: shallowTropical,
                   isBuiltIn: true, createdAt: .distantPast, order: 0),
            Preset(id: deepBlueID, name: String(localized: "preset.deepBlue"), params: deepBlue,
                   isBuiltIn: true, createdAt: .distantPast, order: 1),
            Preset(id: greenWaterID, name: String(localized: "preset.greenWater"), params: greenWater,
                   isBuiltIn: true, createdAt: .distantPast, order: 2),
        ]
    }
}

enum PresetError: Error, Equatable {
    /// Имя пустое или длиннее 40 символов.
    case invalidName
    /// Лимит Free (3 своих) — показать paywall, а не ошибку.
    case paywall
    /// Стартовый пресет нельзя удалить или переименовать.
    case builtIn
    case notFound
}

/// Хранилище своих пресетов (SwiftData в приложении, в памяти в тестах).
@MainActor
protocol PresetStore: AnyObject {
    func load() -> [Preset]
    func save(_ preset: Preset)
    func delete(id: String)
}

/// Библиотека пресетов S11: стартовые + свои. Имя 1–40 символов, лимит Free — через `ProAccess`.
@MainActor
@Observable
final class PresetLibrary {
    static let nameLimit = 40

    private(set) var custom: [Preset] = []
    @ObservationIgnored private let store: PresetStore
    @ObservationIgnored private let pro: ProAccess
    @ObservationIgnored private let now: () -> Date

    init(store: PresetStore, pro: ProAccess, now: @escaping () -> Date = Date.init,
         defaults: UserDefaults = .standard) {
        #if DEBUG
        // UI-тесты: `-AQUA_RESET_PRESETS 1` — без своих пресетов (оставшиеся после упавшего прогона
        // занимают лимит Free).
        if defaults.bool(forKey: "AQUA_RESET_PRESETS") {
            for preset in store.load() { store.delete(id: preset.id) }
        }
        #endif
        self.store = store
        self.pro = pro
        self.now = now
        custom = store.load().sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) }
    }

    /// Порядок списка: стартовые, затем свои по порядку добавления.
    var all: [Preset] { StarterPresets.all + custom }

    func preset(id: String) -> Preset? { all.first { $0.id == id } }

    /// Имя без пробелов по краям; `nil` — пустое или длиннее 40 символов.
    static func validatedName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= nameLimit else { return nil }
        return trimmed
    }

    /// Можно ли добавить ещё один свой (Add Preset, Duplicate): у Free — не больше 3.
    var addDecision: ProDecision { pro.check(.addPreset(existing: custom.count)) }

    /// Гейт Add Preset / Duplicate с продолжением (поток C): `nil` — выполнено сразу, иначе — запрос paywall.
    func gateAdd(perform: @escaping @MainActor () -> Void) -> PaywallRequest? {
        pro.gate(.addPreset(existing: custom.count), perform: perform)
    }

    @discardableResult
    func add(name: String, params: Params) throws(PresetError) -> Preset {
        guard addDecision == .allowed else { throw .paywall }
        guard let name = Self.validatedName(name) else { throw .invalidName }
        let preset = Preset(id: UUID().uuidString, name: name, params: params, isBuiltIn: false, createdAt: now(),
                            order: (custom.map(\.order).max() ?? -1) + 1)
        store.save(preset)
        custom.append(preset)
        return preset
    }

    func rename(id: String, to name: String) throws(PresetError) {
        guard let index = custom.firstIndex(where: { $0.id == id }) else {
            throw StarterPresets.all.contains { $0.id == id } ? .builtIn : .notFound
        }
        guard let name = Self.validatedName(name) else { throw .invalidName }
        custom[index].name = name
        store.save(custom[index])
    }

    /// Копия (в том числе стартового) — свой пресет «<имя> copy». Лимит Free тот же, что у Add Preset.
    @discardableResult
    func duplicate(id: String) throws(PresetError) -> Preset {
        guard let source = preset(id: id) else { throw .notFound }
        let suffix = " " + String(localized: "preset.copySuffix")
        let base = String(source.name.prefix(Self.nameLimit - suffix.count))
        return try add(name: base + suffix, params: source.params)
    }

    func delete(id: String) throws(PresetError) {
        guard let index = custom.firstIndex(where: { $0.id == id }) else {
            throw StarterPresets.all.contains { $0.id == id } ? .builtIn : .notFound
        }
        custom.remove(at: index)
        store.delete(id: id)
    }
}

// MARK: Хранение

/// Свой пресет в SwiftData: `Params` в JSON (словарь `Tool.rawValue → значение`), имя, дата, порядок.
@Model
final class PresetRecord {
    @Attribute(.unique) var presetID: String
    var name: String
    var payload: Data
    var createdAt: Date
    var order: Int

    init(presetID: String, name: String, payload: Data, createdAt: Date, order: Int) {
        self.presetID = presetID
        self.name = name
        self.payload = payload
        self.createdAt = createdAt
        self.order = order
    }
}

@MainActor
final class SwiftDataPresetStore: PresetStore {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    func load() -> [Preset] {
        let records = (try? context.fetch(FetchDescriptor<PresetRecord>())) ?? []
        return records.compactMap { record in
            guard let params = try? JSONDecoder().decode(Params.self, from: record.payload) else { return nil }
            return Preset(id: record.presetID, name: record.name, params: params, isBuiltIn: false,
                          createdAt: record.createdAt, order: record.order)
        }
    }

    private func record(_ id: String) -> PresetRecord? {
        var descriptor = FetchDescriptor<PresetRecord>(predicate: #Predicate { $0.presetID == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    func save(_ preset: Preset) {
        guard let payload = try? JSONEncoder().encode(preset.params) else { return }
        if let record = record(preset.id) {
            record.name = preset.name
            record.payload = payload
            record.order = preset.order
        } else {
            context.insert(PresetRecord(presetID: preset.id, name: preset.name, payload: payload,
                                        createdAt: preset.createdAt, order: preset.order))
        }
        try? context.save()
    }

    func delete(id: String) {
        if let record = record(id) {
            context.delete(record)
            try? context.save()
        }
    }
}

@MainActor
final class InMemoryPresetStore: PresetStore {
    private(set) var presets: [String: Preset] = [:]

    init(_ presets: [Preset] = []) {
        for preset in presets { self.presets[preset.id] = preset }
    }

    func load() -> [Preset] { Array(presets.values) }
    func save(_ preset: Preset) { presets[preset.id] = preset }
    func delete(id: String) { presets[id] = nil }
}
