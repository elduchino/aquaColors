@preconcurrency import AVFoundation
import AquaVideo
import CoreImage
import SwiftUI
import UIKit

/// Превью без `AVVideoComposition`: кадры плеера берутся из `AVPlayerItemVideoOutput` и проходят
/// через тот же `FrameProcessor`, что и обработчик композиции (одинаковый результат).
/// Нужно для симулятора iOS 27: там `AVPlayer` не запускает ни одну композицию с собственным
/// компоновщиком (в том числе CI-обработчик) — элемент падает с ошибкой −12784, а на macOS тот же код работает.
/// На устройстве превью идёт через композицию (`VideoCompositionFactory`).
/// Рендер — общим `VideoCompositionFactory.context` (новый контекст заново компилирует ядра).
@MainActor
final class DirectPreview {
    let layer = CALayer()
    var processor: FrameProcessor {
        didSet { redraw() }
    }

    private let output: AVPlayerItemVideoOutput
    private var link: CADisplayLink?
    private var lastFrame: Frame?
    private var isRendering = false
    private var needsRedraw = false
    /// Показанные кадры декодера и время рендера каждого с прошлого `takeFrameStats()` (авто-1080p).
    private var renderedFrames = 0
    private var renderSeconds: [Double] = []
    private let renderQueue = DispatchQueue(label: "DirectPreview.render", qos: .userInteractive)

    /// Декодированный кадр и его время (буфер только читается).
    private struct Frame: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let time: Double
    }

    private struct Rendered: @unchecked Sendable {
        let image: CGImage?
    }

    init(item: AVPlayerItem, processor: FrameProcessor) {
        self.processor = processor
        // HDR (10 бит): родной формат декодера, CIImage сам переводит HLG/PQ в линейный свет с запасом яркости.
        let format = processor.isHDR ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: format])
        item.add(output)
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        let link = CADisplayLink(target: LinkTarget(self), selector: #selector(LinkTarget.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// Перерисовать последний кадр с новым состоянием (пауза: ползунок, режим, удержание).
    func redraw() {
        needsRedraw = true
        tick()
    }

    fileprivate func tick() {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        var displayTime = CMTime.invalid
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &displayTime) {
            lastFrame = Frame(buffer: buffer, time: displayTime.isValid ? displayTime.seconds : time.seconds)
            needsRedraw = true
        }
        guard needsRedraw, !isRendering, let frame = lastFrame else { return }
        needsRedraw = false
        isRendering = true
        renderQueue.async(execute: Self.renderJob(frame: frame, processor: processor, preview: WeakPreview(self)))
    }

    /// Задача очереди рендера создаётся вне `@MainActor` (иначе замыкание наследует изоляцию главного потока).
    private nonisolated static func renderJob(frame: Frame, processor: FrameProcessor, preview: WeakPreview) -> @Sendable () -> Void {
        {
            let started = ProcessInfo.processInfo.systemUptime
            let rendered: Rendered = autoreleasepool {
                let image = processor.process(CIImage(cvPixelBuffer: frame.buffer), time: frame.time)
                return Rendered(image: VideoCompositionFactory.context.createCGImage(
                    image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
            }
            let seconds = ProcessInfo.processInfo.systemUptime - started
            DispatchQueue.main.async {
                MainActor.assumeIsolated { preview.value?.show(rendered, seconds: seconds) }
            }
        }
    }

    private func show(_ rendered: Rendered, seconds: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = rendered.image
        CATransaction.commit()
        isRendering = false
        renderedFrames += 1
        renderSeconds.append(seconds)
        if renderSeconds.count > 600 { renderSeconds.removeFirst() }
        if needsRedraw { tick() }
    }

    /// Кадры, показанные с прошлого вызова, и время рендера каждого (весь путь: обработка + рендер в растр).
    func takeFrameStats() -> VideoRenderState.FrameStats {
        defer {
            renderedFrames = 0
            renderSeconds.removeAll(keepingCapacity: true)
        }
        return VideoRenderState.FrameStats(count: renderedFrames, buildSeconds: renderSeconds)
    }

    private final class WeakPreview: @unchecked Sendable {
        weak var value: DirectPreview?
        init(_ value: DirectPreview) { self.value = value }
    }

    /// `CADisplayLink` держит цель сильно — посредник со слабой ссылкой.
    @MainActor
    private final class LinkTarget: NSObject {
        weak var preview: DirectPreview?
        init(_ preview: DirectPreview) { self.preview = preview }
        @objc func tick() { preview?.tick() }
    }
}
