import CoreImage
import Foundation
import simd
import Testing
@testable import AquaEngine
import AquaEngineTestSupport

/// Интерполяция LUT 33³ (с шейпером) против прямой формулы на случайных цветах.
/// Ошибка меряется в ΔE2000 между точной формулой и LUT: в encoded-единицах она велика только
/// у каналов, прижатых к нулю в насыщенных цветах вне охвата, где глазу не видна.
/// Пороги: средний ΔE ≤ 0.3, 99-й перцентиль ≤ 1.5.
struct ColorCubeAccuracyTests {
    static func trilinear(_ lut: [Float], size: Int, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let p = simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1)) * Float(size - 1)
        let i0 = SIMD3<Int>(Int(min(p.x, Float(size - 2))), Int(min(p.y, Float(size - 2))), Int(min(p.z, Float(size - 2))))
        let f = p - SIMD3<Float>(Float(i0.x), Float(i0.y), Float(i0.z))
        var out = SIMD3<Float>(repeating: 0)
        for dz in 0...1 {
            for dy in 0...1 {
                for dx in 0...1 {
                    let w = (dx == 1 ? f.x : 1 - f.x) * (dy == 1 ? f.y : 1 - f.y) * (dz == 1 ? f.z : 1 - f.z)
                    let idx = (((i0.z + dz) * size + i0.y + dy) * size + i0.x + dx) * 4
                    out += w * SIMD3(lut[idx], lut[idx + 1], lut[idx + 2])
                }
            }
        }
        return out
    }

    @Test(arguments: WaterType.allCases)
    func cubeInterpolationError(water: WaterType) {
        let input = CIImage(cgImage: water.apply(to: .colorChecker()).cgImage(noise: 0.004, seed: 7))
        let result = Analyzer().analyze(input)
        var params = result.params
        params[.contrast] = 1.3
        params[.saturation] = 1.2
        let t = ColorTransform(params: params, analysis: result.analysis, includeCorrection: true, includeTone: true)
        let size = ColorCube.size
        let lut = ColorCube.data(for: t, size: size).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var rng = SplitMix64(seed: 1)
        var errors: [Float] = []
        // Цвета из реального диапазона кадра: под водой красный тёмный.
        for _ in 0..<50_000 {
            let lin = SIMD3(Float(rng.nextUniform()), Float(rng.nextUniform()), Float(rng.nextUniform()))
                * SIMD3<Float>(result.analysis.meanRGB * 4)
            let c = ColorMath.encode(simd_clamp(lin, SIMD3(repeating: 0), SIMD3(repeating: 1)))
            let shaped = ColorMath.encode(simd_clamp(ColorMath.decode(c) * t.shaperScale + t.shaperBias, SIMD3(repeating: 0), SIMD3(repeating: 1)))
            let a = SIMD3<Double>(Self.trilinear(lut, size: size, shaped)), b = SIMD3<Double>(t.apply(encoded: c))
            errors.append(Float(ColorScience.deltaE2000(ColorScience.lab(sRGB: a), ColorScience.lab(sRGB: b))))
        }
        errors.sort()
        let mean = errors.reduce(0, +) / Float(errors.count)
        let p99 = errors[errors.count * 99 / 100]
        print(String(format: "[LUT %@] ΔE2000 mean %.3f, p99 %.2f, max %.2f", water.rawValue, mean, p99, errors.last!))
        #expect(mean <= 0.3)
        #expect(p99 <= 1.5)
    }
}
