import AquaEngine
import Foundation
import Photos
import Testing
import UIKit
@testable import DiveColorCorrector

/// Этап 6: гейт с продолжением, первый запуск, настройки S16, Edit Existing, лимиты видео, письмо в поддержку.
@MainActor
struct Stage6Tests {
    static func defaults(_ name: String) throws -> UserDefaults {
        let suite = "Stage6Tests.\(name)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: ProAccess: гейт с продолжением (поток C)

    @Test func allowedActionRunsImmediately() {
        let pro = ProAccess(isPro: true)
        var runs = 0
        #expect(pro.gate(.exportVideo) { runs += 1 } == nil)
        #expect(runs == 1)
    }

    @Test func pendingActionRunsOnceAfterPurchase() {
        let pro = ProAccess(isPro: nil, settings: nil)
        guard !pro.isPro else { return } // Debug-переключатель AQUA_PRO в окружении теста
        var runs = 0
        let request = try! #require(pro.gate(.exportVideo) { runs += 1 })
        #expect(request.reason == .videoExport)
        #expect(runs == 0)
        #expect(pro.hasPendingAction(request))
        pro.isEntitled = true // покупка
        pro.paywallClosed(request)
        pro.paywallClosed(request) // повторное закрытие — без повтора действия
        #expect(runs == 1)
        #expect(!pro.hasPendingAction(request))
    }

    @Test func pendingActionIsDroppedWhenPaywallClosedWithoutPurchase() {
        let pro = ProAccess(isPro: false)
        var runs = 0
        let request = try! #require(pro.gate(.batch(photos: 2, videos: 1)) { runs += 1 })
        #expect(request.reason == .batchVideo)
        pro.paywallClosed(request)
        #expect(runs == 0)
        #expect(!pro.hasPendingAction(request))
    }

    @Test func menuAndWatermarkActionsAlwaysAskFree() {
        let free = ProAccess(isPro: false), pro = ProAccess(isPro: true)
        #expect(free.check(.getPro) == .paywall(.menu))
        #expect(free.check(.removeWatermark) == .paywall(.watermark))
        #expect(pro.check(.getPro) == .allowed)
        #expect(pro.check(.removeWatermark) == .allowed)
    }

    @Test func proWatermarkFollowsSetting() throws {
        let settings = AppSettings(defaults: try Self.defaults("watermark"))
        let pro = ProAccess(isPro: true, settings: settings)
        #expect(pro.watermark == nil)
        settings.proWatermark = .appName
        #expect(pro.watermark != nil)
        // Free — знак всегда, настройка не влияет.
        settings.proWatermark = .off
        #expect(ProAccess(isPro: false, settings: settings).watermark != nil)
    }

    // MARK: LaunchFlow

    @Test func firstLaunchSequenceAndFlagsPersist() throws {
        let defaults = try Self.defaults("launch")
        let flow = LaunchFlow(defaults: defaults, skip: false, reset: false)
        #expect(flow.step(accessShowsIntro: true, isPro: false) == .onboarding)
        flow.finishOnboarding()
        #expect(flow.step(accessShowsIntro: true, isPro: false) == .access)
        #expect(flow.step(accessShowsIntro: false, isPro: false) == .softPaywall)
        flow.closeSoftPaywall()
        #expect(flow.step(accessShowsIntro: false, isPro: false) == .main)

        // Следующий запуск: ни онбординга, ни S04.
        let next = LaunchFlow(defaults: defaults, skip: false, reset: false)
        #expect(next.step(accessShowsIntro: false, isPro: false) == .main)
    }

    @Test func softPaywallIsSkippedForPro() throws {
        let flow = LaunchFlow(defaults: try Self.defaults("launchPro"), skip: false, reset: false)
        flow.finishOnboarding()
        #expect(flow.step(accessShowsIntro: false, isPro: true) == .main)
    }

    @Test func replayShowsOnlyOnboarding() throws {
        let flow = LaunchFlow(defaults: try Self.defaults("replay"), skip: true, reset: false)
        #expect(flow.step(accessShowsIntro: false, isPro: false) == .main)
        flow.replayOnboarding()
        #expect(flow.step(accessShowsIntro: false, isPro: false) == .onboarding)
        flow.finishOnboarding()
        #expect(flow.step(accessShowsIntro: false, isPro: false) == .main)
    }

    @Test func resetClearsFlags() throws {
        let defaults = try Self.defaults("reset")
        LaunchFlow(defaults: defaults, skip: false, reset: false).finishOnboarding()
        #expect(defaults.bool(forKey: LaunchFlow.Key.onboardingCompleted))
        let flow = LaunchFlow(defaults: defaults, skip: false, reset: true)
        #expect(flow.step(accessShowsIntro: false, isPro: false) == .onboarding)
    }

    // MARK: AppSettings (S16)

    @Test func settingsDefaultsMatchPlan() throws {
        let settings = AppSettings(defaults: try Self.defaults("settingsDefaults"))
        #expect(settings.appearance == .system)
        #expect(settings.rawPreference == .jpeg)
        #expect(settings.photoSaveMode == .saveNew)
        #expect(settings.photoFormat == .jpeg)
        #expect(settings.photoQuality == PhotoExportSettings.defaultQuality)
        #expect(settings.videoResolution == .original)
        #expect(settings.videoQuality == .high)
        #expect(settings.proWatermark == .off)
    }

    @Test func settingsPersistAndClamp() throws {
        let defaults = try Self.defaults("settingsPersist")
        let settings = AppSettings(defaults: defaults)
        settings.appearance = .dark
        settings.rawPreference = .raw
        settings.photoSaveMode = .editExisting
        settings.videoResolution = .p720
        settings.videoQuality = .medium
        settings.photoQuality = 5
        #expect(settings.photoQuality == PhotoExportSettings.qualityRange.upperBound)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.appearance == .dark)
        #expect(reloaded.rawPreference == .raw)
        #expect(reloaded.photoSaveMode == .editExisting)
        #expect(reloaded.videoResolution == .p720)
        #expect(reloaded.videoQuality == .medium)
        #expect(VideoQuality.medium.bitrateFactor == 0.6)
        #expect(VideoQuality.high.bitrateFactor == 1)
    }

    @Test func exportOptionsStartFromSettings() throws {
        let settings = AppSettings(defaults: try Self.defaults("exportDefaults"))
        settings.photoFormat = .png
        settings.videoQuality = .medium
        settings.videoResolution = .p1080
        settings.photoSaveMode = .editExisting
        func coordinator(_ media: EditorMedia, _ assetID: String) -> ExportCoordinator {
            ExportCoordinator(media: media, assetID: assetID, pro: ProAccess(isPro: true), settings: settings,
                              payload: { nil }, thumbnail: { nil }, onSaved: {}, onEditAnother: {})
        }
        let photo = coordinator(.photo, "asset")
        #expect(photo.photoSettings.format == .png)
        #expect(photo.offersEditExisting)
        #expect(photo.destination == .editExisting)
        // Пример и видео — только новая копия (D19).
        #expect(!coordinator(.photo, ExampleMedia.photo.rawValue).offersEditExisting)
        let video = coordinator(.video, "asset")
        #expect(!video.offersEditExisting)
        #expect(video.videoQuality == .medium)
        #expect(video.resolution == .p1080)
    }

    @Test func rawPairPreferenceChoosesRepresentation() {
        let pair: [(type: PHAssetResourceType, uti: String)] = [
            (.photo, "public.jpeg"), (.alternatePhoto, "com.adobe.raw-image"),
        ]
        #expect(PhotoRepresentation.choose(resources: pair, preference: .jpeg) == .primary(isRAW: false))
        #expect(PhotoRepresentation.choose(resources: pair, preference: .raw) == .alternateRAW)
    }

    // MARK: Edit Existing (D19)

    @Test func adjustmentDataRoundTrip() throws {
        var params = Params()
        params[.colorCorrection] = 0.8
        params[.saturation] = 1.2
        let data = try EditAdjustment.make(params: params)
        #expect(data.formatIdentifier == EditAdjustment.formatIdentifier)
        #expect(EditAdjustment.params(from: data) == params)
        let foreign = PHAdjustmentData(formatIdentifier: "com.example", formatVersion: "1", data: data.data)
        #expect(EditAdjustment.params(from: foreign) == nil)
        #expect(!EditAdjustment.canHandle(data))
    }

    // MARK: Лимиты видео

    @Test func videoLimits() {
        #expect(VideoLimits.check(duration: 600, width: 3840, height: 2160) == nil)
        #expect(VideoLimits.check(duration: 13, width: 2160, height: 3840) == nil) // портрет 4K
        #expect(VideoLimits.check(duration: 4096, width: 1920, height: 1080) == .tooLong)
        #expect(VideoLimits.check(duration: 601, width: 1920, height: 1080) == .tooLong)
        #expect(VideoLimits.check(duration: 10, width: 5312, height: 2988) == .tooLarge)
        #expect(VideoLimitError(violation: .tooLong).errorDescription?.isEmpty == false)
        #expect(ExportFailure.from(VideoLimitError(violation: .tooLarge)) == .videoLimit)
    }

    // MARK: Примеры и поддержка

    @Test func examplesAreBundledAndRecognized() throws {
        for example in [ExampleMedia.photo, .video] {
            #expect(ExampleMedia.isExample(example.rawValue))
            let url = try #require(example.url)
            let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
            #expect(size < 10_000_000)
        }
        #expect(!ExampleMedia.isExample("ABC/L0/001"))
    }

    @Test func supportMailHasNoPersonalData() throws {
        let body = SupportMail.body
        #expect(body.contains(AppInfo.versionText))
        #expect(body.contains(AppInfo.deviceModel))
        let url = try #require(SupportMail.mailtoURL())
        #expect(url.scheme == "mailto")
        #expect(url.absoluteString.contains(AppInfo.supportEmail))
    }
}

/// Кэш картинок примера (paywall, онбординг).
struct ExampleArtCacheTests {
    private static func image(_ color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }
    }

    @Test func writesReadsAndReplacesOnKeyChange() throws {
        let root = URL.temporaryDirectory.appending(path: "ExampleArtTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let art = ExampleArtCache.Art(split: Self.image(.red), original: Self.image(.green), result: Self.image(.blue),
                                      videoSplit: Self.image(.white), thumbs: [Self.image(.black), Self.image(.gray)])
        let first = ExampleArtCache(root: root, key: ExampleArtCache.key(version: "1.0", build: "1", maxSide: 1000))
        #expect(first.load(thumbCount: 2) == nil)

        first.save(art)
        let loaded = try #require(first.load(thumbCount: 2))
        #expect(loaded.original.size == CGSize(width: 8, height: 6))
        #expect(loaded.thumbs.count == 2)
        // Неполный набор — промах.
        #expect(first.load(thumbCount: 3) == nil)

        let next = ExampleArtCache(root: root, key: ExampleArtCache.key(version: "1.0", build: "2", maxSide: 1000))
        #expect(next.key != first.key)
        #expect(next.load(thumbCount: 2) == nil)
        next.save(art)
        #expect(next.load(thumbCount: 2) != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)) == [next.key])
    }
}
