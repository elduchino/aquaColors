import AquaEngine
import AquaVideo
import Foundation
import Testing
@testable import DiveColorCorrector

/// Плеер-заглушка: запоминает команды панели видео.
@MainActor
final class FakePlayer: PlayerControl {
    var log: [String] = []
    func play() { log.append("play") }
    func pause() { log.append("pause") }
    func seek(to seconds: Double) { log.append("seek \(seconds)") }
}

@MainActor
struct VideoTransportTests {
    static func transport(duration: Double = 13.4) -> (VideoTransport, FakePlayer) {
        let transport = VideoTransport()
        let player = FakePlayer()
        transport.attach(player, duration: duration)
        return (transport, player)
    }

    @Test func timeFormat() {
        #expect(VideoTransport.format(0) == "0:00")
        #expect(VideoTransport.format(5.9) == "0:05")
        #expect(VideoTransport.format(13.4) == "0:13")
        #expect(VideoTransport.format(754) == "12:34")
        #expect(VideoTransport.format(3723) == "1:02:03")
        #expect(VideoTransport.format(.nan) == "0:00")
        #expect(VideoTransport.format(-3) == "0:00")
    }

    @Test func trailingTimeTogglesDurationAndRemaining() {
        let (transport, player) = Self.transport()
        _ = player
        #expect(transport.trailingText == "0:13")
        transport.toggleTimeFormat()
        #expect(transport.showsRemaining)
        #expect(transport.trailingText == "-0:13")
        transport.timeUpdated(5.2, isPlaying: false)
        #expect(transport.elapsedText == "0:05")
        #expect(transport.trailingText == "-0:08")
        transport.toggleTimeFormat()
        #expect(transport.trailingText == "0:13")
    }

    @Test func accessibilityValueAndStep() {
        let (transport, player) = Self.transport()
        transport.timeUpdated(5, isPlaying: false)
        #expect(transport.accessibilityValue == "0:05 of 0:13")
        transport.step(by: VideoTransport.accessibilityStep)
        #expect(transport.currentTime == 10)
        transport.step(by: VideoTransport.accessibilityStep)
        #expect(transport.currentTime == 13.4)
        transport.step(by: -20)
        #expect(transport.currentTime == 0)
        #expect(!transport.isPlaying)
        #expect(!player.log.contains("play"))
    }

    @Test func endOfVideoReturnsToStartAndPauses() {
        let (transport, player) = Self.transport()
        transport.play()
        #expect(transport.isPlaying)
        transport.timeUpdated(13.3, isPlaying: true)
        transport.playedToEnd()
        #expect(!transport.isPlaying)
        #expect(transport.currentTime == 0)
        #expect(player.log.suffix(2) == ["pause", "seek 0.0"])
        // Без автоповтора: следующий Play — с начала.
        transport.play()
        #expect(player.log.last == "play")
    }

    @Test func playAtEndStartsFromBeginning() {
        let (transport, player) = Self.transport(duration: 4)
        transport.timeUpdated(4, isPlaying: false)
        transport.play()
        #expect(player.log == ["seek 0.0", "play"])
        #expect(transport.currentTime == 0)
    }

    @Test func scrubRestoresPlayingState() {
        let (transport, player) = Self.transport()
        transport.play()
        transport.beginScrub()
        #expect(!transport.isPlaying)
        #expect(player.log.last == "pause")
        transport.scrub(to: 6)
        // Время плеера во время перемотки не двигает ползунок.
        transport.timeUpdated(2, isPlaying: false)
        #expect(transport.currentTime == 6)
        transport.endScrub()
        #expect(transport.isPlaying)
        #expect(player.log.last == "play")
    }

    @Test func scrubKeepsPausedState() {
        let (transport, player) = Self.transport()
        transport.beginScrub()
        transport.scrub(to: 3)
        transport.scrub(to: 99)
        #expect(transport.currentTime == 13.4)
        transport.endScrub()
        #expect(!transport.isPlaying)
        #expect(player.log == ["seek 3.0", "seek 13.4"])
    }

    @Test func pauseForBackground() {
        let (transport, player) = Self.transport()
        transport.play()
        transport.pause()
        #expect(!transport.isPlaying)
        #expect(player.log == ["play", "pause"])
        transport.pause() // повторная пауза ничего не шлёт
        #expect(player.log.count == 2)
    }
}

