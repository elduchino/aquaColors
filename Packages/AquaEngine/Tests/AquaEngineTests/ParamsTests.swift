import Testing
import Foundation
@testable import AquaEngine

struct ParamsTests {
    @Test func ribbonOrderMatchesPlan() {
        #expect(Tool.allCases == [
            .colorCorrection, .saturation, .hue, .brightness, .sharpness, .contrast,
            .exposure, .highlights, .shadows, .blackPoint, .vignette,
        ])
    }

    @Test(arguments: [
        (Tool.colorCorrection, 0.0, 1.0, 0.0),
        (.saturation, 0.0, 2.0, 1.0),
        (.hue, -180.0, 180.0, 0.0),
        (.brightness, -1.0, 1.0, 0.0),
        (.sharpness, 0.0, 2.0, 0.0),
        (.contrast, 0.0, 2.0, 1.0),
        (.exposure, -2.0, 2.0, 0.0),
        (.highlights, -1.0, 1.0, 0.0),
        (.shadows, -1.0, 1.0, 0.0),
        (.blackPoint, 0.0, 1.0, 0.0),
        (.vignette, 0.0, 1.0, 0.0),
    ])
    func rangeAndDefaultMatchSpec(tool: Tool, min: Double, max: Double, def: Double) {
        #expect(tool.range == min...max)
        #expect(tool.defaultValue == def)
        #expect(Params()[tool] == def)
    }

    @Test(arguments: Tool.allCases)
    func valuesAreClampedToRange(tool: Tool) {
        var params = Params()
        params[tool] = .infinity
        #expect(params[tool] == tool.range.upperBound)
        params[tool] = -.infinity
        #expect(params[tool] == tool.range.lowerBound)
        params[tool] = .nan
        #expect(params[tool] == tool.defaultValue)
    }

    @Test func valuesAreStoredWithHundredthPrecision() {
        var params = Params()
        params[.exposure] = 0.12345
        #expect(params[.exposure] == 0.12)
        params[.hue] = -33.336
        #expect(params[.hue] == -33.34)
    }

    @Test func resetAffectsOnlyOneTool() {
        var params = Params()
        params[.contrast] = 1.5
        params[.vignette] = 0.3
        params.reset(.contrast)
        #expect(params[.contrast] == 1)
        #expect(params[.vignette] == 0.3)
    }

    @Test func returningToDefaultEqualsUntouched() {
        var params = Params()
        params[.saturation] = 1.7
        params[.saturation] = 1.001
        #expect(params == Params())
    }
}

struct ParamsCodingTests {
    @Test func roundTripKeepsValues() throws {
        var params = Params()
        params[.colorCorrection] = 0.83
        params[.hue] = -12.5
        params[.exposure] = 1.2
        let data = try JSONEncoder().encode(params)
        #expect(try JSONDecoder().decode(Params.self, from: data) == params)
    }

    @Test func decodingClampsAndSkipsUnknownTools() throws {
        let json = Data(#"{"saturation": 5, "future": 1, "hue": 10.004}"#.utf8)
        let params = try JSONDecoder().decode(Params.self, from: json)
        #expect(params[.saturation] == 2)
        #expect(params[.hue] == 10)
        #expect(params[.colorCorrection] == 0)
    }
}
