import SwiftData
import SwiftUI

@main
struct DiveColorCorrectorApp: App {
    /// Сессии правок, свои пресеты и очередь пачки — одна база SwiftData.
    private let container: ModelContainer
    @State private var presets: PresetLibrary
    @State private var batch: BatchCenter
    @State private var flow = LaunchFlow()

    init() {
        LaunchMetrics.mark("app.init")
        // Остатки прошлых экспортов (Share, прерванный рендер) — в фоне, не задерживая старт.
        Task.detached(priority: .utility) { ExportFiles.purge() }
        let container: ModelContainer
        do {
            container = try ModelContainer(for: EditSessionRecord.self, PresetRecord.self, BatchJobRecord.self)
        } catch {
            // База повреждена или схема несовместима: работаем без сохранения, чем не запускаемся.
            container = try! ModelContainer(for: EditSessionRecord.self, PresetRecord.self, BatchJobRecord.self,
                                            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        }
        self.container = container
        _presets = State(initialValue: PresetLibrary(store: SwiftDataPresetStore(context: container.mainContext), pro: .shared))
        let batch = BatchCenter(store: SwiftDataBatchStore(context: container.mainContext),
                                worker: PhotoKitBatchWorker(sessions: SwiftDataSessionStore(context: container.mainContext)))
        batch.recoverAtLaunch()
        _batch = State(initialValue: batch)
        // StoreKit 2: права при запуске и слушатель `Transaction.updates` на всё время работы.
        PurchaseStore.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(presets)
                .environment(batch)
                .environment(ProAccess.shared)
                .environment(PurchaseStore.shared)
                .environment(flow)
        }
        .modelContainer(container)
    }
}
