import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Линейное RGB-изображение, строки сверху вниз.
public struct LinearImage: @unchecked Sendable {
    public var width: Int
    public var height: Int
    public var pixels: [SIMD3<Double>]
    /// Основные цвета пикселей (кривая при записи — sRGB): sRGB или Display P3.
    public var colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    public init(width: Int, height: Int, fill: SIMD3<Double> = .zero) {
        self.width = width
        self.height = height
        pixels = Array(repeating: fill, count: width * height)
    }

    public subscript(x: Int, y: Int) -> SIMD3<Double> {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    /// 8-битный sRGB `CGImage` с гауссовым шумом `noise` (в encoded единицах), как у JPEG с камеры.
    public func cgImage(noise: Double = 0, seed: UInt64 = 1) -> CGImage {
        var rng = SplitMix64(seed: seed)
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            for c in 0..<3 {
                var v = ColorScience.encode(max(pixels[i][c], 0))
                if noise > 0 { v += noise * rng.nextGaussian() }
                bytes[i * 4 + c] = UInt8(min(max(v * 255, 0), 255).rounded())
            }
        }
        return Self.makeCGImage(bytes: bytes, width: width, height: height, colorSpace: colorSpace)
    }

    public static func makeCGImage(bytes: [UInt8], width: Int, height: Int,
                                   colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> CGImage {
        let data = Data(bytes) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

/// Детерминированный генератор для шума.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    public mutating func nextUniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    public mutating func nextGaussian() -> Double {
        let u1 = max(nextUniform(), 1e-12), u2 = nextUniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// ColorChecker 24: публичные sRGB-значения патчей (D65), по строкам слева направо.
public enum ColorChecker {
    public static let patches: [(name: String, sRGB: SIMD3<Double>)] = [
        ("dark skin", [115, 82, 68]), ("light skin", [194, 150, 130]), ("blue sky", [98, 122, 157]),
        ("foliage", [87, 108, 67]), ("blue flower", [133, 128, 177]), ("bluish green", [103, 189, 170]),
        ("orange", [214, 126, 44]), ("purplish blue", [80, 91, 166]), ("moderate red", [193, 90, 99]),
        ("purple", [94, 60, 108]), ("yellow green", [157, 188, 64]), ("orange yellow", [224, 163, 46]),
        ("blue", [56, 61, 150]), ("green", [70, 148, 73]), ("red", [175, 54, 60]),
        ("yellow", [231, 199, 31]), ("magenta", [187, 86, 149]), ("cyan", [8, 133, 161]),
        ("white", [243, 243, 242]), ("neutral 8", [200, 200, 200]), ("neutral 6.5", [160, 160, 160]),
        ("neutral 5", [122, 122, 121]), ("neutral 3.5", [85, 85, 85]), ("black", [52, 52, 52]),
    ].map { ($0.0, $0.1 / 255) }

    public static let neutralIndices = 18..<24
    public static let skinIndices = [0, 1]
}

/// Область для измерения: пиксельный прямоугольник (сверху вниз) и эталонный sRGB.
public struct Region: Sendable {
    public var name: String
    public var rect: CGRect
    public var reference: SIMD3<Double>
}

/// Синтетическая сцена: «сухой» кадр, относительная дистанция по пикселям и области для замеров.
public struct SyntheticScene: Sendable {
    public var name: String
    public var image: LinearImage
    /// Дистанция до объекта в долях дистанции типа воды; `.infinity` — толща воды без объекта.
    public var distance: [Double]
    public var regions: [Region]

    /// ColorChecker 24 на темно-сером фоне, весь на одной дистанции.
    public static func colorChecker(width: Int = 600, height: Int = 400) -> SyntheticScene {
        let background = SIMD3<Double>(repeating: ColorScience.decode(25.0 / 255))
        var image = LinearImage(width: width, height: height, fill: background)
        var regions: [Region] = []
        let margin = Double(width) * 0.03
        let cellW = (Double(width) - 2 * margin) / 6, cellH = (Double(height) - 2 * margin) / 4
        for (i, patch) in ColorChecker.patches.enumerated() {
            let col = i % 6, row = i / 6
            let rect = CGRect(x: margin + Double(col) * cellW, y: margin + Double(row) * cellH, width: cellW, height: cellH)
                .insetBy(dx: cellW * 0.08, dy: cellH * 0.08)
            let linear = SIMD3(ColorScience.decode(patch.sRGB.x), ColorScience.decode(patch.sRGB.y), ColorScience.decode(patch.sRGB.z))
            fill(&image, rect: rect, color: linear)
            regions.append(Region(name: patch.name, rect: rect.insetBy(dx: rect.width * 0.3, dy: rect.height * 0.3), reference: patch.sRGB))
        }
        return SyntheticScene(name: "checker", image: image, distance: Array(repeating: 1, count: width * height), regions: regions)
    }

    /// «Дно»: вверху толща воды с градиентом, внизу песок, на нём кожа (светлая и тёмная),
    /// белая табличка, черный предмет и цветные «кораллы».
    public static func seabed(width: Int = 900, height: Int = 600) -> SyntheticScene {
        var image = LinearImage(width: width, height: height)
        var distance = [Double](repeating: .infinity, count: width * height)
        let horizon = 0.45
        let sand = SIMD3<Double>(214, 196, 160) / 255
        let sandLinear = SIMD3(ColorScience.decode(sand.x), ColorScience.decode(sand.y), ColorScience.decode(sand.z))
        for y in 0..<height {
            let fy = Double(y) / Double(height)
            for x in 0..<width {
                let i = y * width + x
                if fy >= horizon {
                    let fx = Double(x) / Double(width)
                    let texture = 0.9 + 0.1 * sin(fx * 70 + sin(fy * 40) * 3) * sin(fy * 90)
                    image.pixels[i] = sandLinear * texture
                    distance[i] = 1.6 - (fy - horizon) / (1 - horizon) * 1.0
                } else {
                    // Множитель яркости толщи воды: светлее у поверхности.
                    image.pixels[i] = SIMD3(repeating: 1.25 - 0.4 * fy / horizon)
                }
            }
        }
        var regions: [Region] = [Region(
            name: "sand",
            rect: CGRect(x: Double(width) * 0.05, y: Double(height) * 0.52, width: Double(width) * 0.12, height: Double(height) * 0.08),
            reference: sand * 0.95)]
        func add(_ name: String, _ sRGB: SIMD3<Double>, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, oval: Bool = true) {
            let linear = SIMD3(ColorScience.decode(sRGB.x / 255), ColorScience.decode(sRGB.y / 255), ColorScience.decode(sRGB.z / 255))
            let rect = CGRect(x: (cx - rx) * Double(width), y: (cy - ry) * Double(height), width: 2 * rx * Double(width), height: 2 * ry * Double(height))
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let dx = (Double(x) + 0.5 - rect.midX) / (rect.width / 2), dy = (Double(y) + 0.5 - rect.midY) / (rect.height / 2)
                    if oval && dx * dx + dy * dy > 1 { continue }
                    image[x, y] = linear
                    distance[y * width + x] = 0.7
                }
            }
            regions.append(Region(name: name, rect: rect.insetBy(dx: rect.width * 0.3, dy: rect.height * 0.3), reference: sRGB / 255))
        }
        add("light skin", [194, 150, 130], 0.30, 0.72, 0.07, 0.10)
        add("dark skin", [115, 82, 68], 0.48, 0.76, 0.06, 0.09)
        add("white slate", [243, 243, 242], 0.66, 0.89, 0.05, 0.05, oval: false)
        add("black", [30, 30, 30], 0.90, 0.60, 0.04, 0.035, oval: false)
        add("orange coral", [214, 126, 44], 0.75, 0.68, 0.05, 0.07)
        add("red coral", [175, 54, 60], 0.88, 0.82, 0.05, 0.07)
        add("purple coral", [94, 60, 108], 0.12, 0.85, 0.05, 0.07)
        add("green algae", [70, 148, 73], 0.56, 0.58, 0.04, 0.05)
        return SyntheticScene(name: "seabed", image: image, distance: distance, regions: regions)
    }

    static func fill(_ image: inout LinearImage, rect: CGRect, color: SIMD3<Double>) {
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) { image[x, y] = color }
        }
    }

    /// Масштабированная копия (ближайший сосед) — для замеров на 12 МП.
    public func resized(width: Int, height: Int) -> SyntheticScene {
        var image = LinearImage(width: width, height: height)
        var dist = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            let sy = y * self.image.height / height
            for x in 0..<width {
                let sx = x * self.image.width / width
                image[x, y] = self.image[sx, sy]
                dist[y * width + x] = distance[sy * self.image.width + sx]
            }
        }
        let sx = Double(width) / Double(self.image.width), sy = Double(height) / Double(self.image.height)
        let regions = self.regions.map {
            Region(name: $0.name, rect: CGRect(x: $0.rect.minX * sx, y: $0.rect.minY * sy, width: $0.rect.width * sx, height: $0.rect.height * sy), reference: $0.reference)
        }
        return SyntheticScene(name: name, image: image, distance: dist, regions: regions)
    }
}

