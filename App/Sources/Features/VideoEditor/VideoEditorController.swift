@preconcurrency import AVFoundation
import AquaEngine
import AquaVideo
import Foundation
import Observation
import os
import UIKit

/// Связка модели редактора с роликом S09: загрузка из «Фото» (iCloud — с процентами), плеер (оригинал
/// виден сразу, ещё во время анализа), анализ → `VideoTimeline` с кэшем, превью через композицию
/// (устройство) или `DirectPreview` (симулятор), авто-1080p, звук.
///
/// Magic Wand для видео — таймлайн по сценам (`VideoTimeline`); ползунки меняют `Params`, которые
/// применяются поверх таймлайна ко всему ролику. Состояние рендера (`VideoRenderState`) обработчик кадра
/// читает на каждом кадре — плеер не пересоздаётся.
@MainActor
@Observable
final class VideoEditorController: EditorController {
    let model: EditorModel
    let transport = VideoTransport()
    private(set) var loadingProgress: Double?
    private(set) var analysisProgress: Double?
    private(set) var player: AVPlayer?
    private(set) var directPreview: DirectPreview?
    /// Размер кадра на экране (после поворота).
    private(set) var displaySize = CGSize(width: 16, height: 9)
    /// Mute — на сессию редактора, по умолчанию звук включён.
    private(set) var isMuted = false
    /// Превью снижено до 1080p (метка над кадром).
    private(set) var isReducedPreview = false
    /// Замеры для отчёта и отладки.
    private(set) var analysisSeconds: Double?

    static let log = Logger(subsystem: "com.alfapine.divecolorcorrector", category: "video")

    @ObservationIgnored let state = VideoRenderState()
    @ObservationIgnored private let cache: TimelineCache
    @ObservationIgnored private var asset: AVAsset?
    @ObservationIgnored private var key: TimelineCache.Key?
    @ObservationIgnored private var timeline: VideoTimeline?
    @ObservationIgnored private var control: AVPlayerControl?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var monitor: PreviewQualityMonitor?
    @ObservationIgnored private var isStopped = false

