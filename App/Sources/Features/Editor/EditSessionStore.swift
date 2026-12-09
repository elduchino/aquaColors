import Foundation
import SwiftData

/// Сессия правок в SwiftData: ключ — `PHAsset.localIdentifier`, содержимое — `EditState` в JSON
/// (`Params`, `Analysis`, Magic Wand) и дата. Кадры и имена файлов не хранятся.
@Model
final class EditSessionRecord {
    @Attribute(.unique) var assetID: String
    var payload: Data
    var updatedAt: Date

    init(assetID: String, payload: Data, updatedAt: Date) {
        self.assetID = assetID
        self.payload = payload
        self.updatedAt = updatedAt
    }
}

@MainActor
final class SwiftDataSessionStore: EditSessionStore {
    private let context: ModelContext

    init(context: ModelContext) {
        self.context = context
    }

    private func record(for assetID: String) -> EditSessionRecord? {
        var descriptor = FetchDescriptor<EditSessionRecord>(predicate: #Predicate { $0.assetID == assetID })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    func session(for assetID: String) -> EditSession? {
        guard let record = record(for: assetID),
              let state = try? JSONDecoder().decode(EditState.self, from: record.payload) else { return nil }
        return EditSession(assetID: assetID, state: state, updatedAt: record.updatedAt)
    }

    func save(_ session: EditSession) {
        guard let payload = try? JSONEncoder().encode(session.state) else { return }
        if let record = record(for: session.assetID) {
            record.payload = payload
            record.updatedAt = session.updatedAt
        } else {
            context.insert(EditSessionRecord(assetID: session.assetID, payload: payload, updatedAt: session.updatedAt))
        }
        try? context.save()
    }

    func delete(assetID: String) {
        if let record = record(for: assetID) {
            context.delete(record)
            try? context.save()
        }
    }
}

/// Сессии в памяти — тесты и превью.
@MainActor
final class InMemorySessionStore: EditSessionStore {
    private(set) var sessions: [String: EditSession] = [:]

    init() {}

    func session(for assetID: String) -> EditSession? { sessions[assetID] }
    func save(_ session: EditSession) { sessions[session.assetID] = session }
    func delete(assetID: String) { sessions[assetID] = nil }
}
