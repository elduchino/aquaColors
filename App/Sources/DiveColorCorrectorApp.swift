import SwiftData
import SwiftUI

@main
struct DiveColorCorrectorApp: App {
    init() {
        LaunchMetrics.mark("app.init")
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(for: EditSessionRecord.self)
    }
}
