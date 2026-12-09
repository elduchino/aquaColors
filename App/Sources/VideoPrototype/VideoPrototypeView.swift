import AVFoundation
import AquaVideo
import PhotosUI
import SwiftUI

/// Отладочный экран-прототип видео (этап 2): выбор ролика, плеер с композицией, Color Correction,
/// цикл Результат → Split → Оригинал, перетаскивание линии, удержание = оригинал, экспорт.
/// На этапе 4 его заменит S09. С этапа 3 открывается из галереи по тапу на видео (`assetID`);
/// назад — системная кнопка навигации.
struct VideoPrototypeView: View {
    var assetID: String?
    @State private var model = VideoPrototypeModel()
    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 10) {
            header
            ZStack {
                Color.black
                content
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            if model.phase == .ready {
                transport
                controls
                exportBar
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .onChange(of: pickerItem) { _, item in
            if let item { model.load(item) }
        }
        .task {
            if let assetID, model.phase == .empty { model.load(assetID: assetID) }
        }
        .onDisappear { model.stop() }
        .navigationTitle(Text("video.debugTitle"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var header: some View {
        HStack {
            Spacer()
            // Без перекодирования: HEVC остаётся HEVC (иначе PhotosPicker может отдать H.264).
            PhotosPicker(selection: $pickerItem, matching: .videos, preferredItemEncoding: .current, photoLibrary: .shared()) {
                Label("video.choose", systemImage: "film")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .empty:
            Text("video.empty").foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
        case .loading:
            ProgressView("video.loading").tint(.white).foregroundStyle(.white)
        case .analyzing(let progress):
            VStack(spacing: 8) {
                ProgressView(value: progress) { Text("video.analyzing") }
                Text(verbatim: "\(Int(progress * 100)) %").monospacedDigit()
            }
            .foregroundStyle(.white)
            .padding(32)
        case .failed(let message):
            VStack {
                Text("video.failed").font(.headline)
                Text(verbatim: message).font(.caption)
            }
            .foregroundStyle(.white)
            .padding()
        case .ready:
            if let player = model.player {
                VideoStage(model: model, player: player)
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 28)
            }
            .accessibilityLabel(Text(model.isPlaying ? "video.pause" : "video.play"))
            Text(verbatim: Self.time(model.currentTime)).monospacedDigit().font(.caption)
            Slider(value: Binding(get: { model.currentTime }, set: { model.scrub(to: $0, finished: false) }),
                   in: 0...max(model.duration, 0.1)) { editing in
                if !editing { model.scrub(to: model.currentTime, finished: true) }
            }
            Text(verbatim: Self.time(model.duration)).monospacedDigit().font(.caption)
            Button {
                model.isMuted.toggle()
            } label: {
                Image(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 28)
            }
            .accessibilityLabel(Text(model.isMuted ? "video.unmute" : "video.mute"))
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack {
                Button {
                    model.cycleMode()
                } label: {
                    Label(modeTitle, systemImage: modeIcon).frame(minWidth: 110, alignment: .leading)
                }
                .buttonStyle(.bordered)
                Spacer()
                Picker(selection: $model.previewSize) {
                    Text("video.preview.full").tag(VideoPrototypeModel.PreviewSize.full)
                    Text("video.preview.1080").tag(VideoPrototypeModel.PreviewSize.hd1080)
                } label: {
                    Text("video.preview")
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }
            HStack {
                Text("tool.colorCorrection").font(.subheadline)
                Slider(value: Binding(get: { model.colorCorrection }, set: { model.setColorCorrection(($0 * 100).rounded() / 100) }),
                       in: 0...1)
                Text(verbatim: String(format: "%.2f", model.colorCorrection)).monospacedDigit().frame(width: 40)
            }
            Text(verbatim: String(format: "%.0f fps · %.1f ms/frame · analysis %.1f s · scenes %d",
                                  model.renderedFPS, model.buildMilliseconds, model.analysisSeconds, model.sceneCount))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var exportBar: some View {
        switch model.exportPhase {
        case .idle:
            Button("video.export") { model.startExport() }.buttonStyle(.borderedProminent)
        case .exporting(let progress):
            HStack {
                ProgressView(value: progress) { Text("video.exporting") }
                Text(verbatim: "\(Int(progress * 100)) %").monospacedDigit().font(.caption)
                Button("video.cancel", role: .cancel) { model.cancelExport() }
            }
        case .done:
            HStack {
                Text("video.exported")
                Button("video.saveToPhotos") { model.saveToPhotos() }.buttonStyle(.borderedProminent)
            }
        case .saving:
            ProgressView("video.saving")
        case .saved:
            HStack {
                Label("video.saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Button("video.exportAgain") { model.startExport() }
            }
        case .failed(let message):
            HStack {
                Text(verbatim: message).font(.caption).foregroundStyle(.red)
                Button("video.export") { model.startExport() }
            }
        }
    }

    private var modeTitle: LocalizedStringKey {
        switch model.mode {
        case .result: "video.mode.result"
        case .split: "video.mode.split"
        case .original: "video.mode.original"
        }
    }

    private var modeIcon: String {
        switch model.mode {
        case .result: "wand.and.stars"
        case .split: "rectangle.split.2x1"
        case .original: "photo"
        }
    }

    static func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Кадр видео: слой плеера, линия split (перетаскивается), удержание пальцем = оригинал.
private struct VideoStage: View {
    let model: VideoPrototypeModel
    let player: AVPlayer

    var body: some View {
        GeometryReader { proxy in
            let rect = AVMakeRect(aspectRatio: model.displaySize, insideRect: CGRect(origin: .zero, size: proxy.size))
            ZStack(alignment: .topLeading) {
                Group {
                    if let preview = model.directPreview {
                        DirectPreviewView(preview: preview)
                    } else {
                        PlayerLayerView(player: player)
                    }
                }
                    .contentShape(Rectangle())
                    .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 30) {
                    } onPressingChanged: { pressing in
                        model.setHolding(pressing)
                    }
                if case .split(let x) = model.mode, !model.isHolding {
                    splitLine(x: x, in: rect)
                }
                if model.isHolding {
                    Text("video.mode.original")
                        .font(.caption.bold())
                        .padding(6)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .position(x: rect.midX, y: rect.minY + 20)
                }
            }
            .coordinateSpace(name: Self.space)
        }
    }

    static let space = "videoStage"

    private func splitLine(x: Double, in rect: CGRect) -> some View {
        let lineX = rect.minX + rect.width * x
        return ZStack {
            Rectangle().fill(.white).frame(width: 2, height: rect.height)
            Circle().fill(.white).frame(width: 28, height: 28)
                .overlay(Image(systemName: "arrow.left.and.right").font(.caption.bold()).foregroundStyle(.black))
        }
        .frame(width: 44, height: rect.height)
        .contentShape(Rectangle())
        .position(x: lineX, y: rect.midY)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onChanged { value in
            // Координата пальца относительно кадра; линия ограничена 10–90 %.
            model.setSplit((value.location.x - rect.minX) / max(rect.width, 1))
        })
        .accessibilityLabel(Text("video.splitLine"))
    }
}

/// `AVPlayerLayer` для SwiftUI (без системных контролов).
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    final class LayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }
}

#Preview {
    VideoPrototypeView()
}
