@preconcurrency import AVFoundation
import AquaEngine
import AquaEngineTestSupport
import AquaVideo
import CoreImage
import Foundation

let usage = """
video-bench — видео через движок: папка роликов → index.html и экспортированные MP4.

Использование:
  video-bench <папка> [-o <папка вывода>] [--strategy keyframeBlend|perFrame|quantized]
              [--no-export] [--leak-check N] [--loop-seconds N] [--compare-strategies] [--set tool=value]...

  -o, --output          куда писать (по умолчанию build/video-bench)
  --strategy            как модель таймлайна попадает в LUT (по умолчанию keyframeBlend)
  --no-export           без экспорта полного размера
  --leak-check N        только проверка памяти: N раз анализ + экспорт первого ролика в одном процессе,
                        footprint после каждого прохода и средний рост после прогрева (прохода 1)
  --loop-seconds N      собрать зацикленный ролик N с из самого длинного (AVMutableComposition)
                        и замерить на нём анализ и экспорт (только скорость; по умолчанию 0 — нет)
  --compare-strategies  замерить все стратегии LUT: время кадра, экспорт без записи, мерцание
  --set                 переопределить инструмент после Magic Wand, например --set colorCorrection=1

На выходе: index.html (кадры 0/25/50/75 % «до | после», график таймлайна со сменами сцен,
мерцание, замеры), <имя>-corrected.mp4.
"""

struct Options {
    var input: URL?
    var output = URL(fileURLWithPath: "build/video-bench")
    var strategy = FrameRenderer.LUTStrategy.keyframeBlend
    var export = true
    var loopSeconds = 0.0
    var leakCheck = 0
    var compareStrategies = false
    var overrides: [(Tool, Double)] = []
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func required<T>(_ value: T?, _ message: String) -> T {
    guard let value else { fail(message) }
    return value
}

func parse() -> Options {
    var o = Options()
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        switch arg {
        case "-h", "--help": print(usage); exit(0)
        case "-o", "--output": o.output = URL(fileURLWithPath: required(args.next(), "нет значения -o"))
        case "--strategy":
            o.strategy = required(FrameRenderer.LUTStrategy(rawValue: args.next() ?? ""), "--strategy: \(FrameRenderer.LUTStrategy.allCases.map(\.rawValue))")
        case "--no-export": o.export = false
        case "--leak-check": o.leakCheck = required(Int(args.next() ?? ""), "--leak-check: нужно число")
        case "--loop-seconds": o.loopSeconds = required(Double(args.next() ?? ""), "--loop-seconds: нужно число")
        case "--compare-strategies": o.compareStrategies = true
        case "--set":
            let pair = (args.next() ?? "").split(separator: "=")
            guard pair.count == 2, let tool = Tool(rawValue: String(pair[0])), let value = Double(pair[1]) else {
                fail("--set: ожидается tool=value")
            }
            o.overrides.append((tool, value))
        default:
            if arg.hasPrefix("-") { fail("неизвестный флаг \(arg)\n\n\(usage)") }
            o.input = URL(fileURLWithPath: arg)
        }
    }
    return o
}

// MARK: - Память

