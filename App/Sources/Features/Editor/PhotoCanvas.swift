import AquaEngine
import AquaVideo
import CoreImage
import MetalKit
import SwiftUI
import UIKit

/// Область кадра S08: `MTKView` на чёрном фоне, кадр вписан без обрезки. Пинч — зум только для просмотра,
/// двойной тап — 100 % / вписать, перетаскивание — сдвиг увеличенного кадра. Удержание — оригинал.
/// Split: слева оригинал, справа результат, линия перетаскивается (10–90 % видимой ширины кадра).
struct PhotoCanvas: UIViewRepresentable {
    let renderer: PhotoRenderer?
    /// Меняется, когда у рендера готов новый кадр.
    let frameToken: UInt64
    let compare: CompareMode
    let showsOriginal: Bool
    /// Водяной знак Free на результате — как будет на экспорте.
    let watermark: Watermark?
    let onHold: (Bool) -> Void
    let onSplit: (Double) -> Void

    func makeUIView(context: Context) -> PhotoCanvasUIView {
        PhotoCanvasUIView()
    }

    func updateUIView(_ view: PhotoCanvasUIView, context: Context) {
        view.onHold = onHold
        view.onSplit = onSplit
        view.update(renderer: renderer, compare: compare, showsOriginal: showsOriginal, watermark: watermark)
    }
}

final class PhotoCanvasUIView: UIView, MTKViewDelegate {
    private let mtkView: MTKView
    private let commandQueue: MTLCommandQueue?
    private let splitHandle = SplitHandleView()
    private var renderer: PhotoRenderer?
    private var compare: CompareMode = .result
    private var showsOriginal = false
    private var watermark: Watermark?
    /// Зум относительно вписанного кадра (1 — вписан) и сдвиг центра кадра в точках.
    private(set) var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    private var pinchStartZoom: CGFloat = 1
    private var panStart: CGPoint = .zero

    var onHold: ((Bool) -> Void)?
    var onSplit: ((Double) -> Void)?

    override init(frame: CGRect) {
        let device = MTLCreateSystemDefaultDevice()
        mtkView = MTKView(frame: frame, device: device)
        commandQueue = device?.makeCommandQueue()
        super.init(frame: frame)
        backgroundColor = .black
        mtkView.translatesAutoresizingMaskIntoConstraints = true
        mtkView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mtkView.framebufferOnly = false
        mtkView.isPaused = true
        mtkView.enableSetNeedsDisplay = true
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mtkView.backgroundColor = .black
        (mtkView.layer as? CAMetalLayer)?.colorspace = RenderContext.displayP3
        mtkView.delegate = self
        mtkView.isUserInteractionEnabled = false
        addSubview(mtkView)
        addSubview(splitHandle)
        splitHandle.isHidden = true
        splitHandle.onDrag = { [weak self] location in self?.dragSplit(to: location) }
        splitHandle.onAdjust = { [weak self] delta in self?.adjustSplit(by: delta) }
        installGestures()
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = String(localized: "editor.canvas")
        accessibilityHint = String(localized: "editor.canvas.hint")
        accessibilityIdentifier = "editor.canvas"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        mtkView.frame = bounds
        clampPan()
        layoutSplitHandle()
        mtkView.setNeedsDisplay()
    }

    func update(renderer: PhotoRenderer?, compare: CompareMode, showsOriginal: Bool, watermark: Watermark?) {
        self.watermark = watermark
        if self.renderer !== renderer {
            self.renderer = renderer
            zoom = 1
            pan = .zero
        }
        self.compare = compare
        self.showsOriginal = showsOriginal
        layoutSplitHandle()
        mtkView.setNeedsDisplay()
    }

    // MARK: Геометрия (точки, начало сверху слева)

    private var imageSize: CGSize { renderer?.photo.pixelSize ?? CGSize(width: 1, height: 1) }

