import AquaEngine
import Foundation
import Observation
import UIKit

/// Связка модели редактора с загрузкой файла, Magic Wand и рендером превью.
@MainActor
@Observable
final class PhotoEditorController: EditorController {
    let model: EditorModel
    private(set) var renderer: PhotoRenderer?
    /// Счётчик готовых кадров рендера — по нему SwiftUI обновляет `MTKView`.
    private(set) var frameToken: UInt64 = 0
    /// Замеры для отчёта и отладки.
    private(set) var analysisSeconds: Double?
    private(set) var loadSeconds: Double?

    @ObservationIgnored private var requestToken: UInt64 = 0
    @ObservationIgnored private var requestTimes: [UInt64: Double] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(model: EditorModel) {
        self.model = model
    }

    /// Загрузка файла и (если нет сохранённой сессии) Magic Wand.
    func start(fitPixels: CGSize) {
        guard task == nil else { return }
        task = Task { await load(fitPixels: fitPixels) }
    }

    func stop() {
        task?.cancel()
    }

    // MARK: EditorController

    var loadingProgress: Double? { nil }
    var analysisProgress: Double? { nil }
    func editChanged() { render() }
    /// Сравнение и удержание рисует сам `PhotoCanvas` по `model`.
    func compareChanged() {}
    func sceneDidDeactivate() {}

    var isExportReady: Bool { renderer != nil && model.edit != nil }

    func exportPayload() -> ExportPayload? {
        guard let renderer, let edit = model.edit else { return nil }
        return .photo(renderer.photo, edit)
    }

    func splitThumbnail(maxSide: CGFloat) async -> UIImage? {
        guard let frame = renderer?.currentFrame() else { return nil }
        let watermark = ProAccess.shared.watermark
        let original = frame.original
        let result = watermark?.apply(to: frame.result) ?? frame.result
        return await Task.detached(priority: .userInitiated) {
            SplitThumbnail.make(original: original, result: result, maxSide: maxSide)
        }.value
    }

    var presetPreviewKey: PresetPreviewKey {
        PresetPreviewKey(isReady: renderer != nil, analysis: model.edit?.analysis,
                         autoParams: model.edit?.autoParams ?? Params())
    }

    var presetPreviewFrame: Int { 0 }

    func presetPreviews(_ params: [Params], maxSide: CGFloat) async -> [UIImage?] {
        guard let frame = renderer?.currentFrame() else { return params.map { _ in nil } }
        let original = frame.original
        let analysis = frame.analysis
        let small = PresetPreview.scaled(original, maxSide: maxSide)
        return await PresetPreview.renderAll(count: params.count) { index in
            PresetPreview.render(Pipeline().apply(params[index], analysis: analysis, to: small), extent: small.extent)
        }
    }

    private func load(fitPixels: CGSize) async {
        let started = Date()
        do {
            let photo = try await PhotoLoader.load(assetID: model.assetID, preference: AppSettings.shared.rawPreference)
            let renderer = PhotoRenderer(photo: photo)
            await Task.detached(priority: .userInitiated) { renderer.preparePreview(fitPixels: fitPixels) }.value
            self.renderer = renderer
            loadSeconds = Date().timeIntervalSince(started)
            frameToken &+= 1
            if model.fileLoaded() { await runMagicWand() }
            else { render() }
        } catch {
            model.loadingFailed(error.localizedDescription)
        }
    }

    /// Start over на запросе Continue / Start over.
    func startOver() {
        if model.startOver() {
            Task { await runMagicWand() }
        }
    }

    func continueSession() {
        model.continueSession()
        render()
    }

    /// Magic Wand на полном кадре (анализ уменьшает копию до 512 px внутри `Analyzer`).
    private func runMagicWand() async {
        guard let renderer else { return }
        let image = renderer.photo.image
        let started = ProcessInfo.processInfo.systemUptime
        let result = await Task.detached(priority: .userInitiated) { Analyzer().analyze(image) }.value
        analysisSeconds = ProcessInfo.processInfo.systemUptime - started
        PhotoRenderer.log.info("Magic Wand \(renderer.photo.pixelSize.debugDescription, privacy: .public): \(self.analysisSeconds ?? 0, format: .fixed(precision: 3)) s")
        model.magicWandFinished(result)
        render()
    }

    /// Новое значение правок → кадр превью (на очереди рендера; промежуточные запросы пропускаются).
    func render() {
        guard let renderer, let edit = model.edit else { return }
        requestToken &+= 1
        let token = requestToken
        requestTimes[token] = ProcessInfo.processInfo.systemUptime
        renderer.request(params: edit.params, analysis: edit.analysis, token: token, rendered: Self.renderedHandler(controller: self))
    }

    private nonisolated static func renderedHandler(controller: PhotoEditorController) -> @Sendable (UInt64) -> Void {
        { [weak controller] token in
            Task { @MainActor in controller?.frameRendered(token) }
        }
    }

    private func frameRendered(_ token: UInt64) {
        frameToken &+= 1
        if let requested = requestTimes.removeValue(forKey: token) {
            let latency = (ProcessInfo.processInfo.systemUptime - requested) * 1000
            PhotoRenderer.log.debug("slider → frame \(latency, format: .fixed(precision: 1)) ms (build \(self.renderer?.lastBuildMilliseconds ?? 0, format: .fixed(precision: 1)) ms)")
            if ProcessInfo.processInfo.environment["AQUA_TIMING"] != nil {
                print(String(format: "[timing] slider→frame %.1f ms, build %.1f ms", latency, renderer?.lastBuildMilliseconds ?? 0))
            }
        }
        // Пропущенные (заменённые) запросы.
        requestTimes = requestTimes.filter { $0.key > token }
    }
}