/// Пиковый phys_footprint процесса за время замера (опрос каждые 20 мс).
final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var running = true

    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    init() {
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let f = Self.footprint()
                lock.withLock { peak = max(peak, f) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// Пик в МБ.
    func stop() -> Double {
        lock.withLock { running = false; return Double(max(peak, Self.footprint())) / 1_048_576 }
    }
}

func measure<T>(_ body: () async throws -> T) async rethrows -> (T, seconds: Double, peakMB: Double) {
    let sampler = MemorySampler()
    let start = ProcessInfo.processInfo.systemUptime
    let value = try await body()
    return (value, ProcessInfo.processInfo.systemUptime - start, sampler.stop())
}

// MARK: - Замеры композиции

/// Сколько кадров в секунду композиция выдаёт через AVAssetReader (декодирование + обработка, без записи).
func compositionThroughput(asset: AVAsset, state: VideoRenderState, purpose: VideoCompositionFactory.Purpose,
                           renderer: FrameRenderer, frames limit: Int) async throws -> (fps: Double, buildMs: Double) {
    let local = VideoRenderState(timeline: state.timeline, params: state.params, mode: state.mode)
    let composition = try await VideoCompositionFactory.make(asset: asset, state: local, purpose: purpose, renderer: renderer)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    output.videoComposition = composition
    output.alwaysCopiesSampleData = false
    reader.add(output)
    reader.startReading()
    let start = ProcessInfo.processInfo.systemUptime
    var n = 0
    while n < limit, autoreleasepool(invoking: { output.copyNextSampleBuffer() != nil }) { n += 1 }
    let seconds = ProcessInfo.processInfo.systemUptime - start
    reader.cancelReading()
    return (Double(n) / seconds, local.averageBuildMilliseconds)
}

// MARK: - Кадры

func saveFrame(asset: AVAsset, state: VideoRenderState, mode: CompareMode, renderer: FrameRenderer,
               at time: Double, to url: URL) async throws {
    // Кадр трека → тот же `FrameProcessor`, что у превью (без композиции: она удерживает память на каждый экземпляр).
    let local = VideoRenderState(timeline: state.timeline, params: state.params, mode: mode)
    let processor = try await FrameProcessor.make(
        asset: asset, state: local, purpose: .preview(maxShortSide: 1080), renderer: renderer)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let hdr = try await VideoCompositionFactory.isHDR(track)
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: max(time - 0.5, 0), preferredTimescale: 600), duration: .positiveInfinity)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: VideoCompositionFactory.decoderSettings(hdr: hdr))
    reader.add(output)
    reader.startReading()
    defer { reader.cancelReading() }
    var frame: CIImage?
    while frame == nil, let sample = output.copyNextSampleBuffer() {
        let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        guard t + 1e-3 >= time, let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        frame = processor.process(CIImage(cvPixelBuffer: buffer), time: t)
    }
    guard let frame else { throw VideoError.readerFailed("no frame at \(time)") }
    let image = VideoCompositionFactory.context.createCGImage(
        frame, from: frame.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
    try ImageFiles.writeJPEG(image, to: url, quality: 0.85)
}

// MARK: - Проверка экспорта

struct FileFacts: CustomStringConvertible {
    var duration: Double
    var naturalSize: CGSize
    var transform: CGAffineTransform
    var codec: String
    var audio: [String]
    var metadata: [String]

    var description: String {
        let angle = Int((atan2(transform.b, transform.a) * 180 / .pi).rounded())
        return String(format: "%.2f с, %.0f×%.0f, поворот %d°, %@, звук: %@", duration, naturalSize.width, naturalSize.height,
                      angle, codec, audio.isEmpty ? "нет" : audio.joined(separator: ", "))
    }

    static func fourCC(_ v: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) }, encoding: .ascii) ?? "\(v)"
    }

    static func load(_ asset: AVAsset) async throws -> FileFacts {
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let (size, transform, formats) = try await video.load(.naturalSize, .preferredTransform, .formatDescriptions)
        var audio: [String] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            for f in try await track.load(.formatDescriptions) {
                let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)!.pointee
                audio.append("\(fourCC(CMFormatDescriptionGetMediaSubType(f))) \(Int(asbd.mSampleRate)) Гц \(asbd.mChannelsPerFrame) кан.")
            }
        }
        var metadata: [String] = []
        for item in try await asset.load(.metadata) {
            if let key = item.commonKey?.rawValue, let value = try? await item.load(.stringValue) { metadata.append("\(key)=\(value)") }
        }
        if let date = try await asset.load(.creationDate), let s = try? await date.load(.stringValue) { metadata.append("creationDate=\(s)") }
        return FileFacts(duration: try await asset.load(.duration).seconds, naturalSize: size, transform: transform,
                         codec: formats.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? "?", audio: audio,
                         metadata: metadata)
    }
}

