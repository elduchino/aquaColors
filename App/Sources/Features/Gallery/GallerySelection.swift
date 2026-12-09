import Foundation

/// Плотность сетки S06: иконка сетки переключает 3 → 4 → 2 → 3 колонки, выбор запоминается.
enum GridDensity: Int, CaseIterable, Sendable {
    case three = 3
    case four = 4
    case two = 2

    static let `default` = GridDensity.three
    static let storageKey = "gallery.gridColumns"

    var columns: Int { rawValue }

    var next: GridDensity {
        switch self {
        case .three: .four
        case .four: .two
        case .two: .three
        }
    }

    /// Сохранённое значение; неизвестное или отсутствующее — 3 колонки.
    static func stored(in defaults: UserDefaults) -> GridDensity {
        GridDensity(rawValue: defaults.integer(forKey: storageKey)) ?? .default
    }

    func store(in defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// Нижняя кнопка S06 по таблице состояний ТЗ (раздел 6).
enum GalleryBottomState: Equatable, Sendable {
    /// Ничего не выбрано: «Edit Selected Photos», неактивна (тап по файлу открывает редактор сразу).
    case editSelectedDisabled
    /// Выбран 1 файл: «Edit Selected Photos», открывает редактор этого файла.
    case editSelected
    /// 2–30 файлов: «Correct N items» (пакет S12; до этапа 5 — заглушка, D13).
    case correct(Int)
    /// Больше 30: подсказка «Maximum 30 at a time».
    case maximumReached

    static let maxBatch = 30

    init(selectedCount: Int) {
        switch selectedCount {
        case ...0: self = .editSelectedDisabled
        case 1: self = .editSelected
        case 2...Self.maxBatch: self = .correct(selectedCount)
        default: self = .maximumReached
        }
    }
}

/// Режим множественного выбора S06 (без PhotoKit — по идентификаторам ассетов).
struct GallerySelection: Equatable, Sendable {
    enum ToggleResult: Equatable {
        case added
        case removed
        /// Уже выбрано 30: новый файл не добавлен, показывается подсказка.
        case limitReached
    }

    private(set) var isActive = false
    /// Порядок выбора сохраняется (для пакета — в порядке отметок).
    private(set) var ids: [String] = []
    /// Последняя попытка добавить файл сверх лимита — показать «Maximum 30 at a time».
    private(set) var limitHintVisible = false

    var count: Int { ids.count }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    var bottomState: GalleryBottomState { GalleryBottomState(selectedCount: count) }

    /// Долгий тап: войти в режим выбора с этим файлом (или переключить его, если режим уже включён).
    @discardableResult
    mutating func begin(with id: String) -> ToggleResult {
        if isActive { return toggle(id) }
        isActive = true
        ids = [id]
        limitHintVisible = false
        return .added
    }

    /// Тап в режиме выбора. Снятие последней отметки выходит из режима.
    @discardableResult
    mutating func toggle(_ id: String) -> ToggleResult {
        if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
            limitHintVisible = false
            if ids.isEmpty { isActive = false }
            return .removed
        }
        guard ids.count < GalleryBottomState.maxBatch else {
            limitHintVisible = true
            return .limitReached
        }
        isActive = true
        ids.append(id)
        return .added
    }

    /// Cancel: выйти из режима и снять отметки.
    mutating func cancel() {
        isActive = false
        ids = []
        limitHintVisible = false
    }

    /// Файлы пропали из библиотеки (удалены, сняты из Limited) — убрать их из выбора.
    mutating func retain(_ existing: Set<String>) {
        ids.removeAll { !existing.contains($0) }
        if ids.isEmpty { cancel() }
        if ids.count < GalleryBottomState.maxBatch { limitHintVisible = false }
    }
}

/// Длительность видео на миниатюре: 0:13, 3:08, 1:02:05.
enum DurationText {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
