import CoreImage
import Foundation
import Testing
@testable import AquaEngine
import AquaEngineTestSupport

/// ColorChecker и «дно» под тремя типами воды → Magic Wand → ΔE2000 к эталону.
///
/// Пороги (записаны в docs/plan.md, этап 1):
/// - ColorChecker: средний ΔE2000 по 24 патчам после ≤ 7 (тропики), 8 (глубина), 7 (зелёная)
///   и не больше 45 % от «до»;
/// - «дно» (песок, кожа, табличка, кораллы на разной дистанции): ΔE2000 после ≤ 12 и ≤ 60 % от «до»;
/// - нейтральная шкала ColorChecker: средняя chroma C*ab ≤ 6, максимальная ≤ 9;
/// - кожа (light/dark skin на обеих сценах): ΔE2000 ≤ 14; «не оранжевая» — chroma не выше
///   эталона × 1.4 + 4 (эталон 18–22, оранжевая кожа — 35+); h_ab в 10…80° (санитарная рамка);
/// - клиппинг (любой канал ≥ 254) ≤ 0.5 % кадра.
struct SyntheticWaterTests {
    struct Measurement {
        var before: [Double]
        var after: [Double]
        var labsAfter: [ColorScience.Lab]
        var labsReference: [ColorScience.Lab]
        var clipped: Double
        var result: MagicWandResult
        var meanBefore: Double { before.reduce(0, +) / Double(before.count) }
        var meanAfter: Double { after.reduce(0, +) / Double(after.count) }
    }

    static let maxMeanDeltaE: [WaterType: Double] = [.tropical: 7, .deep: 8, .green: 7]

    static func measure(_ scene: SyntheticScene, _ water: WaterType) -> Measurement {
        let input = CIImage(cgImage: water.apply(to: scene).cgImage(noise: 0.004, seed: 7))
        let result = Analyzer().analyze(input)
        let output = RenderedImage(Pipeline().apply(result.params, analysis: result.analysis, to: input))
        let original = RenderedImage(input)
        var m = Measurement(before: [], after: [], labsAfter: [], labsReference: [], clipped: output.clippedFraction, result: result)
        for region in scene.regions {
            let ref = ColorScience.lab(sRGB: region.reference)
            let before = ColorScience.lab(sRGB: original.mean(in: region.rect))
            let after = ColorScience.lab(sRGB: output.mean(in: region.rect))
            m.before.append(ColorScience.deltaE2000(ref, before))
            m.after.append(ColorScience.deltaE2000(ref, after))
            m.labsAfter.append(after)
            m.labsReference.append(ref)
        }
        return m
    }

    static func report(_ name: String, _ m: Measurement) {
        print(String(format: "[%@] ΔE до %.2f → после %.2f, клиппинг %.3f%%, params CC %.2f BP %.2f Sh %.2f",
                     name, m.meanBefore, m.meanAfter, m.clipped * 100,
                     m.result.params[.colorCorrection], m.result.params[.blackPoint], m.result.params[.sharpness]))
        if ProcessInfo.processInfo.environment["AQUA_VERBOSE"] != nil {
            print("  analysis", m.result.analysis)
            for (i, (ref, out)) in zip(m.labsReference, m.labsAfter).enumerated() {
                print(String(format: "  %2d ΔE %5.1f  ref %@  out %@", i, m.after[i], ref.description, out.description))
            }
        }
    }

    @Test(arguments: WaterType.allCases)
    func colorCheckerDeltaEDrops(water: WaterType) {
        let m = Self.measure(.colorChecker(), water)
        Self.report("checker-\(water.rawValue)", m)
        #expect(m.meanAfter <= Self.maxMeanDeltaE[water]!)
        #expect(m.meanAfter <= m.meanBefore * 0.45)
    }

    @Test(arguments: WaterType.allCases)
    func seabedDeltaEDrops(water: WaterType) {
        let m = Self.measure(.seabed(), water)
        Self.report("seabed-\(water.rawValue)", m)
        #expect(m.meanAfter <= 12)
        #expect(m.meanAfter <= m.meanBefore * 0.6)
    }

    @Test(arguments: WaterType.allCases)
    func neutralScaleHasLittleColor(water: WaterType) {
        let m = Self.measure(.colorChecker(), water)
        let chroma = ColorChecker.neutralIndices.map { m.labsAfter[$0].chroma }
        print("[neutral-\(water.rawValue)] chroma", chroma.map { String(format: "%.1f", $0) })
        #expect(chroma.reduce(0, +) / Double(chroma.count) <= 6)
        #expect(chroma.max()! <= 9)
    }

    @Test(arguments: WaterType.allCases)
    func skinIsNotOrange(water: WaterType) {
        for scene in [SyntheticScene.colorChecker(), .seabed()] {
            let m = Self.measure(scene, water)
            Self.report("\(scene.name)-\(water.rawValue)", m)
            for (i, region) in scene.regions.enumerated() where region.name.hasSuffix("skin") {
                let out = m.labsAfter[i], ref = m.labsReference[i]
                print(String(format: "  [%@ %@] ΔE %.1f C %.1f (эталон %.1f) h %.0f (эталон %.0f)",
                             scene.name, region.name, m.after[i], out.chroma, ref.chroma, out.hue, ref.hue))
                #expect(m.after[i] <= 14, "\(scene.name) \(region.name)")
                #expect(out.chroma <= ref.chroma * 1.4 + 4, "\(scene.name) \(region.name)")
                #expect((10...80).contains(out.hue), "\(scene.name) \(region.name)")
            }
            #expect(m.clipped <= 0.005)
        }
    }
}