// MARK: - Отчёт по ролику

struct StrategyRow {
    var strategy: FrameRenderer.LUTStrategy
    var fps: Double
    var buildMs: Double
    var flicker: FlickerMetrics
}

struct VideoReport {
    var name: String
    var facts: FileFacts
    var timeline: VideoTimeline
    var params: Params
    var analysisSeconds: Double
    var analysisPeakMB: Double
    var frames: [(percent: Int, before: String, after: String)] = []
    var split: String?
    var flicker: FlickerMetrics?
    var preview: [(String, Double, Double)] = []
    var export: (file: String, facts: FileFacts, seconds: Double, fps: Double, peakMB: Double, frames: Int)?
    var strategies: [StrategyRow] = []
}

func process(_ url: URL, options: Options) async throws -> VideoReport {
    let name = url.deletingPathExtension().lastPathComponent
    let asset = AVURLAsset(url: url)
    let renderer = FrameRenderer(lutStrategy: options.strategy)
    print("▶︎ \(url.lastPathComponent)")
    let facts = try await FileFacts.load(asset)
    print("  исходник: \(facts)")

    let (timeline, analysisSeconds, analysisPeak) = try await measure { try await VideoAnalyzer().analyze(asset: asset) }
    var params = timeline.params
    for (tool, value) in options.overrides { params[tool] = value }
    print(String(format: "  анализ: %.2f с (%d ключевых кадров, сцен %d, пик памяти %.0f МБ)", analysisSeconds,
                 timeline.keyframes.count, timeline.sceneCount, analysisPeak))
    let state = VideoRenderState(timeline: timeline, params: params)
    var report = VideoReport(name: name, facts: facts, timeline: timeline, params: params,
                             analysisSeconds: analysisSeconds, analysisPeakMB: analysisPeak)

    // Кадры «до | после».
    let folder = options.output.appendingPathComponent("frames")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for percent in [0, 25, 50, 75] {
        let t = facts.duration * Double(percent) / 100 + (percent == 0 ? 0.1 : 0)
        let before = "frames/\(name)-\(percent)-before.jpg", after = "frames/\(name)-\(percent)-after.jpg"
        try await saveFrame(asset: asset, state: state, mode: .original, renderer: renderer, at: t,
                            to: options.output.appendingPathComponent(before))
        try await saveFrame(asset: asset, state: state, mode: .result, renderer: renderer, at: t,
                            to: options.output.appendingPathComponent(after))
        report.frames.append((percent, before, after))
    }
    let split = "frames/\(name)-split.jpg"
    try await saveFrame(asset: asset, state: state, mode: .split(0.5), renderer: renderer, at: facts.duration / 2,
                        to: options.output.appendingPathComponent(split))
    report.split = split

    // Мерцание.
    let source = try await FlickerMetrics.channelMeans(asset: asset, state: state, mode: .original)
    let result = try await FlickerMetrics.channelMeans(asset: asset, state: state, mode: .result, renderer: renderer)
    let flicker = FlickerMetrics(times: source.times, source: source.means, result: result.means, sceneCuts: timeline.sceneCuts)
    report.flicker = flicker
    print("  мерцание (\(options.strategy.rawValue)): \(flicker)")

    // Превью: пропускная способность композиции.
    let originalState = VideoRenderState(timeline: timeline, params: params, mode: .original)
    for (label, side, s) in [("4K без обработки (декодирование + композиция)", nil, originalState), ("4K (полный размер)", nil, state),
                             ("1080p", 1080.0, state)] as [(String, Double?, VideoRenderState)] {
        let r = try await compositionThroughput(asset: asset, state: s, purpose: .preview(maxShortSide: side),
                                                renderer: renderer, frames: 150)
        report.preview.append((label, r.fps, r.buildMs))
        print(String(format: "  превью %@: %.1f кадр/с, построение кадра %.2f мс", label, r.fps, r.buildMs))
    }

    if options.compareStrategies {
        for strategy in FrameRenderer.LUTStrategy.allCases {
            let r = FrameRenderer(lutStrategy: strategy)
            let t = try await compositionThroughput(asset: asset, state: state, purpose: .export, renderer: r, frames: 150)
            let res = try await FlickerMetrics.channelMeans(asset: asset, state: state, mode: .result, renderer: r)
            let f = FlickerMetrics(times: source.times, source: source.means, result: res.means, sceneCuts: timeline.sceneCuts)
            report.strategies.append(StrategyRow(strategy: strategy, fps: t.fps, buildMs: t.buildMs, flicker: f))
            print(String(format: "  стратегия %@: экспорт без записи %.1f кадр/с, кадр %.2f мс; %@", strategy.rawValue, t.fps, t.buildMs, f.description))
        }
    }

    if options.export {
        let file = "\(name)-corrected.\(url.pathExtension.lowercased() == "mov" ? "mov" : "mp4")"
        let destination = options.output.appendingPathComponent(file)
        let (r, _, peak) = try await measure {
            try await VideoExporter(renderer: renderer).export(asset: asset, state: state, to: destination,
                                                               fileType: VideoExporter.fileType(for: url))
        }
        let outFacts = try await FileFacts.load(AVURLAsset(url: destination))
        report.export = (file, outFacts, r.seconds, Double(r.frames) / r.seconds, peak, r.frames)
        print(String(format: "  экспорт: %.1f с, %.1f кадр/с, пик памяти %.0f МБ → %@", r.seconds, Double(r.frames) / r.seconds, peak, file))
        print("  результат: \(outFacts); метаданные: \(outFacts.metadata.joined(separator: ", "))")
    }
    return report
}

