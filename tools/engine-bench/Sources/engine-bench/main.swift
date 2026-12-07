import AquaEngine
import AquaEngineTestSupport
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

let usage = """
engine-bench — Magic Wand на папке кадров → index.html «до | после».

Использование:
  engine-bench <папка> [-o <папка вывода>] [--strength 0…1] [--long-side N] [--set tool=value]...
  engine-bench --make-synthetic <папка>

  -o, --output     куда писать (по умолчанию build/bench)
  --strength       переопределить Color Correction после Magic Wand
  --long-side      длинная сторона рендера в px (по умолчанию — исходный размер)
  --set            переопределить инструмент, например --set saturation=1.2 (имена: \(Tool.allCases.map(\.rawValue).joined(separator: ", ")))
  --compare        папка прошлого прогона (с index.html): третья колонка «до | прошлый | после»
  --make-synthetic сгенерировать синтетические «подводные» кадры (ColorChecker и «дно» × 3 типа воды, плюс 12 МП)

Форматы: JPEG, HEIC/HEIF, PNG, TIFF, DNG и другие RAW (через CIRAWFilter).
"""

struct Options {
    var input: URL?
    var output = URL(fileURLWithPath: "build/bench")
    var strength: Double?
    var longSide: Int?
    var overrides: [(Tool, Double)] = []
    var synthetic: URL?
    var compare: URL?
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
    var options = Options()
    var args = CommandLine.arguments.dropFirst().makeIterator()
    while let arg = args.next() {
        switch arg {
        case "-h", "--help": print(usage); exit(0)
        case "-o", "--output": options.output = URL(fileURLWithPath: required(args.next(), "нет значения -o"))
        case "--strength": options.strength = required(Double(args.next() ?? ""), "--strength: нужно число")
        case "--long-side": options.longSide = required(Int(args.next() ?? ""), "--long-side: нужно целое")
        case "--compare": options.compare = URL(fileURLWithPath: required(args.next(), "нет папки --compare"))
        case "--make-synthetic": options.synthetic = URL(fileURLWithPath: required(args.next(), "нет папки"))
        case "--set":
            let pair = required(args.next(), "--set: нужно tool=value").split(separator: "=")
            guard pair.count == 2, let tool = Tool(rawValue: String(pair[0])), let value = Double(pair[1]) else {
                fail("--set: ожидается tool=value, tool из: \(Tool.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            options.overrides.append((tool, value))
        default:
            if arg.hasPrefix("-") { fail("неизвестный флаг \(arg)\n\n\(usage)") }
            options.input = URL(fileURLWithPath: arg)
        }
    }
    return options
}

// MARK: - Синтетика

func makeSynthetic(into folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for water in WaterType.allCases {
        for scene in [SyntheticScene.colorChecker(width: 1200, height: 800), .seabed(width: 1500, height: 1000)] {
            let url = folder.appendingPathComponent("\(scene.name)-\(water.rawValue).jpg")
            try ImageFiles.writeJPEG(water.apply(to: scene).cgImage(noise: 0.004, seed: 11), to: url)
            print("  \(url.lastPathComponent)")
        }
    }
    let big = SyntheticScene.seabed().resized(width: 4000, height: 3000)
    let url = folder.appendingPathComponent("seabed-tropical-12mp.jpg")
    try ImageFiles.writeJPEG(WaterType.tropical.apply(to: big).cgImage(noise: 0.004, seed: 12), to: url)
    print("  \(url.lastPathComponent)")
}

// MARK: - Загрузка

let rawExtensions: Set<String> = ["dng", "cr2", "cr3", "nef", "arw", "orf", "rw2", "raf", "pef", "srw"]
let imageExtensions = Set(["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]).union(rawExtensions)

func load(_ url: URL) -> CIImage? {
    if rawExtensions.contains(url.pathExtension.lowercased()) {
        return CIRAWFilter(imageURL: url)?.outputImage
    }
    return CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
}

func scaled(_ image: CIImage, longSide: Int?) -> CIImage {
    let extent = image.extent
    var result = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    guard let longSide, CGFloat(longSide) < max(extent.width, extent.height) else { return result }
    let scale = CGFloat(longSide) / max(extent.width, extent.height)
    result = result.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
        kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0,
    ])
    return result.cropped(to: CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded()))
}

// MARK: - Прогон

struct Row {
    var name: String
    var before: String
    var previous: String?
    var after: String
    var size: CGSize
    var params: Params
    var analysis: Analysis
    var analysisMs: Double
    var renderMs: Double
}

let context = CIContext(options: [.cacheIntermediates: false])
/// Выход в Display P3: кадры с iPhone помечены P3, и в sRGB бирюза воды обрезалась бы ещё в «до».
let outputSpace = CGColorSpace(name: CGColorSpace.displayP3)!

func milliseconds(_ block: () throws -> Void) rethrows -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    try block()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
}

func writeJPEG(_ image: CIImage, to url: URL) throws {
    try context.writeJPEGRepresentation(of: image, to: url, colorSpace: outputSpace,
                                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.9])
}

