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
    private let renderQueue = DispatchQueue(label: "DirectPreview.render", qos: .userInteractive)
    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])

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
        let processor = processor
        renderQueue.async { [weak self] in
            let source = CIImage(cvPixelBuffer: frame.buffer)
            let image = processor.process(source, time: frame.time)
            let rendered = Rendered(image: Self.context.createCGImage(
                image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.layer.contents = rendered.image
                    CATransaction.commit()
                    self.isRendering = false
                }
            }
        }
    }

    /// `CADisplayLink` держит цель сильно — посредник со слабой ссылкой.
    @MainActor
    private final class LinkTarget: NSObject {
        weak var preview: DirectPreview?
        init(_ preview: DirectPreview) { self.preview = preview }
        @objc func tick() { preview?.tick() }
    }
}

/// Слой `DirectPreview` в SwiftUI.
struct DirectPreviewView: UIViewRepresentable {
    let preview: DirectPreview

    final class HostView: UIView {
        var hosted: CALayer? {
            didSet {
                oldValue?.removeFromSuperlayer()
                if let hosted { layer.addSublayer(hosted) }
                setNeedsLayout()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hosted?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.hosted = preview.layer
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        if view.hosted !== preview.layer { view.hosted = preview.layer }
    }
}