/// Зацикленный ролик длиной `seconds` (только видео и звук) — для замера экспорта 1 минуты 4K.
func loopedAsset(from url: URL, seconds: Double) async throws -> AVAsset {
    let asset = AVURLAsset(url: url)
    let composition = AVMutableComposition()
    let duration = try await asset.load(.duration)
    let video = try await asset.loadTracks(withMediaType: .video)[0]
    let vTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
    vTrack.preferredTransform = try await video.load(.preferredTransform)
    let audio = try await asset.loadTracks(withMediaType: .audio).first
    let aTrack = audio.flatMap { _ in composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) }
    var cursor = CMTime.zero
    let target = CMTime(seconds: seconds, preferredTimescale: 600)
    while cursor < target {
        let chunk = min(duration, target - cursor)
        let range = CMTimeRange(start: .zero, duration: chunk)
        try vTrack.insertTimeRange(range, of: video, at: cursor)
        if let audio, let aTrack { try aTrack.insertTimeRange(range, of: audio, at: cursor) }
        cursor = cursor + chunk
    }
    return composition
}

// MARK: - HTML

func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

/// Линейный график: серии (имя, цвет, точки) с общей осью y, вертикальные пунктиры смен сцены.
func lineChart(title: String, unit: String, duration: Double, series: [(name: String, color: String, points: [(Double, Double)], dots: [(Double, Double)])],
               cuts: [Double], yRange: ClosedRange<Double>? = nil) -> String {
    let w = 860.0, h = 220.0, left = 48.0, right = 90.0, top = 12.0, bottom = 26.0
    let all = series.flatMap { $0.points.map(\.1) + $0.dots.map(\.1) }
    var lo = yRange?.lowerBound ?? (all.min() ?? 0), hi = yRange?.upperBound ?? (all.max() ?? 1)
    if hi - lo < 1e-6 { lo -= 0.5; hi += 0.5 }
    let pad = (hi - lo) * 0.08
    lo -= pad; hi += pad
    func x(_ t: Double) -> Double { left + (w - left - right) * t / max(duration, 1e-6) }
    func y(_ v: Double) -> Double { top + (h - top - bottom) * (1 - (v - lo) / (hi - lo)) }
    var svg = "<svg viewBox=\"0 0 \(Int(w)) \(Int(h))\" class=\"chart\" role=\"img\" aria-label=\"\(esc(title))\">"
    // Сетка и оси.
    for i in 0...4 {
        let v = lo + (hi - lo) * Double(i) / 4
        svg += "<line x1=\"\(left)\" x2=\"\(w - right)\" y1=\"\(y(v))\" y2=\"\(y(v))\" class=\"grid\"/>"
        svg += "<text x=\"\(left - 6)\" y=\"\(y(v) + 4)\" class=\"axis\" text-anchor=\"end\">\(String(format: "%.2f", v))</text>"
    }
    let step = duration > 40 ? 10.0 : duration > 12 ? 5.0 : 2.0
    var t = 0.0
    while t <= duration + 1e-6 {
        svg += "<text x=\"\(x(t))\" y=\"\(h - 8)\" class=\"axis\" text-anchor=\"middle\">\(Int(t)) с</text>"
        t += step
    }
    for c in cuts {
        svg += "<line x1=\"\(x(c))\" x2=\"\(x(c))\" y1=\"\(top)\" y2=\"\(h - bottom)\" class=\"cut\"><title>смена сцены \(String(format: "%.2f", c)) с</title></line>"
    }
    for s in series {
        let pts = s.points.map { String(format: "%.1f,%.1f", x($0.0), y($0.1)) }.joined(separator: " ")
        svg += "<polyline points=\"\(pts)\" fill=\"none\" stroke=\"\(s.color)\" stroke-width=\"2\" stroke-linejoin=\"round\"/>"
        for d in s.dots {
            svg += "<circle cx=\"\(x(d.0))\" cy=\"\(y(d.1))\" r=\"2.5\" fill=\"\(s.color)\" opacity=\"0.45\"><title>\(esc(s.name)) до сглаживания: \(String(format: "%.3f", d.1)) в \(String(format: "%.2f", d.0)) с</title></circle>"
        }
        if let last = s.points.last {
            svg += "<text x=\"\(w - right + 6)\" y=\"\(y(last.1) + 4)\" class=\"label\">\(esc(s.name))</text>"
        }
    }
    svg += "</svg>"
    let legend = series.map { "<span class=\"key\"><i style=\"background:\($0.color)\"></i>\(esc($0.name))</span>" }.joined()
    return "<figure><figcaption>\(esc(title)) <small>\(esc(unit))</small></figcaption><div class=\"legend\">\(legend)<span class=\"key\"><i class=\"cutkey\"></i>смена сцены</span></div>\(svg)</figure>"
}