    private var fitRect: CGRect {
        let size = imageSize
        let scale = min(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    private var displayRect: CGRect {
        let fit = fitRect
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        return CGRect(x: bounds.midX - size.width / 2 + pan.x, y: bounds.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    /// Видимая часть кадра — от неё считается положение линии split.
    private var visibleRect: CGRect { displayRect.intersection(bounds) }

    /// Зум, при котором пиксель оригинала = пиксель экрана («100 %»).
    private var actualSizeZoom: CGFloat {
        let fit = fitRect
        guard fit.width > 0 else { return 1 }
        return imageSize.width / (fit.width * mtkView.contentScaleFactor)
    }

    private var maxZoom: CGFloat { max(actualSizeZoom * 2, 4) }

    private func clampPan() {
        let fit = fitRect
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        let maxX = max(0, (size.width - bounds.width) / 2), maxY = max(0, (size.height - bounds.height) / 2)
        pan = CGPoint(x: min(max(pan.x, -maxX), maxX), y: min(max(pan.y, -maxY), maxY))
    }

    // MARK: Жесты

    private func installGestures() {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.2
        hold.allowableMovement = 12
        for gesture in [pinch, panGesture, doubleTap, hold] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchStartZoom = zoom
        case .changed:
            let anchor = gesture.location(in: self)
            setZoom(min(max(pinchStartZoom * gesture.scale, 1), maxZoom), anchor: anchor)
        default:
            break
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard zoom > 1.001 else { return }
        switch gesture.state {
        case .began:
            panStart = pan
        case .changed:
            let t = gesture.translation(in: self)
            pan = CGPoint(x: panStart.x + t.x, y: panStart.y + t.y)
            clampPan()
            redraw()
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoom > 1.01 {
            zoom = 1
            pan = .zero
            redraw()
        } else {
            setZoom(min(max(actualSizeZoom, 2), maxZoom), anchor: gesture.location(in: self))
        }
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: onHold?(true)
        case .ended, .cancelled, .failed: onHold?(false)
        default: break
        }
    }

    /// Зум вокруг точки `anchor`: точка кадра под пальцем остаётся на месте.
    private func setZoom(_ newZoom: CGFloat, anchor: CGPoint) {
        let old = displayRect
        let relative = CGPoint(x: (anchor.x - old.minX) / max(old.width, 1), y: (anchor.y - old.minY) / max(old.height, 1))
        zoom = newZoom
        let fit = fitRect
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        let minX = anchor.x - relative.x * size.width, minY = anchor.y - relative.y * size.height
        pan = CGPoint(x: minX + size.width / 2 - bounds.midX, y: minY + size.height / 2 - bounds.midY)
        clampPan()
        redraw()
    }

    private func redraw() {
        layoutSplitHandle()
        mtkView.setNeedsDisplay()
    }

    // MARK: Split

    private var splitFraction: Double? {
        guard !showsOriginal, case .split(let x) = compare else { return nil }
        return x
    }

    private func layoutSplitHandle() {
        guard let x = splitFraction, renderer != nil else {
            splitHandle.isHidden = true
            return
        }
        let visible = visibleRect
        splitHandle.isHidden = false
        splitHandle.frame = CGRect(x: visible.minX + visible.width * x - 22, y: visible.minY, width: 44, height: visible.height)
        splitHandle.leadingSpace = visible.width * x
        splitHandle.trailingSpace = visible.width * (1 - x)
        splitHandle.setNeedsLayout()
        splitHandle.accessibilityValue = "\(Int((x * 100).rounded())) %"
    }

    private func dragSplit(to location: CGPoint) {
        let point = splitHandle.convert(location, to: self)
        let visible = visibleRect
        onSplit?(Double((point.x - visible.minX) / max(visible.width, 1)))
    }

    private func adjustSplit(by delta: Double) {
        guard let x = splitFraction else { return }
        onSplit?(x + delta)
    }

    // MARK: Рендер

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let renderer, let frame = renderer.currentFrame(),
              let drawable = view.currentDrawable, let commandBuffer = commandQueue?.makeCommandBuffer() else { return }
        let scale = view.contentScaleFactor
        let drawableSize = view.drawableSize
        let rect = displayRect
        let rectPx = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)

        // Ближе вписанного — детальная копия (результат тем же Pipeline; LUT уже в кэше).
        var original = frame.original
        var result = frame.result
        if rectPx.width > frame.original.extent.width * 1.05,
           let detail = renderer.detailOriginal(ready: Self.redrawHandler(view: self)) {
            original = detail
            result = Pipeline().apply(frame.params, analysis: frame.analysis, to: detail)
        }
        // Знак — по размеру кадра (доля короткой стороны): на превью он такой же, как на экспорте.
        if let watermark {
            result = watermark.apply(to: result)
        }

        // Координаты Core Image — начало снизу слева.
        func placed(_ image: CIImage) -> CIImage {
            let k = rectPx.width / image.extent.width
            return image.transformed(by: CGAffineTransform(scaleX: k, y: k))
                .transformed(by: CGAffineTransform(translationX: rectPx.minX, y: drawableSize.height - rectPx.maxY))
        }
        var output: CIImage
        if showsOriginal {
            output = placed(original)
        } else if case .split(let x) = compare {
            let visible = rectPx.intersection(CGRect(origin: .zero, size: drawableSize))
            let lineX = visible.minX + visible.width * x
            let right = placed(result).cropped(to: CGRect(x: lineX, y: -1e6, width: 2e6, height: 2e6))
            output = right.composited(over: placed(original))
        } else {
            output = placed(result)
        }
        let bounds = CGRect(origin: .zero, size: drawableSize)
        output = output.composited(over: CIImage(color: .black)).cropped(to: bounds)

        let destination = CIRenderDestination(width: Int(drawableSize.width), height: Int(drawableSize.height),
                                              pixelFormat: view.colorPixelFormat, commandBuffer: commandBuffer) {
            drawable.texture
        }
        destination.colorSpace = RenderContext.displayP3
        _ = try? RenderContext.shared.startTask(toRender: output, to: destination)
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    /// Детальная копия готова на очереди рендера — перерисовать на главном потоке.
    private nonisolated static func redrawHandler(view: PhotoCanvasUIView) -> @Sendable () -> Void {
        let box = WeakBox(view)
        return {
            Task { @MainActor in box.value?.mtkView.setNeedsDisplay() }
        }
    }
}

extension PhotoCanvasUIView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Пинч и сдвиг вместе; удержание не мешает зуму.
        true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer { return zoom > 1.001 }
        return true
    }
}

private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

/// Линия split с фирменной ручкой «◀ ▶» в нижней трети кадра (не закрывает объект в центре) и метками
/// «Original» / «Result» у верхнего края. Зона касания — 44 pt по всей высоте. VoiceOver: регулируемый элемент, ±5 %.
final class SplitHandleView: UIView {
    var onDrag: ((CGPoint) -> Void)?
    var onAdjust: ((Double) -> Void)?
    /// Место слева и справа от линии до краёв видимого кадра — метка прячется, если не помещается.
    var leadingSpace: CGFloat = .greatestFiniteMagnitude
    var trailingSpace: CGFloat = .greatestFiniteMagnitude

