import AquaEngineTestSupport
import CoreImage
import Testing
@testable import AquaEngine

/// Водяной знак Free: правый нижний угол, размер — доля короткой стороны, одинаковый вид на превью и экспорте.
struct WatermarkTests {
    private let mark = Watermark(text: "Dive Color Corrector")

    private func gray(_ width: Int, _ height: Int) -> CIImage {
        CIImage(color: CIColor(red: 0.3, green: 0.4, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    @Test func sitsInBottomRightCorner() throws {
        let extent = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        let frame = try #require(mark.frame(in: extent))
        #expect(extent.contains(frame))
        #expect(frame.maxX > extent.width * 0.9)
        #expect(frame.minY < extent.height * 0.1)
        // Не в центре кадра.
        #expect(!frame.contains(CGPoint(x: extent.midX, y: extent.midY)))
        #expect(frame.width < extent.width * Watermark.maxWidthFraction + 1)
    }

    /// Превью (уменьшенная копия) и экспорт (полный размер): знак занимает ту же долю кадра.
    @Test func scalesWithShortSide() throws {
        let full = try #require(mark.frame(in: CGRect(x: 0, y: 0, width: 5568, height: 4872)))
        let preview = try #require(mark.frame(in: CGRect(x: 0, y: 0, width: 1206, height: 1055)))
        let k = 5568.0 / 1206.0
        #expect(abs(full.height / k - preview.height) / preview.height < 0.1)
        #expect(abs(full.width / k - preview.width) / preview.width < 0.1)
        #expect(abs((5568 - full.maxX) / k - (1206 - preview.maxX)) <= 2)
    }

    @Test func narrowFrameKeepsMarkInside() throws {
        let extent = CGRect(x: 0, y: 0, width: 300, height: 1200)
        let frame = try #require(mark.frame(in: extent))
        #expect(extent.contains(frame))
    }

    @Test func changesOnlyTheCorner() {
        let image = gray(800, 600)
        let marked = RenderedImage(mark.apply(to: image))
        let plain = RenderedImage(image)
        func diff(x: Range<Int>, y: Range<Int>) -> Int {
            var total = 0
            for row in y { for col in x { for c in 0..<3 {
                let i = (row * 800 + col) * 4 + c
                total += abs(Int(marked.bytes[i]) - Int(plain.bytes[i]))
            } } }
            return total
        }
        // Строки сверху вниз: правый нижний угол — последние строки.
        #expect(diff(x: 560..<800, y: 520..<600) > 1000)
        // Вне угла — только округление 8 бит после наложения (не больше 1 на канал).
        #expect(diff(x: 0..<400, y: 0..<300) <= 400 * 300 * 3)
        #expect(marked.width == 800 && marked.height == 600)
    }

    @Test func textImageIsCached() {
        #expect(mark.textImage(fontSize: 40) === mark.textImage(fontSize: 40))
    }
}