func run(_ options: Options) throws {
    guard let input = options.input else { fail(usage) }
    let files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil)
        .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    guard !files.isEmpty else { fail("в \(input.path) нет кадров (\(imageExtensions.sorted().joined(separator: ", ")))") }
    let imagesDir = options.output.appendingPathComponent("images")
    try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

    // Прогрев: первый рендер компилирует ядра Core Image и искажает замер.
    let warm = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
    var warmParams = Params()
    warmParams[.colorCorrection] = 1
    warmParams[.sharpness] = 0.3
    _ = context.createCGImage(Pipeline().apply(warmParams, analysis: Analysis(gains: [2, 1, 1], localContrast: 0.3), to: warm), from: warm.extent)

    let previous = options.compare.map(previousResults) ?? [:]
    var rows: [Row] = []
    for (index, file) in files.enumerated() {
        guard let original = load(file) else {
            print("пропуск \(file.lastPathComponent): не читается")
            continue
        }
        let image = scaled(original, longSide: options.longSide)
        var result: MagicWandResult!
        let analysisMs = milliseconds { result = Analyzer().analyze(image) }
        var params = result.params
        if let strength = options.strength { params[.colorCorrection] = strength }
        for (tool, value) in options.overrides { params[tool] = value }

        // Рендер явно в буфер: `createCGImage` для больших кадров откладывает работу, и замер врёт.
        let width = Int(image.extent.width), height = Int(image.extent.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let renderMs = milliseconds {
            let output = Pipeline().apply(params, analysis: result.analysis, to: image)
            pixels.withUnsafeMutableBytes { raw in
                context.render(output, toBitmap: raw.baseAddress!, rowBytes: width * 4, bounds: image.extent,
                               format: .RGBA8, colorSpace: outputSpace)
            }
        }
        let rendered = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: outputSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        let stem = String(format: "%03d", index + 1)
        let beforeName = "images/\(stem)-before.jpg", afterName = "images/\(stem)-after.jpg"
        try writeJPEG(image, to: options.output.appendingPathComponent(beforeName))
        try writeJPEG(CIImage(cgImage: rendered!), to: options.output.appendingPathComponent(afterName))
        var previousName: String?
        if let source = previous[file.lastPathComponent] {
            previousName = "images/\(stem)-previous.jpg"
            let target = options.output.appendingPathComponent(previousName!)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: source, to: target)
        }
        rows.append(Row(name: file.lastPathComponent, before: beforeName, previous: previousName, after: afterName, size: image.extent.size,
                        params: params, analysis: result.analysis, analysisMs: analysisMs, renderMs: renderMs))
        print(String(format: "%@  %.0f×%.0f  анализ %.0f мс, рендер %.0f мс  %@", file.lastPathComponent,
                     image.extent.width, image.extent.height, analysisMs, renderMs, describe(params)))
    }
    let html = page(rows, options: options)
    let indexURL = options.output.appendingPathComponent("index.html")
    try html.write(to: indexURL, atomically: true, encoding: .utf8)
    print("\n\(indexURL.path)")
}

/// Прошлый прогон: имя кадра → его JPEG «после» (по index.html той папки).
func previousResults(_ folder: URL) -> [String: URL] {
    guard let html = try? String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8) else {
        fail("--compare: нет \(folder.path)/index.html")
    }
    var result: [String: URL] = [:]
    let regex = try! NSRegularExpression(pattern: #"data-id="([^"]+)"[\s\S]*?href="(images/[^"]+-after\.jpg)""#)
    for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
        guard let name = Range(match.range(at: 1), in: html), let path = Range(match.range(at: 2), in: html) else { continue }
        let unescaped = String(html[name]).replacingOccurrences(of: "&amp;", with: "&")
        result[unescaped] = folder.appendingPathComponent(String(html[path]))
    }
    return result
}

// MARK: - HTML

func describe(_ params: Params) -> String {
    Pipeline.order.filter { params[$0] != $0.defaultValue }
        .map { String(format: "%@ %.2f", $0.rawValue, params[$0]) }
        .joined(separator: ", ")
}

func f3(_ v: SIMD3<Double>, _ digits: Int = 3) -> String {
    "(" + [v.x, v.y, v.z].map { String(format: "%.\(digits)f", $0) }.joined(separator: ", ") + ")"
}

func escape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
}