struct PreviewQualityMonitorTests {
    /// Воспроизведение кусками по 0.25 с: `fps` показанных кадров в секунду, время кадра `frameMs`.
    static func run(_ monitor: inout PreviewQualityMonitor, seconds: Double, fps: Double, frameMs: Double) {
        var t = 0.0
        while t < seconds - 1e-9 {
            let frames = Int((fps * 0.25).rounded())
            monitor.record(playedSeconds: 0.25, frames: frames, frameSeconds: Array(repeating: frameMs / 1000, count: frames))
            t += 0.25
        }
    }

    @Test func smoothPlaybackKeepsFullSize() {
        var monitor = PreviewQualityMonitor(frameDuration: 1 / 30)
        Self.run(&monitor, seconds: 1.5, fps: 30, frameMs: 12)
        #expect(monitor.decision == .undecided) // 0.5 с прогрева + 1 с замера < 2 с
        Self.run(&monitor, seconds: 1.5, fps: 30, frameMs: 12)
        #expect(monitor.decision == .keepFull)
        #expect(monitor.dropRatio < 0.01)
    }

    @Test func droppedFramesReduceTo1080() {
        var monitor = PreviewQualityMonitor(frameDuration: 1 / 30)
        Self.run(&monitor, seconds: 3, fps: 24, frameMs: 20) // 20 % пропущено
        #expect(monitor.decision == .reduce)
        #expect(abs(monitor.dropRatio - 0.2) < 0.01)
    }

    @Test func tenPercentDropIsStillFine() {
        var monitor = PreviewQualityMonitor(frameDuration: 1 / 30)
        Self.run(&monitor, seconds: 3, fps: 28, frameMs: 20) // ≈ 7 % пропущено
        #expect(monitor.decision == .keepFull)
    }

    @Test func slowFramesReduceEvenWithoutDrops() {
        var monitor = PreviewQualityMonitor(frameDuration: 1 / 30)
        Self.run(&monitor, seconds: 3, fps: 30, frameMs: 40) // p90 40 мс > 33 мс
        #expect(monitor.decision == .reduce)
        #expect(monitor.p90FrameSeconds > monitor.frameDuration)
    }

    @Test func warmupIsIgnoredAndDecisionIsFinal() {
        var monitor = PreviewQualityMonitor(frameDuration: 1 / 30)
        // Первые 0.5 с — почти без кадров (строятся LUT): не считаются.
        monitor.record(playedSeconds: 0.25, frames: 0, frameSeconds: [])
        monitor.record(playedSeconds: 0.25, frames: 1, frameSeconds: [0.3])
        Self.run(&monitor, seconds: 2, fps: 30, frameMs: 10)
        #expect(monitor.decision == .keepFull)
        // После решения замер не меняется.
        Self.run(&monitor, seconds: 3, fps: 5, frameMs: 200)
        #expect(monitor.decision == .keepFull)
    }
}

@MainActor
struct VideoEditorModelTests {
    static func timeline(cc: Double = 0.9) -> VideoTimeline {
        var params = Params()
        params[.colorCorrection] = cc
        params[.blackPoint] = 0.1
        params[.sharpness] = 0.35
        var a = Analysis.identity
        a.gains = SIMD3(2.2, 1.1, 0.9)
        var b = a
        b.gains = SIMD3(1.8, 1.0, 0.95)
        return VideoTimeline(keyframes: [.init(time: 0, scene: 0, analysis: a, raw: a), .init(time: 2, scene: 0, analysis: b, raw: b)],
                             sceneCuts: [], params: params, duration: 4)
    }

    static func cache() -> TimelineCache {
        TimelineCache(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("timelines-\(UUID().uuidString)", isDirectory: true))
    }

    /// Открытие видео как в `VideoEditorController`: кэш → сразу Magic Wand, иначе «анализ» (счётчик).
    static func open(_ model: EditorModel, cache: TimelineCache, key: TimelineCache.Key, analyses: inout Int) {
        guard model.fileLoaded() else { return }
        let timeline: VideoTimeline
        if let cached = cache.timeline(for: key) {
            timeline = cached
        } else {
            analyses += 1
            timeline = Self.timeline()
            cache.store(timeline, for: key)
        }
        model.magicWandFinished(analysis: .identity, params: timeline.params, timelineKey: key.id)
    }

