import SwiftUI

/// Корень: первый запуск (S02 → S03 → S04, `LaunchFlow`), затем галерея S06 с навигацией в редакторы.
/// Тема S16 (Appearance) — для галереи, списков и настроек; редактор всегда тёмный.
struct RootView: View {
    @State private var access = PhotoAccess()
    @State private var gallery = GalleryModel()
    @State private var path: [MediaRoute] = []
    @State private var settings = AppSettings.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(BatchCenter.self) private var batch
    @Environment(LaunchFlow.self) private var flow
    @Environment(ProAccess.self) private var pro

    var body: some View {
        Group {
            switch flow.step(accessShowsIntro: access.showsIntro, isPro: pro.isPro) {
            case .onboarding:
                OnboardingView {
                    withAnimation { flow.finishOnboarding() }
                }
                .transition(.opacity)
            case .access:
                AccessIntroView(access: access)
            case .softPaywall:
                // S04: тот же экран, что S17; закрытие ведёт в галерею, больше не показывается.
                PaywallView(reason: .onboarding) {
                    withAnimation { flow.closeSoftPaywall() }
                }
            case .main:
                NavigationStack(path: $path) {
                    GalleryView(access: access, model: gallery) { path.append($0) }
                        .navigationDestination(for: MediaRoute.self) { route in
                            switch route {
                            case .photo(let id): PhotoEditorScreen(assetID: id)
                            case .video(let id): VideoEditorScreen(assetID: id)
                            case .batch(let id): BatchScreen(jobID: id)
                            }
                        }
                }
            }
        }
        .preferredColorScheme(settings.appearance.colorScheme)
        .task {
            // Картинки paywall и онбординга — заранее, когда первый экран уже показан: не в ущерб старту и галерее.
            try? await Task.sleep(for: .seconds(1.5))
            ExampleArt.shared.prepare(priority: .utility)
        }
        .onChange(of: flow.isReplaying) { _, replaying in
            // Повтор онбординга из S18: листы закрываются вместе с галереей, после — снова галерея.
            if replaying { path = [] }
        }
        .onChange(of: scenePhase) { _, phase in
            // Доступ могли поменять в Настройках, пока приложение было в фоне.
            if phase == .active { access.refresh() }
            batch.scenePhaseChanged(isBackground: phase == .background)
        }
    }
}