/// Модель воды: `I = J·exp(−β·d) + B·(1 − exp(−β·d))` по каналам (ослабление + обратное рассеяние).
/// Коэффициенты эффективные (учитывают и путь света сверху), подобраны так, чтобы кадры
/// выглядели как типичные подводные снимки без вспышки.
///
/// Каналы — линейный Display P3, кадр помечается P3, как JPEG/HEIC с iPhone. Ослабление в воде
/// спектральное; поканальная модель точнее в более широком («заострённом») базисе, чем sRGB.
public enum WaterType: String, CaseIterable, Sendable {
    /// Мелкая тропическая вода, ≈ 5 м.
    case tropical
    /// Глубина ≈ 20 м: красного почти нет.
    case deep
    /// Зелёная мутная вода: синий тоже ослаблен, сильная зелёная вуаль.
    case green

    public var beta: SIMD3<Double> {
        switch self {
        case .tropical: [0.40, 0.065, 0.045]
        case .deep: [0.15, 0.035, 0.025]
        case .green: [0.33, 0.09, 0.25]
        }
    }

    /// Дистанция, м.
    public var distance: Double {
        switch self {
        case .tropical: 5
        case .deep: 20
        case .green: 5
        }
    }

    /// Цвет толщи воды (линейный).
    public var backscatter: SIMD3<Double> {
        switch self {
        case .tropical: [0.02, 0.17, 0.27]
        case .deep: [0.01, 0.12, 0.20]
        case .green: [0.04, 0.22, 0.10]
        }
    }

