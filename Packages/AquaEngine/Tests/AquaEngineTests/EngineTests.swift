import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import AquaEngine
import AquaEngineTestSupport

/// Тестовые кадры: серая шкала 0…255 и цветные патчи.
enum TestImages {
    /// 256×64: строки 0–31 — горизонтальная серая шкала, 32–63 — 8 цветных полос.
    static func rampBytes() -> [UInt8] {
        let colors: [[UInt8]] = [
            [200, 60, 50], [60, 180, 70], [50, 80, 200], [194, 150, 130],
            [240, 220, 120], [30, 120, 140], [150, 150, 150], [130, 150, 194],
        ]
        var bytes = [UInt8](repeating: 255, count: 256 * 64 * 4)
        for y in 0..<64 {
            for x in 0..<256 {
                let i = (y * 256 + x) * 4
                let c: [UInt8] = y < 32 ? [UInt8(x), UInt8(x), UInt8(x)] : colors[x / 32]
                bytes[i] = c[0]; bytes[i + 1] = c[1]; bytes[i + 2] = c[2]
            }
        }
        return bytes
    }

    static func ramp() -> CIImage {
        CIImage(cgImage: LinearImage.makeCGImage(bytes: rampBytes(), width: 256, height: 64))
    }

    /// Средний encoded-уровень серой шкалы в столбцах `xs` (строки 4–27).
    static func gray(_ r: RenderedImage, _ xs: Range<Int>) -> Double {
        let m = r.mean(in: CGRect(x: xs.lowerBound, y: 4, width: xs.count, height: 24))
        return (m.x + m.y + m.z) / 3
    }

    static func color(_ r: RenderedImage, _ index: Int) -> SIMD3<Double> {
        r.mean(in: CGRect(x: index * 32 + 4, y: 36, width: 24, height: 24))
    }

    static func render(_ params: Params, _ image: CIImage = ramp(), analysis: Analysis = .identity) -> RenderedImage {
        RenderedImage(Pipeline().apply(params, analysis: analysis, to: image))
    }

    static let someAnalysis = Analysis(
        offset: [0.02, 0.05, 0.06], redCompensation: 0.1, blueCompensation: 0.02, gains: [4, 1.5, 1.3],
        midSaturation: 0.2, localContrast: 0.4)
}

struct ColorCorrectionTests {
    @Test(arguments: [Analysis.identity, TestImages.someAnalysis])
    func zeroStrengthIsPixelExact(analysis: Analysis) {
        let source = TestImages.rampBytes()
        var params = Params()
        params[.colorCorrection] = 0
        let output = TestImages.render(params, analysis: analysis)
        #expect(output.bytes == source)
        #expect(Pipeline().apply(params, analysis: analysis, to: TestImages.ramp()).extent == CGRect(x: 0, y: 0, width: 256, height: 64))
    }

    @Test func strengthInterpolatesBetweenOriginalAndFull() {
        var half = Params(), full = Params()
        half[.colorCorrection] = 0.5
        full[.colorCorrection] = 1
        var analysis = TestImages.someAnalysis
        analysis.localContrast = 0
        let original = TestImages.color(RenderedImage(TestImages.ramp()), 5)
        let mid = TestImages.color(TestImages.render(half, analysis: analysis), 5)
        let end = TestImages.color(TestImages.render(full, analysis: analysis), 5)
        // Красный растёт монотонно от оригинала к полной коррекции, середина — примерно посередине (encoded).
        #expect(original.x < mid.x && mid.x < end.x)
        #expect(abs(mid.x - (original.x + end.x) / 2) < 0.02)
    }

    @Test func analysisRoundTripsThroughCodable() throws {
        let data = try JSONEncoder().encode(TestImages.someAnalysis)
        #expect(try JSONDecoder().decode(Analysis.self, from: data) == TestImages.someAnalysis)
    }

    /// Анализ полного кадра и его копии 512 px дают одни и те же `Params` (±0.02).
    @Test(arguments: WaterType.allCases)
    func analysisDoesNotDependOnResolution(water: WaterType) {
        let full = CIImage(cgImage: water.apply(to: .seabed().resized(width: 2400, height: 1600)).cgImage(noise: 0.004, seed: 3))
        let scale = 512.0 / 2400
        let small = full.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        let smallCG = RenderedImage.context.createCGImage(small, from: CGRect(x: 0, y: 0, width: 512, height: 341),
                                                          format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)!
        let a = Analyzer().analyze(full), b = Analyzer().analyze(CIImage(cgImage: smallCG))
        print("[resolution \(water.rawValue)] full \(a.analysis.gains) small \(b.analysis.gains) CC \(a.params[.colorCorrection])/\(b.params[.colorCorrection]) BP \(a.params[.blackPoint])/\(b.params[.blackPoint]) Sh \(a.params[.sharpness])/\(b.params[.sharpness]) water \(a.analysis.waterFraction)/\(b.analysis.waterFraction)")
        for tool in Tool.allCases {
            #expect(abs(a.params[tool] - b.params[tool]) <= 0.02, "\(tool): \(a.params[tool]) vs \(b.params[tool])")
        }
        let ratio = a.analysis.gains / b.analysis.gains
        #expect(abs(ratio.x - 1) < 0.03 && abs(ratio.y - 1) < 0.03 && abs(ratio.z - 1) < 0.03, "\(ratio)")
    }

