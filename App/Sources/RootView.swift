import SwiftUI

/// Корень: S03 (пока доступ не запрошен) или галерея S06 с навигацией в редакторы.
struct RootView: View {
    @State private var access = PhotoAccess()
    @State private var gallery = GalleryModel()
    @State private var path: [MediaRoute] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if access.showsIntro {
                AccessIntroView(access: access)
            } else {
                NavigationStack(path: $path) {
                    GalleryView(access: access, model: gallery) { path.append($0) }
                        .navigationDestination(for: MediaRoute.self) { route in
                            switch route {
                            case .photo(let id): PhotoEditorScreen(assetID: id)
                            case .video(let id): VideoPrototypeView(assetID: id)
                            }
                        }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Доступ могли поменять в Настройках, пока приложение было в фоне.
            if phase == .active { access.refresh() }
        }
    }
}