    @Test func magicWandToggleResetAndRevertWithTimeline() {
        let model = EditorModel(assetID: "video-1", store: InMemorySessionStore())
        #expect(model.fileLoaded())
        let timeline = Self.timeline()
        model.magicWandFinished(analysis: .identity, params: timeline.params, timelineKey: "k")
        #expect(model.isMagicWandOn)
        #expect(model.value(.colorCorrection) == 0.9)
        #expect(model.edit?.timelineKey == "k")
        // D9: сброс к значению Magic Wand ролика.
        model.selected = .tool(.sharpness)
        model.setValue(0.8, for: .sharpness)
        model.resetValue(.sharpness)
        #expect(model.value(.sharpness) == 0.35)
        // D10: выкл — оригинал (CC = 0 — таймлайн не применяется), вкл — снова значения ролика.
        model.tapMagicWand() // выбрать
        model.tapMagicWand() // выключить
        #expect(!model.isMagicWandOn)
        #expect(model.params == Params())
        model.tapMagicWand()
        #expect(model.value(.colorCorrection) == 0.9)
        // При ручной правке — «Reset to auto?».
        model.setValue(1.4, for: .saturation)
        model.tapMagicWand()
        #expect(model.prompt == .resetToAuto)
        model.confirmResetToAuto()
        #expect(model.value(.saturation) == 1)
        // D11: Revert при двух правках — подтверждение; таймлайн-ссылка остаётся.
        model.setValue(0.2, for: .vignette)
        model.revertTapped()
        #expect(model.prompt == .revert)
        model.revert()
        #expect(model.params == Params())
        #expect(model.edit?.timelineKey == "k")
    }

    @Test func sessionContinueUsesCacheAndStartOverAnalyzes() {
        let store = InMemorySessionStore()
        let cache = Self.cache()
        let key = TimelineCache.Key(assetID: "video-1", modified: Date(timeIntervalSince1970: 1_000))
        var analyses = 0

        let first = EditorModel(assetID: "video-1", store: store)
        Self.open(first, cache: cache, key: key, analyses: &analyses)
        #expect(analyses == 1)
        first.setValue(1.3, for: .contrast)
        first.leaveTapped()
        first.saveAndLeave()
        #expect(store.session(for: "video-1")?.state.timelineKey == key.id)

        // Снова открыть → Continue: без анализа, правки и таймлайн из кэша.
        let second = EditorModel(assetID: "video-1", store: store)
        #expect(!second.fileLoaded())
        #expect(second.prompt == .resume)
        #expect(cache.timeline(for: key) == Self.timeline())
        second.continueSession()
        #expect(analyses == 1)
        #expect(second.value(.contrast) == first.value(.contrast))
        #expect(!second.hasUnsavedChanges)

        // Discard: сессия удалена, кэш анализа остаётся — следующее открытие без анализа.
        second.setValue(0.1, for: .vignette)
        second.leaveTapped()
        second.discardAndLeave()
        #expect(store.session(for: "video-1") == nil)
        let third = EditorModel(assetID: "video-1", store: store)
        Self.open(third, cache: cache, key: key, analyses: &analyses)
        #expect(analyses == 1)
        #expect(third.phase == .ready)

        // Start over — анализ заново (кэш не читается).
        third.setValue(0.3, for: .vignette)
        third.autosave()
        let fourth = EditorModel(assetID: "video-1", store: store)
        #expect(!fourth.fileLoaded())
        #expect(fourth.startOver())
        #expect(fourth.phase == .analyzing)
        #expect(store.session(for: "video-1") == nil)
    }

    @Test func continueWithoutCacheAnalyzesAndKeepsEdits() {
        let store = InMemorySessionStore()
        let model = EditorModel(assetID: "v", store: store)
        #expect(model.fileLoaded())
        model.magicWandFinished(analysis: .identity, params: Self.timeline().params, timelineKey: "old")
        model.setValue(-0.5, for: .highlights)
        model.autosave()

        let reopened = EditorModel(assetID: "v", store: store)
        #expect(!reopened.fileLoaded())
        #expect(reopened.pendingState?.params[.highlights] == -0.5)
        reopened.analyzeBeforeContinuing()
        #expect(reopened.phase == .analyzing)
        #expect(reopened.edit == nil)
        // Выход во время анализа — без вопроса, сессия на месте.
        reopened.leaveTapped()
        #expect(reopened.isClosed)
        #expect(store.session(for: "v") != nil)

        let again = EditorModel(assetID: "v", store: store)
        #expect(!again.fileLoaded())
        again.analyzeBeforeContinuing()
        again.continueSession()
        #expect(again.phase == .ready)
        #expect(again.value(.highlights) == -0.5)
    }

