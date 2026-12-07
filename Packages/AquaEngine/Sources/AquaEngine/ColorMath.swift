import CoreGraphics
import simd

/// Базовая колориметрия движка.
///
/// Вся цветовая математика идёт в основных цветах **Display P3** (белая точка D65, кривая sRGB):
/// HEIC и JPEG с iPhone помечены P3, и бирюза воды лежит вне охвата sRGB — в sRGB красный
/// канал у неё отрицательный и при обрезке теряется. sRGB-вход целиком помещается в P3.
/// «Линейный» — линейный P3, «encoded» — P3 с кривой sRGB.
enum ColorMath {
    /// Пространство статистики и LUT.
    static let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    static let encodedSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    /// Яркость Y для линейного Display P3.
    static let lumaWeights = SIMD3<Float>(0.228_974_6, 0.691_738_5, 0.079_286_9)

    @inline(__always)
    static func decode(_ v: Float) -> Float {
        v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func encode(_ v: Float) -> Float {
        v <= 0.003_130_8 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    @inline(__always)
    static func decode(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(decode(c.x), decode(c.y), decode(c.z))
    }

    @inline(__always)
    static func encode(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(encode(c.x), encode(c.y), encode(c.z))
    }

    @inline(__always)
    static func luminance(_ linear: SIMD3<Float>) -> Float {
        simd_dot(linear, lumaWeights)
    }

    @inline(__always)
    static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = simd_clamp((x - e0) / (e1 - e0), 0, 1)
        return t * t * (3 - 2 * t)
    }

    /// Оттенок HSV в градусах 0..<360 для encoded RGB.
    @inline(__always)
    static func hue(_ c: SIMD3<Float>) -> Float {
        let mx = c.max(), mn = c.min()
        let d = mx - mn
        guard d > 1e-6 else { return 0 }
        var h: Float
        if mx == c.x {
            h = (c.y - c.z) / d
        } else if mx == c.y {
            h = 2 + (c.z - c.x) / d
        } else {
            h = 4 + (c.x - c.y) / d
        }
        h *= 60
        return h < 0 ? h + 360 : h
    }

    /// Вес «тёплого светлого» тона: кожа и песок. Оттенок HSV около 25° (от красноватой
    /// кожи до песка) и достаточно светлый. Используется защитой кожи и песка
    /// в Color Correction и в Saturation выше 1.50.
    @inline(__always)
    static func warmToneWeight(encoded c: SIMD3<Float>) -> Float {
        let h = hue(c)
        var dist = abs(h - 25)
        if dist > 180 { dist = 360 - dist }
        let hueWeight = 1 - smoothstep(17, 30, dist)
        return hueWeight * smoothstep(0.30, 0.55, c.max())
    }

    /// Поворот оттенка вокруг серой оси (1,1,1) в encoded RGB. +120° переводит красный в зелёный.
    static func hueRotation(degrees: Float) -> simd_float3x3 {
        let a = degrees * .pi / 180
        let c = cos(a), s = sin(a)
        let k = (1 - c) / 3
        let q = s / sqrt(3)
        // Столбцы матрицы: вклад входных R, G, B.
        return simd_float3x3(columns: (
            SIMD3(c + k, k + q, k - q),
            SIMD3(k - q, c + k, k + q),
            SIMD3(k + q, k - q, c + k)
        ))
    }
}
