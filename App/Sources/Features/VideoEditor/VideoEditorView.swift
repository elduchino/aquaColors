import AVFoundation
import AquaVideo
import SwiftData
import SwiftUI

/// Вход в редактор видео из галереи: создаёт модель с хранилищем сессий SwiftData.
struct VideoEditorScreen: View {
    let assetID: String
    @Environment(\.modelContext) private var modelContext
    @State private var controller: VideoEditorController?

    var body: some View {
        Group {
            if let controller {
                VideoEditorView(controller: controller)
            } else {
                Color.black.toolbar(.hidden, for: .navigationBar)
            }
        }
        .onAppear {
            if controller == nil {
                controller = VideoEditorController(
                    model: EditorModel(assetID: assetID, store: Self.sessionStore(assetID: assetID, context: modelContext)))
            }
        }
    }

    /// Сессия примера — только в памяти (в базе и медиатеке её нет).
    private static func sessionStore(assetID: String, context: ModelContext) -> EditSessionStore {
        ExampleMedia.isExample(assetID) ? InMemorySessionStore() : SwiftDataSessionStore(context: context)
    }
}

/// S09 + S10 для видео: общий каркас `EditorScaffold` с холстом ролика (`VideoCanvas`, mute в углу кадра,
/// метка «1080p preview») и панелью видео над лентой.
struct VideoEditorView: View {
    let controller: VideoEditorController

    private var model: EditorModel { controller.model }

    var body: some View {
        EditorScaffold(controller: controller, media: .video) {
            GeometryReader { proxy in
                let frame = AVMakeRect(aspectRatio: controller.displaySize, insideRect: CGRect(origin: .zero, size: proxy.size))
                ZStack(alignment: .topLeading) {
                    VideoCanvas(player: controller.player, directPreview: controller.directPreview,
                                displaySize: controller.displaySize, compare: model.displayCompare,
                                showsOriginal: model.showsOriginal,
                                onHold: { model.isHolding = $0 },
                                onSplit: { model.setSplit($0) })
                    if controller.player != nil {
                        frameDecorations
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                    }
                }
            }
            .onAppear { controller.start() }
        } panel: {
            if controller.player != nil {
                VideoPanel(transport: controller.transport)
            }
        }
    }

    /// Mute в углу кадра и метка сниженного превью; остальная площадь кадра пропускает жесты к холсту.
    private var frameDecorations: some View {
        Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                if controller.isReducedPreview {
                    FrameTag(text: Text("video.preview1080"), systemImage: "exclamationmark.triangle.fill",
                             iconColor: Palette.sunlit)
                        .padding(Spacing.xs)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("video.preview1080")
                }
            }
            // Слева снизу: справа снизу — знак Free (этап 6), кнопка закрывала бы его.
            .overlay(alignment: .bottomLeading) {
                Button {
                    controller.toggleMute()
                } label: {
                    OverlayIconLabel(systemImage: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .padding(4)
                .accessibilityLabel(Text(controller.isMuted ? "video.unmute" : "video.mute"))
                .accessibilityIdentifier("video.mute")
            }
    }
}

/// Панель видео S09 (над лентой): Play / Pause, текущее время, таймлайн на всю ширину, длительность или остаток.
struct VideoPanel: View {
    let transport: VideoTransport

    var body: some View {
        HStack(spacing: 6) {
            Button {
                transport.togglePlay()
            } label: {
                Image(systemName: transport.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.white)
            .accessibilityLabel(Text(transport.isPlaying ? "video.pause" : "video.play"))
            .accessibilityIdentifier("video.playPause")

            Text(verbatim: transport.elapsedText)
                .font(Typography.data())
                .foregroundStyle(.white)
                .frame(minWidth: 34, alignment: .trailing)
                .accessibilityHidden(true)

            Slider(value: Binding(get: { transport.currentTime }, set: { transport.scrub(to: $0) }),
                   in: 0...max(transport.duration, 0.01)) { editing in
                if editing { transport.beginScrub() } else { transport.endScrub() }
            }
            .tint(.white)
            .accessibilityLabel(Text("video.timeline"))
            .accessibilityValue(Text(verbatim: transport.accessibilityValue))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: transport.step(by: VideoTransport.accessibilityStep)
                case .decrement: transport.step(by: -VideoTransport.accessibilityStep)
                @unknown default: break
                }
            }
            .accessibilityIdentifier("video.timeline")

            Button {
                transport.toggleTimeFormat()
            } label: {
                Text(verbatim: transport.trailingText)
                    .font(Typography.data())
                    .frame(minWidth: 40, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .accessibilityLabel(Text(transport.showsRemaining ? "video.time.remaining" : "video.time.duration"))
            .accessibilityValue(Text(verbatim: transport.trailingText))
            .accessibilityHint(Text(transport.showsRemaining ? "video.time.hintDuration" : "video.time.hintRemaining"))
            .accessibilityIdentifier("video.trailingTime")
        }
        .padding(.horizontal, Spacing.xs)
        .padding(.vertical, 2)
        .background(Palette.Editor.background)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