let red = "var(--s-red)", green = "var(--s-green)", blue = "var(--s-blue)", violet = "var(--s-violet)", orange = "var(--s-orange)", aqua = "var(--s-aqua)"

func section(_ r: VideoReport, strategy: FrameRenderer.LUTStrategy) -> String {
    let kf = r.timeline.keyframes
    let d = max(r.timeline.duration, 0.01)
    func series(_ name: String, _ color: String, _ f: (Analysis) -> Double) -> (String, String, [(Double, Double)], [(Double, Double)]) {
        (name, color, kf.map { ($0.time, f($0.analysis)) }, kf.map { ($0.time, f($0.raw)) })
    }
    var html = "<section><h2>\(esc(r.name))</h2>"
    html += "<p class=\"meta\">Исходник: \(esc(r.facts.description)). Сцен: \(r.timeline.sceneCount)"
    if !r.timeline.sceneCuts.isEmpty { html += " (смены: " + r.timeline.sceneCuts.map { String(format: "%.2f с", $0) }.joined(separator: ", ") + ")" }
    html += ". Ключевых кадров: \(kf.count). Params на весь ролик: " + Tool.allCases.filter { r.params[$0] != $0.defaultValue }
        .map { "\($0.rawValue) \(String(format: "%.2f", r.params[$0]))" }.joined(separator: ", ") + ".</p>"

    html += "<div class=\"frames\">"
    for f in r.frames {
        html += "<figure><figcaption>\(f.percent) %</figcaption><div class=\"pair\"><img src=\"\(f.before)\" alt=\"до\"><img src=\"\(f.after)\" alt=\"после\"></div><div class=\"cap\"><span>до</span><span>после</span></div></figure>"
    }
    if let split = r.split {
        html += "<figure><figcaption>split 50 % (слева оригинал)</figcaption><div class=\"pair one\"><img src=\"\(split)\" alt=\"split\"></div></figure>"
    }
    html += "</div>"

    html += lineChart(title: "Усиления каналов (gains)", unit: "линия — сглаженный таймлайн, точки — ключевые кадры до сглаживания",
                      duration: d, series: [series("R", red, { $0.gains.x }), series("G", green, { $0.gains.y }), series("B", blue, { $0.gains.z })],
                      cuts: r.timeline.sceneCuts)
    html += lineChart(title: "Вуаль, компенсация 3C, dehaze", unit: "линейные единицы; Color Correction — на весь ролик",
                      duration: d, series: [
                          series("вуаль G", green, { $0.offset.y }), series("вуаль B", blue, { $0.offset.z }),
                          series("3C красный", red, { $0.redCompensation }), series("лок. контраст", violet, { $0.localContrast }),
                          series("вибранс", orange, { $0.midSaturation }),
                          ("CC", aqua, [(0, r.params[.colorCorrection]), (d, r.params[.colorCorrection])], []),
                      ], cuts: r.timeline.sceneCuts)
    if let f = r.flicker {
        let times = Array(f.times.dropFirst())
        html += lineChart(title: "Мерцание: межкадровое изменение средних каналов", unit: "max по каналам |Δ ln среднего|",
                          duration: d, series: [
                              ("исходник", blue, zip(times, f.sourceChange).map { ($0, $1) }, []),
                              ("результат", orange, zip(times, f.resultChange).map { ($0, $1) }, []),
                              ("добавлено коррекцией", red, zip(times, f.addedChange).map { ($0, $1) }, []),
                          ], cuts: r.timeline.sceneCuts)
        html += "<table><tr><th>Мерцание (\(strategy.rawValue))</th><th>среднее</th><th>p99</th><th>макс</th></tr>"
        for (label, v) in [("исходник", f.sourceChange), ("результат", f.resultChange), ("добавлено коррекцией", f.addedChange)] {
            html += String(format: "<tr><td>%@</td><td>%.4f</td><td>%.4f</td><td>%.4f</td></tr>", label,
                           v.reduce(0, +) / Double(max(v.count, 1)), v.sorted()[min(Int(Double(v.count - 1) * 0.99), v.count - 1)], v.max() ?? 0)
        }
        html += "</table>"
    }
    html += "<table><tr><th>Замер (Mac)</th><th>значение</th></tr>"
    html += String(format: "<tr><td>Анализ ролика</td><td>%.2f с (%.1f× реального времени), пик памяти %.0f МБ</td></tr>", r.analysisSeconds,
                   r.facts.duration / r.analysisSeconds, r.analysisPeakMB)
    for p in r.preview {
        html += String(format: "<tr><td>Превью %@: композиция через AVAssetReader</td><td>%.1f кадр/с, построение кадра %.2f мс</td></tr>", p.0, p.1, p.2)
    }
    if let e = r.export {
        html += String(format: "<tr><td>Экспорт полного размера</td><td>%.1f с, %.1f кадр/с, пик памяти %.0f МБ</td></tr>", e.seconds, e.fps, e.peakMB)
        html += "<tr><td>Результат</td><td>\(esc(e.facts.description))<br><small>\(esc(e.facts.metadata.joined(separator: ", ")))</small></td></tr>"
    }
    html += "</table>"
    if !r.strategies.isEmpty {
        html += "<table><tr><th>Стратегия LUT</th><th>экспорт без записи, кадр/с</th><th>построение кадра, мс</th><th>добавлено: среднее</th><th>p99</th><th>макс</th></tr>"
        for s in r.strategies {
            html += String(format: "<tr><td>%@</td><td>%.1f</td><td>%.2f</td><td>%.4f</td><td>%.4f</td><td>%.4f</td></tr>", s.strategy.rawValue, s.fps,
                           s.buildMs, s.flicker.meanAddedChange, s.flicker.p99AddedChange, s.flicker.maxAddedChange)
        }
        html += "</table>"
    }
    if let e = r.export {
        html += "<p><a href=\"\(e.file)\">\(esc(e.file))</a></p><video controls preload=\"metadata\" src=\"\(e.file)\"></video>"
    }
    return html + "</section>"
}