    /// Освещенность объекта (свет слабее на глубине).
    public var illumination: Double {
        switch self {
        case .tropical: 1
        case .deep: 0.8
        case .green: 0.9
        }
    }

    public func apply(to scene: SyntheticScene) -> LinearImage {
        var out = scene.image
        out.colorSpace = CGColorSpace(name: CGColorSpace.displayP3)!
        for i in out.pixels.indices {
            let d = scene.distance[i]
            if d.isInfinite {
                // Толща воды: в `image` лежит множитель яркости.
                out.pixels[i] = backscatter * scene.image.pixels[i].x
            } else {
                let t = SIMD3(exp(-beta.x * distance * d), exp(-beta.y * distance * d), exp(-beta.z * distance * d))
                let p3 = Self.sRGBToP3(scene.image.pixels[i])
                out.pixels[i] = p3 * illumination * t + backscatter * (SIMD3(repeating: 1) - t)
            }
        }
        return out
    }

    /// Линейный sRGB → линейный Display P3 (D65).
    public static func sRGBToP3(_ c: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            0.822_462_1 * c.x + 0.177_538_0 * c.y,
            0.033_194_1 * c.x + 0.966_805_8 * c.y,
            0.017_082_7 * c.x + 0.072_397_4 * c.y + 0.910_519_9 * c.z)
    }
}

/// Отрисовка `CIImage` в 8-битный sRGB (или другое пространство) и замеры по областям.
public struct RenderedImage: Sendable {
    public var width: Int
    public var height: Int
    /// RGBA, строки сверху вниз.
    public var bytes: [UInt8]

    public static let context = CIContext(options: [.cacheIntermediates: false])

    public init(_ image: CIImage, context: CIContext = RenderedImage.context,
                colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) {
        let extent = image.extent
        let w = Int(extent.width), h = Int(extent.height)
        width = w
        height = h
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            context.render(image, toBitmap: raw.baseAddress!, rowBytes: w * 4, bounds: extent, format: .RGBA8,
                           colorSpace: colorSpace)
        }
        self.bytes = bytes
    }

    public func pixel(_ x: Int, _ y: Int) -> SIMD3<Double> {
        let i = (y * width + x) * 4
        return SIMD3(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / 255
    }

    /// Средний encoded sRGB по прямоугольнику (координаты сверху вниз).
    public func mean(in rect: CGRect) -> SIMD3<Double> {
        var sum = SIMD3<Double>.zero
        var count = 0.0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                sum += pixel(x, y)
                count += 1
            }
        }
        return sum / max(count, 1)
    }

    /// Доля пикселей, у которых хотя бы один канал ≥ 254.
    public var clippedFraction: Double {
        var clipped = 0
        for i in 0..<(width * height) where bytes[i * 4] >= 254 || bytes[i * 4 + 1] >= 254 || bytes[i * 4 + 2] >= 254 {
            clipped += 1
        }
        return Double(clipped) / Double(width * height)
    }
}

public enum ImageFiles {
    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.92) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