    @Test func photoSessionsWithoutTimelineKeyStillDecode() throws {
        // Сессии фото этапа 3 (без поля timelineKey) читаются как раньше.
        var state = EditState(analysis: .identity, autoParams: Params())
        state.params[.hue] = 12
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        json.removeValue(forKey: "timelineKey")
        let decoded = try JSONDecoder().decode(EditState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded == state)
        #expect(decoded.timelineKey == nil)
    }
}

struct TimelineCacheTests {
    static func timeline(_ cc: Double, keyframes: Int = 1) -> VideoTimeline {
        var params = Params()
        params[.colorCorrection] = cc
        let frames = (0..<keyframes).map { VideoTimeline.Keyframe(time: Double($0) / 3, scene: 0, analysis: .identity, raw: .identity) }
        return VideoTimeline(keyframes: frames, sceneCuts: [], params: params, duration: Double(keyframes) / 3)
    }

    static func cache(maxCount: Int = 50, maxBytes: Int = 200 * 1024 * 1024) -> TimelineCache {
        TimelineCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent("timelines-\(UUID().uuidString)", isDirectory: true),
                      maxCount: maxCount, maxBytes: maxBytes)
    }

    @Test func storeAndLoadByKey() {
        let cache = Self.cache()
        let key = TimelineCache.Key(assetID: "ABC/L0/001", modified: Date(timeIntervalSince1970: 1_700_000_000.123))
        #expect(cache.timeline(for: key) == nil)
        cache.store(Self.timeline(0.7), for: key)
        #expect(cache.timeline(for: key) == Self.timeline(0.7))
        #expect(cache.timeline(for: .init(assetID: "other", modified: key.modified)) == nil)
        // Ключ сессии стабилен и различает даты изменения.
        #expect(key.id == TimelineCache.Key(assetID: "ABC/L0/001", modified: key.modified).id)
        #expect(key.id != TimelineCache.Key(assetID: "ABC/L0/001", modified: nil).id)
        // Start over перезаписывает.
        cache.store(Self.timeline(0.5), for: key)
        #expect(cache.timeline(for: key)?.params[.colorCorrection] == 0.5)
        #expect(cache.usage.count == 1)
    }

    @Test func modificationDateInvalidates() {
        let cache = Self.cache()
        let old = TimelineCache.Key(assetID: "A", modified: Date(timeIntervalSince1970: 100))
        cache.store(Self.timeline(0.7), for: old)
        // Ролик изменён в «Фото» — промах, старый файл удалён.
        #expect(cache.timeline(for: .init(assetID: "A", modified: Date(timeIntervalSince1970: 200))) == nil)
        #expect(cache.usage.count == 0)
        #expect(cache.timeline(for: old) == nil)
        // Без даты — тоже ключ.
        let undated = TimelineCache.Key(assetID: "B", modified: nil)
        cache.store(Self.timeline(0.6), for: undated)
        #expect(cache.timeline(for: undated) != nil)
        #expect(cache.timeline(for: .init(assetID: "B", modified: Date())) == nil)
    }

    @Test func countLimitEvictsLeastRecentlyUsed() throws {
        let cache = Self.cache(maxCount: 3)
        let keys = (0..<4).map { TimelineCache.Key(assetID: "asset-\($0)", modified: nil) }
        for (i, key) in keys.prefix(3).enumerated() {
            cache.store(Self.timeline(Double(i) / 10), for: key)
            Thread.sleep(forTimeInterval: 0.02)
        }
        // Первый использован последним — вытесняется второй.
        #expect(cache.timeline(for: keys[0]) != nil)
        Thread.sleep(forTimeInterval: 0.02)
        cache.store(Self.timeline(0.9), for: keys[3])
        #expect(cache.usage.count == 3)
        #expect(cache.timeline(for: keys[1]) == nil)
        #expect(cache.timeline(for: keys[0]) != nil)
        #expect(cache.timeline(for: keys[2]) != nil)
        #expect(cache.timeline(for: keys[3]) != nil)
    }

    @Test func sizeLimitEvictsOldest() throws {
        let big = Self.timeline(0.5, keyframes: 60)
        let size = try JSONEncoder().encode(big).count
        let cache = Self.cache(maxBytes: size * 5 / 2) // помещается 2 файла
        for i in 0..<4 {
            cache.store(big, for: .init(assetID: "big-\(i)", modified: nil))
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(cache.usage.count == 2)
        #expect(cache.usage.bytes <= cache.maxBytes)
        #expect(cache.timeline(for: .init(assetID: "big-3", modified: nil)) != nil)
        #expect(cache.timeline(for: .init(assetID: "big-0", modified: nil)) == nil)
    }
}
