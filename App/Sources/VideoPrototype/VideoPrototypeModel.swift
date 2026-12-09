@preconcurrency import AVFoundation
import AquaEngine
import AquaVideo
import Observation
import Photos
import PhotosUI
import SwiftUI

/// Состояние отладочного экрана видео (этап 2). На этапе 4 его заменит S09.
@MainActor
@Observable
final class VideoPrototypeModel {
    enum Phase: Equatable {
        case empty
        case loading
        case analyzing(Double)
        case ready
        case failed(String)
    }

    enum ExportPhase: Equatable {
        case idle
        case exporting(Double)
        case done(URL)
        case saving
        case saved
        case failed(String)
    }

    /// Разрешение превью (отладка): полный размер или 1080 по короткой стороне.
    enum PreviewSize: String, CaseIterable {
        case full
        case hd1080
    }

    private(set) var phase: Phase = .empty
    private(set) var exportPhase: ExportPhase = .idle
    private(set) var player: AVPlayer?
    /// Превью без композиции (симулятор), см. `previewThroughComposition`.
    private(set) var directPreview: DirectPreview?
    private(set) var displaySize = CGSize(width: 9, height: 16)
    private(set) var isPlaying = false
    private(set) var currentTime = 0.0
    private(set) var duration = 0.0
    private(set) var analysisSeconds = 0.0
    private(set) var sceneCount = 0
    private(set) var renderedFPS = 0.0
    private(set) var buildMilliseconds = 0.0

    var isMuted = false {
        didSet { player?.isMuted = isMuted }
    }

    /// Цикл S09: Результат → Split → Оригинал.
    private(set) var mode: CompareMode = .result
    private(set) var splitPosition = 0.5
    private(set) var isHolding = false
    private(set) var colorCorrection = 0.0
    var previewSize: PreviewSize = .hd1080 {
        didSet { if previewSize != oldValue { Task { await rebuildComposition() } } }
    }

    @ObservationIgnored private let state = VideoRenderState()
    @ObservationIgnored private var asset: AVURLAsset?
    @ObservationIgnored private var sourceURL: URL?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private var isScrubbing = false

    // MARK: Загрузка

    func load(_ item: PhotosPickerItem) {
        loadTask?.cancel()
        exportTask?.cancel()
        loadTask = Task { await performLoad(item) }
    }

    /// Видео из галереи S06 (этап 3): ассет «Фото» по `localIdentifier`, без копирования файла.
    func load(assetID: String) {
        loadTask?.cancel()
        exportTask?.cancel()
        loadTask = Task { await performLoad(assetID: assetID) }
    }

    /// Уход с экрана (кнопка «назад»): остановить плеер, анализ и экспорт.
    func stop() {
        loadTask?.cancel()
        exportTask?.cancel()
        tearDownPlayer()
    }