func page(_ reports: [VideoReport], extra: String, strategy: FrameRenderer.LUTStrategy) -> String {
    """
    <!doctype html>
    <html lang="ru"><head><meta charset="utf-8"><title>video-bench</title>
    <style>
    :root { color-scheme: light; --surface:#fff; --text:#191919; --text2:#666; --grid:#e6e6e6;
      --s-red:#ec4647; --s-green:#008a17; --s-blue:#257de0; --s-violet:#6a4ce2; --s-orange:#f47230; --s-aqua:#00b894; }
    @media (prefers-color-scheme: dark) { :root { color-scheme: dark; --surface:#191919; --text:#efefef; --text2:#9c9c9c; --grid:#333;
      --s-red:#eb6263; --s-green:#0aac23; --s-blue:#338ced; --s-violet:#9887ef; --s-orange:#e76624; --s-aqua:#00a888; } }
    body { font: 14px -apple-system, system-ui, sans-serif; background: var(--surface); color: var(--text); margin: 24px; max-width: 1400px; }
    h2 { margin-top: 40px; border-top: 1px solid var(--grid); padding-top: 16px; }
    .meta, small { color: var(--text2); }
    .frames { display: flex; flex-wrap: wrap; gap: 16px; }
    .frames figure { margin: 0; }
    .pair { display: flex; gap: 2px; } .pair img { height: 360px; } .cap { display: flex; justify-content: space-around; color: var(--text2); }
    figure figcaption { font-weight: 600; margin-bottom: 4px; }
    .chart { width: 100%; max-width: 900px; display: block; }
    .chart .grid { stroke: var(--grid); stroke-width: 1; } .chart .axis { fill: var(--text2); font-size: 11px; }
    .chart .label { fill: var(--text); font-size: 12px; } .chart .cut { stroke: var(--text2); stroke-dasharray: 4 3; stroke-width: 1.5; }
    .legend { display: flex; gap: 14px; color: var(--text2); font-size: 12px; margin: 4px 0; }
    .key i { display: inline-block; width: 14px; height: 3px; border-radius: 2px; vertical-align: middle; margin-right: 5px; }
    .key i.cutkey { border-top: 2px dashed var(--text2); height: 0; }
    table { border-collapse: collapse; margin: 12px 0; } td, th { border: 1px solid var(--grid); padding: 4px 8px; text-align: left; }
    video { max-height: 480px; }
    </style></head><body>
    <h1>video-bench</h1>
    <p class="meta">Стратегия LUT: \(strategy.rawValue). Кадры «до | после» — композиция превью (1080 по короткой стороне);
    график — таймлайн `VideoTimeline` (точки — анализ ключевого кадра до сглаживания); мерцание — средние каналы
    каждого кадра (см. `FlickerMetrics`). Замеры на Mac — ориентир, iPhone 12 — этап 7.</p>
    \(extra)
    \(reports.map { section($0, strategy: strategy) }.joined(separator: "\n"))
    </body></html>
    """
}