func page(_ rows: [Row], options: Options) -> String {
    var flags: [String] = []
    if let s = options.strength { flags.append("--strength \(s)") }
    if let l = options.longSide { flags.append("--long-side \(l)") }
    if let c = options.compare { flags.append("--compare \(c.lastPathComponent)") }
    let previousLabel = options.compare?.lastPathComponent ?? "прошлый"
    let columns = rows.contains { $0.previous != nil } ? 3 : 2
    flags += options.overrides.map { "--set \($0.0.rawValue)=\($0.1)" }
    let items = rows.enumerated().map { i, row in
        let a = row.analysis
        return """
        <section data-id="\(escape(row.name))">
          <h2>\(i + 1). \(escape(row.name)) <small>\(Int(row.size.width))×\(Int(row.size.height))</small></h2>
          <div class="pair" style="grid-template-columns: repeat(\(columns), 1fr)">
            <figure><a href="\(row.before)"><img src="\(row.before)" loading="lazy"></a><figcaption>до</figcaption></figure>
            \(row.previous.map { "<figure><a href=\"\($0)\"><img src=\"\($0)\" loading=\"lazy\"></a><figcaption>\(escape(previousLabel))</figcaption></figure>" } ?? "")
            <figure><a href="\(row.after)"><img src="\(row.after)" loading="lazy"></a><figcaption>после (текущий)</figcaption></figure>
          </div>
          <div class="meta">
            <div><b>Params:</b> \(escape(describe(row.params)))</div>
            <div><b>Analysis:</b> каст \(String(format: "%.2f", a.cast)), мутность \(String(format: "%.2f", a.haze)), вода \(String(format: "%.0f%%", a.waterFraction * 100)), разброс цвета \(String(format: "%.3f", a.chromaSpread)),
              усиления \(f3(a.gains, 2)), вуаль \(f3(a.offset)), компенсация R/B \(String(format: "%.3f / %.3f", a.redCompensation, a.blueCompensation)),
              лок. контраст \(String(format: "%.2f", a.localContrast)), насыщ. средних \(String(format: "%.2f", a.midSaturation)), средние \(f3(a.meanRGB))</div>
            <div><b>Время:</b> анализ \(String(format: "%.0f", row.analysisMs)) мс, рендер \(String(format: "%.0f", row.renderMs)) мс</div>
            <div class="verdict">
              <label><input type="radio" name="v\(i)" value="good"> естественно</label>
              <label><input type="radio" name="v\(i)" value="bad"> плохо</label>
              <input type="text" placeholder="комментарий">
            </div>
          </div>
        </section>
        """
    }.joined(separator: "\n")
    return """
    <!doctype html>
    <html lang="ru"><head><meta charset="utf-8"><title>engine-bench</title>
    <style>
      body { font: 14px -apple-system, sans-serif; margin: 24px; background: #111; color: #ddd; }
      h1 { font-size: 20px; } h2 { font-size: 15px; margin: 28px 0 8px; } small { color: #888; font-weight: normal; }
      .pair { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; }
      figure { margin: 0; } img { width: 100%; display: block; } figcaption { color: #888; font-size: 12px; }
      .meta { font-size: 12px; color: #aaa; line-height: 1.6; margin-top: 6px; }
      .verdict { margin-top: 4px; color: #ddd; } .verdict input[type=text] { width: 40%; background: #222; color: #ddd; border: 1px solid #444; }
      #summary { position: sticky; top: 0; background: #111; padding: 8px 0; border-bottom: 1px solid #333; }
      textarea { width: 100%; height: 80px; background: #222; color: #ddd; }
    </style></head><body>
    <h1>engine-bench · \(rows.count) кадров · \(escape(flags.joined(separator: " ")))</h1>
    <div id="summary">Естественно: <b id="good">0</b> из \(rows.count), плохо: <b id="bad">0</b>.
      Оценки хранятся в браузере (localStorage). <button id="export">Скопировать итог</button></div>
    \(items)
    <h2>Итог для агента</h2><textarea id="out" readonly></textarea>
    <script>
      const key = 'engine-bench:' + location.pathname;
      const state = JSON.parse(localStorage.getItem(key) || '{}');
      const sections = [...document.querySelectorAll('section')];
      function update() {
        let good = 0, bad = 0, lines = [];
        sections.forEach(s => {
          const id = s.dataset.id, v = state[id] || {};
          if (v.verdict === 'good') good++; if (v.verdict === 'bad') bad++;
          lines.push(`${id}: ${v.verdict || '—'}${v.note ? ' — ' + v.note : ''}`);
        });
        document.getElementById('good').textContent = good;
        document.getElementById('bad').textContent = bad;
        document.getElementById('out').value = lines.join('\\n');
        localStorage.setItem(key, JSON.stringify(state));
      }
      sections.forEach(s => {
        const id = s.dataset.id; state[id] = state[id] || {};
        s.querySelectorAll('input[type=radio]').forEach(r => {
          r.checked = state[id].verdict === r.value;
          r.onchange = () => { state[id].verdict = r.value; update(); };
        });
        const note = s.querySelector('input[type=text]');
        note.value = state[id].note || '';
        note.oninput = () => { state[id].note = note.value; update(); };
      });
      document.getElementById('export').onclick = () => navigator.clipboard.writeText(document.getElementById('out').value);
      update();
    </script>
    </body></html>
    """
}

// MARK: - main

let options = parse()
do {
    if let folder = options.synthetic {
        print("Синтетические кадры → \(folder.path)")
        try makeSynthetic(into: folder)
    } else {
        try run(options)
    }
} catch {
    fail("ошибка: \(error)")
}