    init(model: EditorModel, cache: TimelineCache = .shared) {
        self.model = model
        self.cache = cache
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

    // MARK: Открытие

    func start() {
        guard loadTask == nil, !isStopped else { return }
        LaunchMetrics.logFootprint("video editor open")
        loadTask = Task { await load() }
    }

    private func load() async {
        do {
            let loaded = try await VideoAssetLoader.load(assetID: model.assetID, progress: Self.loadingProgressHandler(WeakRef(self)))
            try Task.checkCancellation()
            loadingProgress = nil
            asset = loaded.asset
            key = TimelineCache.Key(assetID: model.assetID, modified: loaded.modified)
            try await preparePlayer(loaded.asset)
            try Task.checkCancellation()
            if model.fileLoaded() {
                // Повторно открытый ролик (в том числе после Discard) не анализируется заново.
                if let key, let cached = cache.timeline(for: key) {
                    Self.log.info("timeline from cache")
                    applyFresh(cached)
                } else {
                    analyze()
                }
            }
        } catch is CancellationError {
        } catch {
            model.loadingFailed(error.localizedDescription)
        }
    }

    private func preparePlayer(_ asset: AVAsset) async throws {
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError.noVideoTrack }
        let geometry = try await VideoCompositionFactory.Geometry.load(track)
        let frameRate = Double(try await track.load(.nominalFrameRate))
        try Task.checkCancellation()
        if let violation = VideoLimits.check(duration: duration, width: geometry.displaySize.width,
                                             height: geometry.displaySize.height) {
            throw VideoLimitError(violation: violation)
        }
        displaySize = geometry.displaySize
        // До конца анализа — оригинал (все инструменты нейтральные: пиксель в пиксель).
        state.timeline = .identity
        state.params = Params()
        state.mode = .result

        let item = AVPlayerItem(asset: asset)
        try await attachPreview(to: item, asset: asset, reduced: false)
        try Task.checkCancellation()
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.isMuted = isMuted
        let ref = WeakRef(self)
        statusObservation = item.observe(\.status, options: [.initial, .new], changeHandler: Self.statusHandler(ref))
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main,
                                                      using: Self.timeHandler(ref))
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                             queue: .main, using: Self.endHandler(ref))
        let control = AVPlayerControl(player: player)
        self.control = control
        transport.attach(control, duration: duration)
        self.player = player
        Self.activateAudioSession()
        if min(displaySize.width, displaySize.height) > 1080 {
            monitor = PreviewQualityMonitor(frameDuration: frameRate > 0 ? 1 / frameRate : 1.0 / 30)
            startMonitoring()
        }
    }

    /// Превью: композиция у `AVPlayerItem` или `DirectPreview`. Смена размера не пересоздаёт плеер.
    private func attachPreview(to item: AVPlayerItem, asset: AVAsset, reduced: Bool) async throws {
        let purpose = VideoCompositionFactory.Purpose.preview(maxShortSide: reduced ? 1080 : nil)
        if Self.previewThroughComposition {
            item.videoComposition = try await VideoCompositionFactory.make(asset: asset, state: state, purpose: purpose)
        } else {
            let processor = try await FrameProcessor.make(asset: asset, state: state, purpose: purpose)
            if let directPreview {
                directPreview.processor = processor
            } else {
                directPreview = DirectPreview(item: item, processor: processor)
            }
        }
    }

    // MARK: Анализ и сессия

    /// Анализ ролика с процентами; плеер уже играет оригинал. Результат — в кэш.
    private func analyze() {
        guard let asset, let key else { return }
        analysisTask?.cancel()
        analysisProgress = 0
        let cache = cache
        let progress = Self.analysisProgressHandler(WeakRef(self))
        analysisTask = Task { [weak self] in
            let started = ProcessInfo.processInfo.systemUptime
            do {
                let timeline = try await VideoAnalyzer().analyze(asset: asset, progress: progress)
                try Task.checkCancellation()
                guard let self else { return }
                let seconds = ProcessInfo.processInfo.systemUptime - started
                self.analysisSeconds = seconds
                Self.log.info("video analysis: \(seconds, format: .fixed(precision: 2)) s for \(timeline.duration, format: .fixed(precision: 2)) s, \(timeline.sceneCount) scenes")
                if ProcessInfo.processInfo.environment["AQUA_TIMING"] != nil {
                    print(String(format: "[timing] video analysis %.2f s for %.2f s of video, %d scenes", seconds, timeline.duration, timeline.sceneCount))
                }
                await Task.detached(priority: .utility) { cache.store(timeline, for: key) }.value
                self.analysisProgress = nil
                if self.model.pendingState != nil {
                    self.applyContinued(timeline)
                } else {
                    self.applyFresh(timeline)
                }
            } catch is CancellationError {
            } catch {
                self?.analysisProgress = nil
                self?.model.loadingFailed(error.localizedDescription)
            }
        }
    }

    /// Первое открытие или Start over: Magic Wand применяется сам, без перезапуска плеера.
    private func applyFresh(_ timeline: VideoTimeline) {
        self.timeline = timeline
        state.timeline = timeline
        model.magicWandFinished(analysis: .identity, params: timeline.params, timelineKey: key?.id)
        editChanged()
    }

    private func applyContinued(_ timeline: VideoTimeline) {
        self.timeline = timeline
        state.timeline = timeline
        model.continueSession()
        editChanged()
    }

    /// Continue editing: правки из сессии, таймлайн из кэша (без анализа). Кэша нет — анализ, правки сохраняются.
    func continueSession() {
        if let key, let cached = cache.timeline(for: key) {
            applyContinued(cached)
        } else {
            model.analyzeBeforeContinuing()
            analyze()
        }
    }

    /// Start over: сессия удаляется, ролик анализируется заново (кэш перезаписывается).
    func startOver() {
        guard model.startOver() else { return }
        timeline = nil
        state.timeline = .identity
        state.params = Params()
        refreshFrame()
        analyze()
    }

    // MARK: EditorController

    func editChanged() {
        if let edit = model.edit {
            state.timeline = timeline ?? .identity
            state.params = edit.params
            // Знак Free — с первого результата (превью показывает, что будет на экспорте).
            state.watermark = ProAccess.shared.watermark
        } else {
            state.params = Params()
            state.watermark = nil
        }
        refreshFrame()
    }

    var isExportReady: Bool { asset != nil && timeline != nil && model.edit != nil }

    func exportPayload() -> ExportPayload? {
        guard let asset, timeline != nil, model.edit != nil else { return nil }
        return .video(asset, state.exportCopy())
    }

    /// Статичный кадр (текущее время плеера) «до / после» с теми же правками и знаком.
    func splitThumbnail(maxSide: CGFloat) async -> UIImage? {
        guard let asset else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        let time = CMTime(seconds: transport.currentTime, preferredTimescale: 600)
        guard let (cgImage, actual) = try? await generator.image(at: time) else { return nil }
        var snapshot = state.snapshot()
        snapshot.mode = .result
        let seconds = actual.seconds
        return await Task.detached(priority: .userInitiated) {
            let source = CIImage(cgImage: cgImage)
            let result = FrameRenderer().render(source, time: seconds, snapshot: snapshot)
            return SplitThumbnail.make(original: source, result: result, maxSide: maxSide)
        }.value
    }

    var presetPreviewKey: PresetPreviewKey {
        PresetPreviewKey(isReady: model.phase == .ready, autoParams: model.edit?.autoParams ?? Params())
    }

    /// Двухсекундный отрезок, на котором стоит кадр: чаще миниатюры не перестраивать.
    var presetPreviewFrame: Int { Int(transport.currentTime / 2) }

    /// Миниатюры пресетов: кадр на текущем времени, таймлайн ролика и `Params` пресета.
    func presetPreviews(_ params: [Params], maxSide: CGFloat) async -> [UIImage?] {
        guard let asset else { return params.map { _ in nil } }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let time = CMTime(seconds: transport.currentTime, preferredTimescale: 600)
        guard let (cgImage, actual) = try? await generator.image(at: time) else { return params.map { _ in nil } }
        var snapshot = state.snapshot()
        snapshot.mode = .result
        snapshot.watermark = nil
        let seconds = actual.seconds
        guard !Task.isCancelled else { return params.map { _ in nil } }
        let source = CIImage(cgImage: cgImage)
        let base = snapshot
        return await PresetPreview.renderAll(count: params.count) { index in
            var shot = base
            shot.params = params[index]
            return PresetPreview.render(FrameRenderer().render(source, time: seconds, snapshot: shot), extent: source.extent)
        }
    }

    func compareChanged() {
        state.mode = model.displayCompare
        state.isHoldingOriginal = model.isHolding
        refreshFrame()
    }

    func sceneDidDeactivate() {
        transport.pause()
    }

    /// Уход с экрана: остановить загрузку, анализ, замер и плеер; композиция и кадры освобождаются.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        loadTask?.cancel()
        analysisTask?.cancel()
        monitorTask?.cancel()
        directPreview?.stop()
        directPreview = nil
        statusObservation = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        control = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let ref = WeakRef(self)
        Task { @MainActor in
            // Через секунду: плеер и очереди AVFoundation успевают отпустить буферы.
            try? await Task.sleep(for: .seconds(1))
            LaunchMetrics.logFootprint("video editor closed\(ref.value == nil ? "" : " (controller alive)")")
        }
    }

    // MARK: Плеер

    func toggleMute() {
        isMuted.toggle()
        player?.isMuted = isMuted
    }

    /// На паузе композиция не перерисовывает кадр при смене состояния: повторный seek на то же время
    /// с нулевым допуском. `DirectPreview` перерисовывает последний кадр. Во время игры — со следующего кадра.
    private func refreshFrame() {
        if let directPreview {
            directPreview.redraw()
            return
        }
        guard let player, !transport.isPlaying else { return }
        player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private static func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    fileprivate func playerTimeChanged(_ seconds: Double) {
        transport.timeUpdated(seconds, isPlaying: (player?.rate ?? 0) != 0)
    }

    fileprivate func playedToEnd() {
        transport.playedToEnd()
    }

    /// Элемент готов: точный переход на текущее время, чтобы на паузе сразу был кадр (у `DirectPreview`
    /// вывод кадров не отдаёт буфер, пока плеер не перешёл или не заиграл).
    fileprivate func itemReady() {
        guard !transport.isPlaying else { return }
        control?.seek(to: transport.currentTime)
    }

    fileprivate func playbackFailed(_ message: String) {
        Self.log.error("playback failed: \(message, privacy: .public)")
        model.loadingFailed(message)
    }

    // MARK: Авто-1080p

    private func startMonitoring() {
        monitorTask = Task { [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            var wasPlaying = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let playing = self.transport.isPlaying && !self.transport.isScrubbing && self.model.phase == .ready
                if !self.sampleQuality(seconds: now - last, counts: playing && wasPlaying) { return }
                last = now
                wasPlaying = playing
            }
        }
    }

    /// Кусок замера. Возвращает `false`, когда решение принято (замер больше не нужен).
    private func sampleQuality(seconds: Double, counts: Bool) -> Bool {
        let stateStats = state.takeFrameStats()
        let stats = directPreview?.takeFrameStats() ?? stateStats
        guard var monitor else { return false }
        guard counts else { return true }
        monitor.record(playedSeconds: seconds, frames: stats.count, frameSeconds: stats.buildSeconds)
        self.monitor = monitor
        guard monitor.decision != .undecided else { return true }
        let message = String(format: "preview quality: %.0f%% dropped, p90 frame %.1f ms (frame %.1f ms) → %@",
                             monitor.dropRatio * 100, monitor.p90FrameSeconds * 1000, monitor.frameDuration * 1000,
                             monitor.decision == .reduce ? "1080p" : "full size")
        Self.log.info("\(message, privacy: .public)")
        if ProcessInfo.processInfo.environment["AQUA_TIMING"] != nil { print("[timing] \(message)") }
        if monitor.decision == .reduce { reducePreview() }
        return false
    }

    /// Превью до конца сессии — 1080p по короткой стороне (экспорт не меняется).
    private func reducePreview() {
        guard let asset, let item = player?.currentItem else { return }
        isReducedPreview = true
        Task {
            try? await attachPreview(to: item, asset: asset, reduced: true)
            refreshFrame()
        }
    }

    // MARK: Колбэки вне @MainActor

    /// Обработчики PhotoKit, AVFoundation и KVO вызываются на чужих очередях (или на главной, но без
    /// изоляции): замыкания создаются здесь, вне `@MainActor`, и на главный поток переходят явно.
    private nonisolated static func loadingProgressHandler(_ ref: WeakRef<VideoEditorController>) -> @Sendable (Double) -> Void {
        { value in Task { @MainActor in ref.value?.loadingProgress = value } }
    }

    private nonisolated static func analysisProgressHandler(_ ref: WeakRef<VideoEditorController>) -> @Sendable (Double) -> Void {
        { value in
            Task { @MainActor in
                guard let controller = ref.value, controller.analysisProgress != nil else { return }
                controller.analysisProgress = value
            }
        }
    }

    private nonisolated static func timeHandler(_ ref: WeakRef<VideoEditorController>) -> @Sendable (CMTime) -> Void {
        { time in
            // Очередь — главная (`queue: .main`).
            MainActor.assumeIsolated { ref.value?.playerTimeChanged(time.seconds) }
        }
    }

    private nonisolated static func endHandler(_ ref: WeakRef<VideoEditorController>) -> @Sendable (Notification) -> Void {
        { _ in Task { @MainActor in ref.value?.playedToEnd() } }
    }

    private nonisolated static func statusHandler(
        _ ref: WeakRef<VideoEditorController>
    ) -> @Sendable (AVPlayerItem, NSKeyValueObservedChange<AVPlayerItem.Status>) -> Void {
        { item, _ in
            switch item.status {
            case .readyToPlay:
                Task { @MainActor in ref.value?.itemReady() }
            case .failed:
                let message = item.error?.localizedDescription ?? "Playback failed"
                Task { @MainActor in ref.value?.playbackFailed(message) }
            default:
                break
            }
        }
    }
}

/// Команды панели видео → `AVPlayer`. Переход — точный (нулевой допуск).
@MainActor
final class AVPlayerControl: PlayerControl {
    private let player: AVPlayer

    init(player: AVPlayer) {
        self.player = player
    }

    func play() { player.play() }
    func pause() { player.pause() }
    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

/// Слабая ссылка, которую можно передать в `@Sendable`-замыкание.
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}
