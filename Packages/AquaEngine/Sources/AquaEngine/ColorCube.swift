import CoreImage
import Foundation

/// 3D LUT для `CIColorCubeWithColorSpace`, запечённый на CPU из `ColorTransform`.
/// При шаге Color Correction перед LUT стоит шейпер `CIColorMatrix` (вуаль и усиления по каналам).
///
/// Сетка строится в encoded Display P3: так узлы равномернее по светлоте, охват включает
/// подводную бирюзу, а CI сам переводит рабочее линейное пространство в P3 и обратно. Своих Metal-ядер нет: SwiftPM не умеет
/// компилировать CI-ядра (`-fcikernel`), а LUT одинаково работает для фото и видео.
enum ColorCube {
    /// 48³ (≈5 мс на CPU): ошибка интерполяции против прямой формулы проверяется тестами
    /// `cubeMatchesDirectTransform` и `cubeInterpolationError`.
    static let size = 48

    static let colorSpace = ColorMath.encodedSpace

    static func data(for transform: ColorTransform, size: Int = size) -> Data {
        let n = size
        let count = n * n * n * 4
        var values = [Float](repeating: 0, count: count)
        let scale = 1 / Float(n - 1)
        values.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            nonisolated(unsafe) let out = base
            DispatchQueue.concurrentPerform(iterations: n) { b in
                for g in 0..<n {
                    for r in 0..<n {
                        let c = transform.cubeValue(SIMD3(Float(r) * scale, Float(g) * scale, Float(b) * scale))
                        let i = ((b * n + g) * n + r) * 4
                        out[i] = c.x
                        out[i + 1] = c.y
                        out[i + 2] = c.z
                        out[i + 3] = 1
                    }
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func apply(_ transform: ColorTransform, to image: CIImage) -> CIImage {
        var input = image
        if transform.usesShaper {
            // Шейпер в линейном P3: вывести значения из рабочего пространства, умножить, вернуть.
            let scale = transform.shaperScale, bias = transform.shaperBias
            input = image.matchedFromWorkingSpace(to: ColorMath.linearSpace)!.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(scale.x), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(scale.y), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(scale.z), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: CGFloat(bias.x), y: CGFloat(bias.y), z: CGFloat(bias.z), w: 0),
            ]).matchedToWorkingSpace(from: ColorMath.linearSpace)!
        }
        let filter = CIFilter(name: "CIColorCubeWithColorSpace")!
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(size, forKey: "inputCubeDimension")
        filter.setValue(cache.data(for: transform), forKey: "inputCubeData")
        filter.setValue(colorSpace, forKey: "inputColorSpace")
        return filter.outputImage!
    }

    static let cache = Cache()

    /// Последние несколько LUT: при движении одного ползунка остальные стадии не пересчитываются.
    final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(ColorTransform, Data)] = []
        private let capacity = 8

        func data(for transform: ColorTransform) -> Data {
            lock.lock()
            if let index = entries.firstIndex(where: { $0.0 == transform }) {
                let entry = entries.remove(at: index)
                entries.append(entry)
                lock.unlock()
                return entry.1
            }
            lock.unlock()
            let data = ColorCube.data(for: transform)
            lock.lock()
            entries.append((transform, data))
            if entries.count > capacity { entries.removeFirst() }
            lock.unlock()
            return data
        }
    }
}
