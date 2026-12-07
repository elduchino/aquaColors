import CoreImage
import Testing
@testable import AquaEngine

struct PipelineTests {
    private let specOrder: [Tool] = [
        .colorCorrection, .exposure, .highlights, .shadows, .blackPoint,
        .contrast, .brightness, .hue, .saturation, .sharpness, .vignette,
    ]

    @Test func orderMatchesSpec() {
        #expect(Pipeline.order == specOrder)
        #expect(Set(Pipeline.order) == Set(Tool.allCases))
    }

    @Test func stagesIgnoreOrderOfEdits() {
        var params = Params()
        for tool in specOrder.reversed() {
            params[tool] = tool.range.upperBound
        }
        #expect(Pipeline().activeStages(for: params) == specOrder)
    }

    @Test func neutralParamsHaveNoStages() {
        #expect(Pipeline().activeStages(for: Params()).isEmpty)
    }

    @Test func neutralParamsReturnSameImage() {
        let image = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        #expect(Pipeline().apply(Params(), to: image) === image)
    }
}