// MARK: - main

setvbuf(stdout, nil, _IOLBF, 0)
let options = parse()
guard let input = options.input else { fail(usage) }
try FileManager.default.createDirectory(at: options.output, withIntermediateDirectories: true)
let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
let files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: [.fileSizeKey])
    .filter { videoExtensions.contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
guard !files.isEmpty else { fail("в \(input.path) нет видео (mp4, mov, m4v)") }

if options.leakCheck > 0 {
    // Утечки: тот же ролик N раз; после прогрева footprint не должен расти (порог ≤ 2 МБ на проход).
    let file = files[0]
    print("▶︎ проверка памяти: \(file.lastPathComponent), \(options.leakCheck) × (анализ + экспорт)")
    try? FileManager.default.createDirectory(at: options.output, withIntermediateDirectories: true)
    let destination = options.output.appendingPathComponent("leak-check.\(file.pathExtension.lowercased() == "mov" ? "mov" : "mp4")")
    var footprints: [Double] = []
    for i in 1...options.leakCheck {
        let started = ProcessInfo.processInfo.systemUptime
        do {
            let asset = AVURLAsset(url: file)
            let timeline = try await VideoAnalyzer().analyze(asset: asset)
            let state = VideoRenderState(timeline: timeline)
            try? FileManager.default.removeItem(at: destination)
            _ = try await VideoExporter().export(asset: asset, state: state, to: destination, fileType: VideoExporter.fileType(for: file))
        }
        try? FileManager.default.removeItem(at: destination)
        let mb = Double(MemorySampler.footprint()) / 1_048_576
        footprints.append(mb)
        print(String(format: "  проход %d: %.1f с, footprint %.0f МБ", i, ProcessInfo.processInfo.systemUptime - started, mb))
    }
    if footprints.count >= 3 {
        let growth = (footprints.last! - footprints[1]) / Double(footprints.count - 2)
        print(String(format: "  рост после прогрева: %.2f МБ на проход (порог ≤ 2)", growth))
    }
    exit(0)
}

var reports: [VideoReport] = []
for file in files {
    do {
        reports.append(try await process(file, options: options))
    } catch {
        print("  ошибка: \(error)")
    }
}

var extra = ""
if options.loopSeconds > 0 {
    // Самый длинный ролик, зацикленный до N секунд.
    var longest = files[0], longestDuration = 0.0
    for f in files {
        let d = try await AVURLAsset(url: f).load(.duration).seconds
        if d > longestDuration { longest = f; longestDuration = d }
    }
    print("▶︎ зацикленный \(longest.lastPathComponent) до \(Int(options.loopSeconds)) с")
    let asset = try await loopedAsset(from: longest, seconds: options.loopSeconds)
    let (timeline, aSeconds, aPeak) = try await measure { try await VideoAnalyzer().analyze(asset: asset) }
    print(String(format: "  анализ: %.2f с, пик памяти %.0f МБ", aSeconds, aPeak))
    let state = VideoRenderState(timeline: timeline)
    let destination = options.output.appendingPathComponent("loop\(Int(options.loopSeconds))-corrected.mp4")
    let (r, _, ePeak) = try await measure {
        try await VideoExporter(renderer: FrameRenderer(lutStrategy: options.strategy)).export(asset: asset, state: state, to: destination)
    }
    print(String(format: "  экспорт: %.1f с, %.1f кадр/с, пик памяти %.0f МБ", r.seconds, Double(r.frames) / r.seconds, ePeak))
    extra = String(format: "<p><b>Зацикленный ролик %d с</b> (из %@, только замер скорости): анализ %.1f с, экспорт 4K %.1f с (%.1f кадр/с, %.2f× реального времени), пик памяти %.0f МБ.</p>",
                   Int(options.loopSeconds), longest.lastPathComponent, aSeconds, r.seconds, Double(r.frames) / r.seconds,
                   options.loopSeconds / r.seconds, max(aPeak, ePeak))
}

let indexURL = options.output.appendingPathComponent("index.html")
try page(reports, extra: extra, strategy: options.strategy).write(to: indexURL, atomically: true, encoding: .utf8)
print("→ \(indexURL.path)")