    private let line = UIView()
    private let knob = UIImageView(image: SplitKnob.image())
    private let originalTag = FrameTagView(text: String(localized: "editor.split.original"), dot: UIColor(hex: 0x5F9C8E))
    private let resultTag = FrameTagView(text: String(localized: "editor.split.result"), dot: UIColor(hex: 0xF05A19))

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        line.backgroundColor = .white
        line.layer.shadowColor = UIColor.black.cgColor
        line.layer.shadowOpacity = 0.35
        line.layer.shadowRadius = 2
        line.layer.shadowOffset = .zero
        addSubview(line)
        addSubview(originalTag)
        addSubview(resultTag)
        addSubview(knob)
        let drag = UIPanGestureRecognizer(target: self, action: #selector(handleDrag(_:)))
        addGestureRecognizer(drag)
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "editor.splitLine")
        accessibilityTraits = .adjustable
        accessibilityIdentifier = "editor.splitLine"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        line.frame = CGRect(x: bounds.midX - 1, y: 0, width: 2, height: bounds.height)
        let size = knob.image?.size ?? CGSize(width: 56, height: 56)
        let knobY = min(max(bounds.height * 0.72, size.height / 2), bounds.height - size.height / 2)
        knob.frame = CGRect(x: bounds.midX - size.width / 2, y: knobY - size.height / 2, width: size.width, height: size.height)
        let gap: CGFloat = 8, top: CGFloat = 12
        let left = originalTag.intrinsicContentSize, right = resultTag.intrinsicContentSize
        originalTag.frame = CGRect(x: bounds.midX - gap - left.width, y: top, width: left.width, height: left.height)
        resultTag.frame = CGRect(x: bounds.midX + gap, y: top, width: right.width, height: right.height)
        originalTag.isHidden = leadingSpace < left.width + gap * 2 || bounds.height < 160
        resultTag.isHidden = trailingSpace < right.width + gap * 2 || bounds.height < 160
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Метки за пределами 44 pt касание не перехватывают.
        bounds.contains(point)
    }

    @objc private func handleDrag(_ gesture: UIPanGestureRecognizer) {
        onDrag?(gesture.location(in: self))
    }

    override func accessibilityIncrement() { onAdjust?(0.05) }
    override func accessibilityDecrement() { onAdjust?(-0.05) }
}

/// Метка на кадре для UIKit-холстов — как `FrameTag`: радиус 6, полупрозрачный чёрный, точка цвета «до / после».
final class FrameTagView: UIView {
    private let label = UILabel()
    private let dot = UIView()

    init(text: String, dot color: UIColor) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = UIColor.black.withAlphaComponent(0.6)
        layer.cornerRadius = 6
        label.text = text
        label.textColor = .white
        label.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .medium),
                                                                        maximumPointSize: 17)
        dot.backgroundColor = color
        dot.layer.cornerRadius = 4
        addSubview(dot)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        let text = label.intrinsicContentSize
        return CGSize(width: 8 + 8 + 6 + text.width + 8, height: max(26, text.height + 10))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dot.frame = CGRect(x: 8, y: bounds.midY - 4, width: 8, height: 8)
        let text = label.intrinsicContentSize
        label.frame = CGRect(x: 22, y: bounds.midY - text.height / 2, width: text.width, height: text.height)
    }
}
