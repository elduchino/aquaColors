@preconcurrency import AVFoundation
import AquaVideo
import SwiftUI
import UIKit

/// Область кадра S09: превью ролика на чёрном фоне, вписано без обрезки. Слой превью — `AVPlayerLayer`
/// (устройство, композиция) или слой `DirectPreview` (симулятор). Пинч — зум только для просмотра
/// (трансформация слоя, без детальной копии), двойной тап — 100 % / вписать, перетаскивание — сдвиг
/// увеличенного кадра. Удержание — оригинал (и на паузе, и во время игры). Split: линия 10–90 % ширины
/// кадра, перетаскивается и во время игры; половины делит `FrameProcessor` в одном кадре одного декодера.
struct VideoCanvas: UIViewRepresentable {
    let player: AVPlayer?
    let directPreview: DirectPreview?
    let displaySize: CGSize
    let compare: CompareMode
    let showsOriginal: Bool
    let onHold: (Bool) -> Void
    let onSplit: (Double) -> Void

    func makeUIView(context: Context) -> VideoCanvasUIView {
        VideoCanvasUIView()
    }

    func updateUIView(_ view: VideoCanvasUIView, context: Context) {
        view.onHold = onHold
        view.onSplit = onSplit
        view.update(player: player, directPreview: directPreview, displaySize: displaySize, compare: compare,
                    showsOriginal: showsOriginal)
    }
}

final class VideoCanvasUIView: UIView {
    private let content = UIView()
    private let splitHandle = SplitHandleView()
    private var playerLayer: AVPlayerLayer?
    private var hostedLayer: CALayer?
    private var displaySize = CGSize(width: 16, height: 9)
    private var compare: CompareMode = .result
    private var showsOriginal = false
    /// Зум относительно вписанного кадра (1 — вписан) и сдвиг центра кадра в точках.
    private(set) var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    private var pinchStartZoom: CGFloat = 1
    private var panStart: CGPoint = .zero

    var onHold: ((Bool) -> Void)?
    var onSplit: ((Double) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        content.isUserInteractionEnabled = false
        content.backgroundColor = .black
        addSubview(content)
        addSubview(splitHandle)
        splitHandle.isHidden = true
        splitHandle.onDrag = { [weak self] location in self?.dragSplit(to: location) }
        splitHandle.onAdjust = { [weak self] delta in self?.adjustSplit(by: delta) }
        installGestures()
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = String(localized: "editor.canvas.video")
        accessibilityHint = String(localized: "editor.canvas.hint")
        accessibilityIdentifier = "editor.canvas"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(player: AVPlayer?, directPreview: DirectPreview?, displaySize: CGSize, compare: CompareMode, showsOriginal: Bool) {
        let layer: CALayer?
        if let directPreview {
            removePlayerLayer()
            layer = directPreview.layer
        } else if let player {
            if playerLayer?.player !== player {
                removePlayerLayer()
                let playerLayer = AVPlayerLayer(player: player)
                playerLayer.videoGravity = .resizeAspect
                playerLayer.backgroundColor = UIColor.black.cgColor
                self.playerLayer = playerLayer
            }
            layer = playerLayer
        } else {
            removePlayerLayer()
            layer = nil
        }
        if hostedLayer !== layer {
            hostedLayer?.removeFromSuperlayer()
            if let layer { content.layer.addSublayer(layer) }
            hostedLayer = layer
            zoom = 1
            pan = .zero
        }
        if self.displaySize != displaySize {
            self.displaySize = displaySize
            zoom = 1
            pan = .zero
        }
        self.compare = compare
        self.showsOriginal = showsOriginal
        setNeedsLayout()
    }

    private func removePlayerLayer() {
        playerLayer?.player = nil
        playerLayer = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clampPan()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.frame = displayRect
        hostedLayer?.frame = content.bounds
        CATransaction.commit()
        layoutSplitHandle()
    }

    // MARK: Геометрия (точки, начало сверху слева)

    private var fitRect: CGRect {
        AVMakeRect(aspectRatio: displaySize, insideRect: bounds)
    }

    private var displayRect: CGRect {
        let fit = fitRect
        let size = CGSize(width: fit.width * zoom, height: fit.height * zoom)
        return CGRect(x: bounds.midX - size.width / 2 + pan.x, y: bounds.midY - size.height / 2 + pan.y,
                      width: size.width, height: size.height)
    }

    /// Зум, при котором пиксель ролика = пиксель экрана («100 %»).
    private var actualSizeZoom: CGFloat {
        let fit = fitRect
        guard fit.width > 0 else { return 1 }
        return displaySize.width / (fit.width * contentScaleFactor)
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
            setZoom(min(max(pinchStartZoom * gesture.scale, 1), maxZoom), anchor: gesture.location(in: self))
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
            setNeedsLayout()
        default:
            break
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoom > 1.01 {
            zoom = 1
            pan = .zero
            setNeedsLayout()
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
        setNeedsLayout()
    }

    // MARK: Split (доля ширины всего кадра — так делит `FrameRenderer`)

    private var splitFraction: Double? {
        guard !showsOriginal, case .split(let x) = compare else { return nil }
        // Как в `FrameRenderer`: линия 10–90 % (и во время «проявления»).
        return CompareMode.clampedSplit(x)
    }

    private func layoutSplitHandle() {
        guard let x = splitFraction, hostedLayer != nil else {
            splitHandle.isHidden = true
            return
        }
        let rect = displayRect
        let visible = rect.intersection(bounds)
        let lineX = rect.minX + rect.width * x
        // При увеличении линия может уйти за край экрана — тогда ручки не видно.
        splitHandle.isHidden = lineX < bounds.minX || lineX > bounds.maxX
        splitHandle.frame = CGRect(x: lineX - 22, y: visible.minY, width: 44, height: visible.height)
        splitHandle.leadingSpace = lineX - visible.minX
        splitHandle.trailingSpace = visible.maxX - lineX
        splitHandle.setNeedsLayout()
        splitHandle.accessibilityValue = "\(Int((x * 100).rounded())) %"
    }

    private func dragSplit(to location: CGPoint) {
        let point = splitHandle.convert(location, to: self)
        let rect = displayRect
        onSplit?(Double((point.x - rect.minX) / max(rect.width, 1)))
    }

    private func adjustSplit(by delta: Double) {
        guard let x = splitFraction else { return }
        onSplit?(x + delta)
    }
}

extension VideoCanvasUIView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer { return zoom > 1.001 }
        return true
    }
}
