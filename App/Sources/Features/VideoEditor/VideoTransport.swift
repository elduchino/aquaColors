import Foundation
import Observation

/// Плеер с точки зрения панели видео: только команды. В приложении — `AVPlayer`, в тестах — запись вызовов.
@MainActor
protocol PlayerControl: AnyObject {
    func play()
    func pause()
    /// Точный переход (нулевой допуск): кадр на паузе должен совпасть с положением ползунка.
    func seek(to seconds: Double)
}

/// Панель видео S09 без UIKit и AVFoundation (ТЗ, разд. 7): Play / Pause, время, перемотка, конец ролика.
/// - Перемотка: на время перетаскивания пауза, после отпускания — прежнее состояние Play / Pause.
/// - Конец ролика: возврат в начало и пауза (без автоповтора).
/// - Справа длительность «0:13» или остаток «-0:13», формат переключается тапом по времени.
@MainActor
@Observable
final class VideoTransport {
    private(set) var isPlaying = false
    private(set) var currentTime = 0.0
    private(set) var duration = 0.0
    private(set) var isScrubbing = false
    /// Справа остаток («-0:13»), а не длительность. Запоминается на сессию редактора.
    var showsRemaining = false

    /// Шаг перемотки для VoiceOver (adjustable), с.
    static let accessibilityStep = 5.0

    @ObservationIgnored weak var player: PlayerControl?
    @ObservationIgnored private var wasPlayingBeforeScrub = false

    init() {}

    func attach(_ player: PlayerControl, duration: Double) {
        self.player = player
        self.duration = max(duration, 0)
        currentTime = 0
        isPlaying = false
    }

    // MARK: Команды

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player, !isPlaying else { return }
        // С конца (или почти с конца) — сначала в начало.
        if duration > 0, currentTime >= duration - 0.05 {
            currentTime = 0
            player.seek(to: 0)
        }
        isPlaying = true
        player.play()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        player?.pause()
    }

    /// Палец лёг на таймлайн: пауза до отпускания.
    func beginScrub() {
        guard !isScrubbing else { return }
        isScrubbing = true
        wasPlayingBeforeScrub = isPlaying
        if isPlaying {
            isPlaying = false
            player?.pause()
        }
    }

    func scrub(to seconds: Double) {
        let time = clamped(seconds)
        currentTime = time
        player?.seek(to: time)
    }

    /// Палец отпущен: прежнее состояние Play / Pause.
    func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        if wasPlayingBeforeScrub, currentTime < duration - 0.05 {
            isPlaying = true
            player?.play()
        }
        wasPlayingBeforeScrub = false
    }

    /// VoiceOver: перемотка на ±5 с (на паузе остаётся пауза).
    func step(by delta: Double) {
        beginScrub()
        scrub(to: currentTime + delta)
        endScrub()
    }

    func toggleTimeFormat() {
        showsRemaining.toggle()
    }

    // MARK: События плеера

    /// Время плеера (периодический наблюдатель). Во время перемотки положение задаёт палец.
    func timeUpdated(_ seconds: Double, isPlaying playing: Bool) {
        guard !isScrubbing else { return }
        if seconds.isFinite { currentTime = clamped(seconds) }
        isPlaying = playing
    }

    /// Ролик доиграл: в начало и пауза.
    func playedToEnd() {
        isPlaying = false
        player?.pause()
        currentTime = 0
        player?.seek(to: 0)
    }

    // MARK: Текст

    var elapsedText: String { Self.format(currentTime) }

    /// «0:13» или «-0:13».
    var trailingText: String {
        guard showsRemaining else { return Self.format(duration) }
        let remaining = max(Self.wholeSeconds(duration) - Self.wholeSeconds(currentTime), 0)
        return "-" + Self.format(Double(remaining))
    }

    /// VoiceOver: «0:05 of 0:13».
    var accessibilityValue: String {
        String(localized: "video.timeline.value \(elapsedText) \(Self.format(duration))")
    }

    /// «0:05», «12:34», «1:02:03». Округление вниз до секунды (ролик 13.4 с — «0:13»).
    static func format(_ seconds: Double) -> String {
        let total = wholeSeconds(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private static func wholeSeconds(_ seconds: Double) -> Int {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(seconds.rounded(.down))
    }

    private func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(max(seconds, 0), duration)
    }
}
