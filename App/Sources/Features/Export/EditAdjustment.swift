import AquaEngine
import Foundation
import Photos

/// Данные правки для «Фото» (Edit Existing, D19): формат приложения, версия и значения инструментов (`Params`)
/// в JSON. «Фото» хранит их вместе с оригиналом — правку можно отменить (Revert).
enum EditAdjustment {
    static let formatIdentifier = "com.alfapine.divecolorcorrector"
    static let formatVersion = "1"

    struct Payload: Codable, Equatable {
        var version: Int
        var params: Params
    }

    static func make(params: Params) throws -> PHAdjustmentData {
        let data = try JSONEncoder().encode(Payload(version: 1, params: params))
        return PHAdjustmentData(formatIdentifier: formatIdentifier, formatVersion: formatVersion, data: data)
    }

    /// Значения из данных правки приложения; чужой формат или битые данные — `nil`.
    static func params(from adjustment: PHAdjustmentData) -> Params? {
        guard adjustment.formatIdentifier == formatIdentifier,
              let payload = try? JSONDecoder().decode(Payload.self, from: adjustment.data) else { return nil }
        return payload.params
    }

    /// Рендер всегда от текущей версии (как в редакторе): прошлую правку не пересчитываем.
    nonisolated static let canHandle: @Sendable (PHAdjustmentData) -> Bool = { _ in false }
}