    private func performLoad(_ item: PhotosPickerItem) async {
        tearDownPlayer()
        exportPhase = .idle
        phase = .loading
        do {
            guard let movie = try await item.loadTransferable(type: MovieFile.self) else {
                phase = .failed("No video")
                return
            }
            Self.removeStaleSources(keeping: movie.url)
            await prepare(AVURLAsset(url: movie.url))
        } catch is CancellationError {
            phase = .empty
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func performLoad(assetID: String) async {
        tearDownPlayer()
        exportPhase = .idle
        phase = .loading
        guard let phAsset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            phase = .failed("No video")
            return
        }
        let options = PHVideoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        let box: AssetBox? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: options,
                                                    resultHandler: Self.avAssetHandler(continuation))
        }
        guard let urlAsset = box?.asset as? AVURLAsset else {
            // Slow-motion и другие ролики-композиции отладочный экран не открывает.
            phase = .failed("Unsupported video")
            return
        }
        await prepare(urlAsset)
    }

    /// Ответ PhotoKit приходит на его очереди: замыкание создаётся вне `@MainActor`.
    private nonisolated static func avAssetHandler(
        _ continuation: CheckedContinuation<AssetBox?, Never>
    ) -> @Sendable (AVAsset?, AVAudioMix?, [AnyHashable: Any]?) -> Void {
        { asset, _, _ in continuation.resume(returning: asset.map(AssetBox.init)) }
    }

    private struct AssetBox: @unchecked Sendable {
        let asset: AVAsset
    }

    private func prepare(_ asset: AVURLAsset) async {
        do {
            sourceURL = asset.url
            self.asset = asset
            duration = try await asset.load(.duration).seconds
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                displaySize = try await VideoCompositionFactory.Geometry.load(track).displaySize
            }
            phase = .analyzing(0)
            let started = Date()
            let timeline = try await VideoAnalyzer().analyze(asset: asset) { [weak self] progress in
                Task { @MainActor in
                    if case .analyzing = self?.phase { self?.phase = .analyzing(progress) }
                }
            }
            try Task.checkCancellation()
            analysisSeconds = Date().timeIntervalSince(started)
            sceneCount = timeline.sceneCount
            state.timeline = timeline
            state.params = timeline.params
            colorCorrection = timeline.params[.colorCorrection]
            mode = .result
            state.mode = .result
            try await makePlayer(asset)
            phase = .ready
        } catch is CancellationError {
            phase = .empty
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// KVO вызывает обработчик на очереди AVFoundation: замыкание не должно наследовать `@MainActor`.
    private nonisolated static func statusHandler(
        onFailure: @escaping @Sendable (String) -> Void
    ) -> @Sendable (AVPlayerItem, NSKeyValueObservedChange<AVPlayerItem.Status>) -> Void {
        { item, _ in
            guard item.status == .failed else { return }
            onFailure(item.error?.localizedDescription ?? "Playback failed")
        }
    }

    /// Блок изменений «Фото» выполняется на очереди PhotoKit, а не на главной: он не должен
    /// наследовать изоляцию `@MainActor` (иначе Swift 6 падает на проверке очереди).
    private nonisolated static func creationChanges(url: URL, date: Date?) -> @Sendable () -> Void {
        {
            let request = PHAssetCreationRequest.forAsset()
            if let date { request.creationDate = date }
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: url, options: options)
        }
    }

    /// Копии исходников и несохранённые результаты прошлых экспортов во временной папке: оставляем только
    /// текущий исходник (в том числе после прошлых запусков).
    private static func removeStaleSources(keeping current: URL) {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where (file.lastPathComponent.hasPrefix("source-") || file.lastPathComponent.hasPrefix("corrected-")) && file.standardizedFileURL != current.standardizedFileURL {
            try? fm.removeItem(at: file)
        }
    }

    private func makePlayer(_ asset: AVURLAsset) async throws {
        let item = AVPlayerItem(asset: asset)
        if Self.previewThroughComposition {
            item.videoComposition = try await composition(for: asset)
        } else {
            directPreview = DirectPreview(item: item, processor: try await processor(for: asset))
        }
        // Ошибка элемента (например, композиция не запустилась) — на экран, а не чёрный кадр.
        statusObservation = item.observe(\.status, changeHandler: Self.statusHandler { [weak self] message in
            Task { @MainActor in self?.phase = .failed(message) }
        })
        let player = AVPlayer(playerItem: item)
        player.isMuted = isMuted
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.isScrubbing { self.currentTime = time.seconds }
                self.isPlaying = player.timeControlStatus != .paused
            }
        }
        self.player = player
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                self.renderedFPS = self.state.renderedFPS
                self.buildMilliseconds = self.state.averageBuildMilliseconds
            }
        }
    }

    /// Превью через `AVVideoComposition` (устройство) или через `DirectPreview` (симулятор iOS 27,
    /// где `AVPlayer` не запускает композиции с CI-обработчиком: ошибка −12784). Переопределение для
    /// проверки: переменная окружения `AQUA_PREVIEW=composition|output`.
    static let previewThroughComposition: Bool = {
        switch ProcessInfo.processInfo.environment["AQUA_PREVIEW"] {
        case "composition": return true
        case "output": return false
        default:
            #if targetEnvironment(simulator)
            return false
            #else
            return true
            #endif
        }
    }()

    private var previewPurpose: VideoCompositionFactory.Purpose {
        .preview(maxShortSide: previewSize == .full ? nil : 1080)
    }

    private func composition(for asset: AVURLAsset) async throws -> AVVideoComposition {
        try await VideoCompositionFactory.make(asset: asset, state: state, purpose: previewPurpose)
    }

    private func processor(for asset: AVURLAsset) async throws -> FrameProcessor {
        try await FrameProcessor.make(asset: asset, state: state, purpose: previewPurpose)
    }

    /// Смена разрешения превью: новая композиция у того же `AVPlayerItem`, плеер не пересоздаётся.
    private func rebuildComposition() async {
        guard let asset, let item = player?.currentItem else { return }
        if let directPreview {
            if let processor = try? await processor(for: asset) { directPreview.processor = processor }
        } else {
            item.videoComposition = try? await composition(for: asset)
            refreshFrame()
        }
    }

    private func tearDownPlayer() {
        statsTask?.cancel()
        directPreview?.stop()
        directPreview = nil
        statusObservation = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
    }

    // MARK: Плеер

    func togglePlay() {
        guard let player else { return }
        if player.timeControlStatus == .paused {
            if let item = player.currentItem, item.currentTime() >= item.duration - CMTime(value: 1, timescale: 30) {
                player.seek(to: .zero)
            }
            player.play()
        } else {
            player.pause()
        }
        isPlaying = player.timeControlStatus != .paused || player.rate > 0
    }

    func scrub(to seconds: Double, finished: Bool) {
        isScrubbing = !finished
        currentTime = seconds
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// На паузе композиция не перерисовывает кадр при смене состояния: повторный seek на то же время
    /// с нулевым допуском (QA1966, форум Apple 121209).
    private func refreshFrame() {
        if let directPreview {
            directPreview.redraw()
            return
        }
        guard let player, player.timeControlStatus == .paused else { return }
        player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    // MARK: Коррекция и сравнение

    func setColorCorrection(_ value: Double) {
        colorCorrection = value
        var params = state.params
        params[.colorCorrection] = value
        state.params = params
        refreshFrame()
    }

    func cycleMode() {
        switch mode {
        case .result: mode = .split(splitPosition)
        case .split: mode = .original
        case .original: mode = .result
        }
        state.mode = mode
        refreshFrame()
    }

    func setSplit(_ x: Double) {
        splitPosition = CompareMode.clampedSplit(x)
        mode = .split(splitPosition)
        state.mode = mode
        refreshFrame()
    }

    func setHolding(_ holding: Bool) {
        guard holding != isHolding else { return }
        isHolding = holding
        state.isHoldingOriginal = holding
        refreshFrame()
    }

    // MARK: Экспорт

    func startExport() {
        guard let asset, let sourceURL else { return }
        player?.pause()
        exportPhase = .exporting(0)
        let state = self.state
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("corrected-\(UUID().uuidString)")
            .appendingPathExtension(sourceURL.pathExtension.lowercased() == "mov" ? "mov" : "mp4")
        let onProgress: @Sendable (Double) -> Void = { [weak self] progress in
            Task { @MainActor in
                if case .exporting = self?.exportPhase { self?.exportPhase = .exporting(progress) }
            }
        }
        exportTask = Task {
            do {
                let result = try await VideoExporter().export(
                    asset: asset, state: state, to: destination, fileType: VideoExporter.fileType(for: sourceURL),
                    progress: onProgress)
                exportPhase = .done(result.url)
            } catch is CancellationError {
                exportPhase = .idle
            } catch {
                exportPhase = .failed(error.localizedDescription)
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    func saveToPhotos() {
        guard case .done(let url) = exportPhase else { return }
        exportPhase = .saving
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                exportPhase = .failed("Photos access denied")
                return
            }
            // Дата съёмки исходника (в файле она тоже есть, но «Фото» берёт дату из запроса).
            var creationDate: Date?
            if let item = try? await asset?.load(.creationDate) { creationDate = try? await item.load(.dateValue) }
            let date = creationDate
            do {
                try await PHPhotoLibrary.shared().performChanges(Self.creationChanges(url: url, date: date))
                exportPhase = .saved
            } catch {
                exportPhase = .failed(error.localizedDescription)
            }
        }
    }
}

/// Видео из PhotosPicker как файл (копия во временной папке приложения).
struct MovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("source-\(UUID().uuidString)").appendingPathExtension(ext)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return MovieFile(url: copy)
        }
    }
}