    /// Кадр как `CGImage` и как `CVPixelBuffer` BGRA (как у видео) дают один результат.
    @Test func pixelBufferMatchesCGImage() throws {
        let scene = WaterType.tropical.apply(to: .seabed(width: 480, height: 320))
        let cg = scene.cgImage(noise: 0.004, seed: 5)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let rgba = RenderedImage(CIImage(cgImage: cg), colorSpace: p3).bytes
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 480, 320, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<320 {
            for x in 0..<480 {
                let s = (y * 480 + x) * 4, d = y * rowBytes + x * 4
                base[d] = rgba[s + 2]; base[d + 1] = rgba[s + 1]; base[d + 2] = rgba[s]; base[d + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let fromBuffer = CIImage(cvPixelBuffer: pb, options: [.colorSpace: p3])
        let fromImage = CIImage(cgImage: cg)

        let a = Analyzer().analyze(fromImage), b = Analyzer().analyze(fromBuffer)
        #expect(a.params == b.params)
        let outA = RenderedImage(Pipeline().apply(a.params, analysis: a.analysis, to: fromImage))
        let outB = RenderedImage(Pipeline().apply(a.params, analysis: a.analysis, to: fromBuffer))
        let maxDiff = zip(outA.bytes, outB.bytes).map { abs(Int($0) - Int($1)) }.max()!
        #expect(maxDiff <= 1)
    }

    /// Шейпер + LUT 33³ на GPU совпадают с прямой формулой на CPU (max ΔE2000 ≤ 2 на шкале и патчах).
    @Test func cubeMatchesDirectTransform() {
        var params = Params()
        params[.colorCorrection] = 1
        params[.contrast] = 1.4
        params[.shadows] = 0.5
        params[.saturation] = 1.3
        let analysis = Analysis(offset: [0.01, 0.04, 0.05], redCompensation: 0.05, gains: [3.5, 1.4, 1.3], midSaturation: 0.15)
        let transform = ColorTransform(params: params, analysis: analysis, includeCorrection: true, includeTone: true)
        // Движок считает в Display P3: вход помечен P3, выход читается в P3.
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let source = TestImages.rampBytes()
        let input = CIImage(cgImage: LinearImage.makeCGImage(bytes: source, width: 256, height: 64, colorSpace: p3))
        let output = RenderedImage(Pipeline().apply(params, analysis: analysis, to: input), colorSpace: p3)
        var maxDiff = 0.0
        for i in stride(from: 0, to: source.count, by: 4) {
            let input = SIMD3(Float(source[i]), Float(source[i + 1]), Float(source[i + 2])) / 255
            let expected = SIMD3<Double>(transform.apply(encoded: input))
            let got = SIMD3(Double(output.bytes[i]), Double(output.bytes[i + 1]), Double(output.bytes[i + 2])) / 255
            maxDiff = max(maxDiff, ColorScience.deltaE2000(ColorScience.lab(sRGB: expected), ColorScience.lab(sRGB: got)))
        }
        print("LUT на GPU: max ΔE2000 \(maxDiff)")
        #expect(maxDiff <= 2)
    }
}

struct ToolTests {
    let original = RenderedImage(TestImages.ramp())

    func with(_ tool: Tool, _ value: Double) -> RenderedImage {
        var params = Params()
        params[tool] = value
        return TestImages.render(params)
    }

    /// Среднее по серой шкале монотонно по значению инструмента.
    @Test(arguments: [
        (Tool.exposure, 1.0), (.brightness, 1.0), (.shadows, 1.0), (.highlights, 1.0), (.blackPoint, -1.0),
    ])
    func toolIsMonotonic(tool: Tool, direction: Double) {
        let steps = stride(from: tool.range.lowerBound, through: tool.range.upperBound, by: (tool.range.upperBound - tool.range.lowerBound) / 6)
        let levels = steps.map { TestImages.gray(with(tool, $0), 0..<256) * direction }
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 < $1 + 1e-9 }, "\(tool): \(levels)")
        #expect(levels.last! > levels.first!)
    }

    @Test func exposureBrightens() {
        #expect(TestImages.gray(with(.exposure, 1), 40..<200) > TestImages.gray(original, 40..<200) + 0.1)
        #expect(TestImages.gray(with(.exposure, -1), 40..<200) < TestImages.gray(original, 40..<200) - 0.1)
    }

    @Test func highlightsChangeOnlyLightTones() {
        for value in [-1.0, 1.0] {
            let out = with(.highlights, value)
            #expect(abs(TestImages.gray(out, 0..<100) - TestImages.gray(original, 0..<100)) < 1.0 / 255)
            let delta = TestImages.gray(out, 200..<256) - TestImages.gray(original, 200..<256)
            #expect(value < 0 ? delta < -0.05 : delta > 0.02)
        }
    }

    @Test func shadowsChangeOnlyDarkTones() {
        for value in [-1.0, 1.0] {
            let out = with(.shadows, value)
            #expect(abs(TestImages.gray(out, 170..<256) - TestImages.gray(original, 170..<256)) < 1.0 / 255)
            let delta = TestImages.gray(out, 20..<90) - TestImages.gray(original, 20..<90)
            #expect(value > 0 ? delta > 0.03 : delta < -0.03, "\(delta)")
        }
    }

    @Test func blackPointDarkensShadowsKeepsWhite() {
        let out = with(.blackPoint, 1)
        #expect(TestImages.gray(out, 20..<60) < TestImages.gray(original, 20..<60) - 0.05)
        #expect(abs(TestImages.gray(out, 250..<256) - TestImages.gray(original, 250..<256)) < 2.0 / 255)
    }

    @Test func contrastIsSCurveAroundMidGray() {
        let high = with(.contrast, 2), low = with(.contrast, 0.5)
        #expect(TestImages.gray(high, 20..<60) < TestImages.gray(original, 20..<60))
        #expect(TestImages.gray(high, 190..<230) > TestImages.gray(original, 190..<230))
        #expect(TestImages.gray(low, 20..<60) > TestImages.gray(original, 20..<60))
        #expect(abs(TestImages.gray(high, 116..<120) - TestImages.gray(original, 116..<120)) < 2.0 / 255)
    }

    @Test func brightnessKeepsBlackAndWhite() {
        let out = with(.brightness, 1)
        #expect(TestImages.gray(out, 100..<150) > TestImages.gray(original, 100..<150) + 0.1)
        #expect(out.pixel(0, 10) == original.pixel(0, 10))
        #expect(out.pixel(255, 10) == original.pixel(255, 10))
    }

    @Test func hueRotatesRedTowardGreen() {
        let out = TestImages.color(with(.hue, 120), 0)
        #expect(out.y > out.x && out.y > out.z)
    }

    @Test func zeroSaturationIsGrayscale() {
        let out = with(.saturation, 0)
        for i in 0..<8 {
            let c = TestImages.color(out, i)
            #expect(abs(c.x - c.y) < 1.5 / 255 && abs(c.y - c.z) < 1.5 / 255, "\(i): \(c)")
        }
    }

    @Test func highSaturationProtectsSkin() {
        let out = with(.saturation, 2)
        func s(_ c: SIMD3<Double>) -> Double { (c.max() - c.min()) / c.max() }
        let skinBefore = s(TestImages.color(original, 3)), skinAfter = s(TestImages.color(out, 3))
        let blueBefore = s(TestImages.color(original, 7)), blueAfter = s(TestImages.color(out, 7))
        // Кожа насыщается заметно меньше, чем синий той же насыщенности.
        #expect(skinAfter / skinBefore < blueAfter / blueBefore)
    }

    @Test func sharpnessIncreasesEdgeContrast() {
        // Радиус — доля кадра, поэтому берём кадр 4000 px: радиус ≈ 2.4 px.
        let image = TestImages.ramp().samplingNearest().transformed(by: CGAffineTransform(scaleX: 16, y: 16))
            .cropped(to: CGRect(x: 0, y: 0, width: 4096, height: 1024))
        var params = Params()
        params[.sharpness] = 2
        let out = TestImages.render(params, image)
        let before = RenderedImage(image)
        // Граница между полосами 0 и 1 (x = 512): по краям перепад растёт.
        let y = 768
        #expect(abs(out.pixel(510, y).x - out.pixel(513, y).x) > abs(before.pixel(510, y).x - before.pixel(513, y).x) + 0.02)
        // Вдали от границы плоская заливка не меняется.
        #expect(abs(out.pixel(256, y).x - before.pixel(256, y).x) < 1.5 / 255)
    }

    @Test func vignetteDarkensCornersOnly() {
        let flat = CIImage(color: CIColor(red: 0.6, green: 0.6, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let before = RenderedImage(flat)
        var params = Params()
        params[.vignette] = 1
        let out = TestImages.render(params, flat)
        #expect(abs(out.pixel(200, 150).x - before.pixel(200, 150).x) < 1.5 / 255)
        #expect(out.pixel(2, 2).x < before.pixel(2, 2).x - 0.1)
        #expect(out.pixel(397, 297).x < before.pixel(397, 297).x - 0.1)
    }
}
