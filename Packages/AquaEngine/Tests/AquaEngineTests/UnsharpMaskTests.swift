import CoreImage
import Testing
@testable import AquaEngine
import AquaEngineTestSupport

/// Локальный контраст с размытием на уменьшенной копии (этап 2) ≈ `CIUnsharpMask` того же радиуса.
/// Порог: средняя разница ≤ 0.5/255, p99 ≤ 2/255 (8-битный sRGB).
struct UnsharpMaskTests {
    @Test(arguments: [(1200, 0.3), (3000, 0.45)])
    func reducedBlurMatchesUnsharpMask(width: Int, amount: Double) {
        let scene = SyntheticScene.seabed(width: width, height: width * 2 / 3)
        let image = CIImage(cgImage: WaterType.tropical.apply(to: scene).cgImage(noise: 0.004))
        let radius = Double(width) * Pipeline.localContrastRadius
        let reference = CIFilter(name: "CIUnsharpMask", parameters: [
            kCIInputImageKey: image.clampedToExtent(), kCIInputRadiusKey: radius, kCIInputIntensityKey: amount,
        ])!.outputImage!.cropped(to: image.extent)
        let fast = Pipeline.unsharpMask(image, amount: amount, radius: radius)
        let a = RenderedImage(reference), b = RenderedImage(fast)
        var sum = 0, histogram = [Int](repeating: 0, count: 256)
        for i in 0..<(a.width * a.height) {
            for c in 0..<3 {
                let d = abs(Int(a.bytes[i * 4 + c]) - Int(b.bytes[i * 4 + c]))
                sum += d
                histogram[d] += 1
            }
        }
        let count = a.width * a.height * 3
        var cumulative = 0, p99 = 0
        for (d, n) in histogram.enumerated() { cumulative += n; if Double(cumulative) >= 0.99 * Double(count) { p99 = d; break } }
        let mean = Double(sum) / Double(count)
        print("unsharp \(width): средняя \(mean), p99 \(p99)")
        #expect(mean <= 0.5)
        #expect(p99 <= 2)
    }
}
