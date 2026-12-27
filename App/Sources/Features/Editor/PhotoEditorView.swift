import AquaEngine
import AquaVideo
import SwiftData
import SwiftUI

/// Вход в редактор фото из галереи: создаёт модель с хранилищем сессий SwiftData.
struct PhotoEditorScreen: View {
    let assetID: String
    @Environment(\.modelContext) private var modelContext
    @State private var controller: PhotoEditorController?

    var body: some View {
        Group {
            if let controller {
                PhotoEditorView(controller: controller)
            } else {
                Color.black.toolbar(.hidden, for: .navigationBar)
            }
        }
        .onAppear {
            if controller == nil {
                controller = PhotoEditorController(
                    model: EditorModel(assetID: assetID, store: Self.sessionStore(assetID: assetID, context: modelContext)))
            }
        }
    }

    /// Сессия примера — только в памяти (в базе и медиатеке её нет).
    private static func sessionStore(assetID: String, context: ModelContext) -> EditSessionStore {
        ExampleMedia.isExample(assetID) ? InMemorySessionStore() : SwiftDataSessionStore(context: context)
    }
}

/// S08 (фото) + S10: общий каркас `EditorScaffold` с холстом фото (`PhotoCanvas`), без панели видео.
struct PhotoEditorView: View {
    let controller: PhotoEditorController
    @Environment(\.displayScale) private var displayScale

    private var model: EditorModel { controller.model }

    var body: some View {
        EditorScaffold(controller: controller, media: .photo) {
            GeometryReader { proxy in
                PhotoCanvas(renderer: controller.renderer, frameToken: controller.frameToken, compare: model.displayCompare,
                            showsOriginal: model.showsOriginal,
                            watermark: ProAccess.shared.watermark,
                            onHold: { model.isHolding = $0 },
                            onSplit: { model.setSplit($0) })
                    .onAppear {
                        controller.start(fitPixels: CGSize(width: proxy.size.width * displayScale,
                                                           height: proxy.size.height * displayScale))
                    }
            }
        } panel: {
            EmptyView()
        }
    }
}
